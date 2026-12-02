import AVFoundation
import CollabProtocol
import Foundation
import os

/// Guest side: plays the host's DAW audio from timestamped packets.
///
/// Packets are written into a ring buffer indexed by HOST sample time. The render
/// callback reads at `guestSampleTime - offset`, so `offset` is the whole
/// end-to-end delay (network + jitter buffer). Because the index is host time,
/// gaps (Logic stopped, packets lost) just play as silence and never shift the
/// timeline — which is what makes take alignment possible.
public final class DAWAudioPlayer: @unchecked Sendable {
    public let sampleRate: Double = 48_000
    public let channels: Int

    /// 0...1 gain applied to the DAW stream only (talkback has its own).
    public var volume: Float {
        get { lock.withLock { _volume } }
        set { lock.withLock { _volume = newValue } }
    }
    /// Starting jitter-buffer depth; it adapts up on late packets and slowly back down.
    public var initialLatency: Double = 0.12

    public struct Stats: Sendable {
        public var peakL: Float = 0
        public var peakR: Float = 0
        public var bufferMs: Double = 0
        public var latePackets = 0
        public var receivedPackets = 0
        /// Packets that never arrived (gaps in sequence numbers).
        public var lostPackets = 0
        /// Render callbacks so far (a frozen count means playback stopped).
        public var renders = 0
    }
    public var stats: Stats { lock.withLock { _stats } }

    private var wantsRunning = false
    private var deviceID: AudioDeviceID?
    private var channelMap: [Int]?
    private let lock = OSAllocatedUnfairLock()

    // Ring buffer (guarded by lock)
    private let ringFrames = 48_000 * 4
    private let ring: UnsafeMutablePointer<Float>
    private let stamps: UnsafeMutablePointer<Int64>
    private var _volume: Float = 1
    private var _stats = Stats()
    private var offset: Int64?          // guestSample - hostSample at the speaker
    private var newest: Int64 = .min
    private var lastArrival: Double = 0
    private var windowMinMargin: Int64 = .max
    private var windowStart: Double = 0
    private var pendingJump: Int64 = 0
    private var slewRemaining: Int64 = 0
    private var renderLeadFrames: Int64 = 1024
    private var outputLatency: Double = 0
    private var fixed = false
    private var lastSequence: UInt32?

    // Core Audio output (no AVAudioEngine: an engine gets stopped by macOS when
    // call audio starts on the same device, which silenced the host's monitor).
    private var procID: AudioDeviceIOProcID?
    private var runningDevice = AudioDeviceID(0)
    private var deviceRate: Double = 48_000
    private var defaultListener: AudioObjectPropertyListenerBlock?
    private let controlQueue = DispatchQueue(label: "logiccollab.player.control")

    /// - Parameters:
    ///   - channels: stream channel count to play (mono packets are copied to all).
    ///   - direct: kept for source compatibility; output is always discrete per channel.
    public init(channels: Int = 2, direct: Bool = false) {
        self.channels = max(1, min(channels, 32))
        ring = .allocate(capacity: ringFrames * self.channels)
        ring.initialize(repeating: 0, count: ringFrames * self.channels)
        stamps = .allocate(capacity: ringFrames)
        stamps.initialize(repeating: .min, count: ringFrames)
    }

    deinit {
        stopIO()
        removeDefaultListener()
        ring.deallocate()
        stamps.deallocate()
    }

    /// Starts playing on the chosen device, or the Mac's default output (followed
    /// if the user switches outputs).
    public func start() throws {
        wantsRunning = true
        try startIO()
        if deviceID == nil { installDefaultListener() }
    }

    public func stop() {
        wantsRunning = false
        stopIO()
        removeDefaultListener()
    }

    /// Play on a specific device (Core Audio device ID). Starts playback.
    ///
    /// `channelMap[i]` = which stream channel feeds the device's output channel i
    /// (-1 = silent). E.g. on a 16-ch BlackHole, `[-1,-1,0,1,-1,…]` puts a stereo
    /// stream on channels 3-4, which Logic sees as inputs 3-4.
    public func setOutputDevice(_ id: AudioDeviceID, channelMap: [Int]? = nil) throws {
        deviceID = id
        self.channelMap = channelMap
        removeDefaultListener()
        wantsRunning = true
        try startIO()
    }

    private func startIO() throws {
        stopIO()
        guard let dev = deviceID ?? AudioDevices.defaultDevice(input: false) else { throw CocoaError(.fileNoSuchFile) }
        let rate = DeviceAudioCapture.sampleRate(dev)
        let latency = Self.outputLatencySeconds(dev)
        let bufferFrames = Double(Self.uint32(dev, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal))
        lock.withLock {
            deviceRate = rate
            outputLatency = latency
            renderLeadFrames = Int64((latency + 2 * bufferFrames / max(rate, 1)) * sampleRate)
        }
        var proc: AudioDeviceIOProcID?
        let st = AudioDeviceCreateIOProcIDWithBlock(&proc, dev, nil) { [weak self] _, _, _, outData, outTime in
            self?.renderIO(outData, outTime)
        }
        guard st == noErr, let proc else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }
        let s2 = AudioDeviceStart(dev, proc)
        guard s2 == noErr else {
            AudioDeviceDestroyIOProcID(dev, proc)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(s2))
        }
        procID = proc
        runningDevice = dev
    }

    private func stopIO() {
        guard let procID else { return }
        AudioDeviceStop(runningDevice, procID)
        AudioDeviceDestroyIOProcID(runningDevice, procID)
        self.procID = nil
    }

    private func installDefaultListener() {
        guard defaultListener == nil else { return }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.wantsRunning, self.deviceID == nil else { return }
            try? self.startIO()   // follow the new default output
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, controlQueue, block)
        defaultListener = block
    }

    private func removeDefaultListener() {
        guard let block = defaultListener else { return }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, controlQueue, block)
        defaultListener = nil
    }

    static func uint32(_ id: AudioDeviceID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> UInt32 {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v)
        return v
    }

    /// Device + safety offset latency on the output side, in seconds.
    static func outputLatencySeconds(_ id: AudioDeviceID) -> Double {
        let frames = uint32(id, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput)
            + uint32(id, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeOutput)
        return Double(frames) / max(DeviceAudioCapture.sampleRate(id), 1)
    }

    /// Current end-to-end delay (stream timestamp -> speaker/device), seconds.
    /// Diagnostics: (device presentation latency, render lead) in seconds.
    public var latencyInfo: (output: Double, lead: Double) {
        lock.withLock { (outputLatency, Double(renderLeadFrames) / sampleRate) }
    }

    public var currentDelay: Double? {
        lock.withLock { offset.map { Double($0) / sampleRate } }
    }

    /// Locks the delay to an exact value (nil = adaptive again). Used when feeding
    /// Logic: a constant delay means a constant, correctable offset in recordings.
    /// Packets that arrive later than this are dropped instead of shifting time.
    public func setFixedDelay(_ seconds: Double?) {
        lock.withLock {
            if let seconds { offset = Int64((seconds * sampleRate).rounded()) }
            fixed = seconds != nil
            pendingJump = 0
            slewRemaining = 0
        }
    }

    /// Jump to a new delay now. `fixed: false` keeps adapting from there (used
    /// to drop from a long synced delay back to near-live in one step).
    public func setDelay(_ seconds: Double, fixed: Bool) {
        lock.withLock {
            offset = Int64((seconds * sampleRate).rounded())
            self.fixed = fixed
            pendingJump = 0
            slewRemaining = 0
        }
    }

    /// What the guest is hearing right now/at `guestTime`, expressed on the host clock.
    /// Nil until audio has started arriving.
    public func hostTime(forGuestTime guestTime: Double) -> Double? {
        lock.withLock {
            guard let offset else { return nil }
            return (guestTime * sampleRate - Double(offset)) / sampleRate
        }
    }

    // MARK: Network thread

    private var opusDecoder: OpusDecoder?
    private var opusNext: Int64?
    private let decodeLock = OSAllocatedUnfairLock()

    /// Opus packet -> PCM packet (same timestamp), keeping decoder state per stream.
    private func decodeOpus(_ p: AudioPacket) -> AudioPacket? {
        decodeLock.withLock {
            if opusDecoder == nil || opusDecoder?.channels != p.channels { opusDecoder = OpusDecoder(channels: p.channels); opusNext = nil }
            // A new encoder stream (big jump) needs a fresh decoder; small gaps are packet loss.
            if let next = opusNext, abs(p.hostSampleTime - next) > Int64(sampleRate * 0.5) { opusDecoder?.reset() }
            guard let pcm = opusDecoder?.decode(p.payload, frames: p.frameCount) else { return nil }
            // A stream's first packet comes back shorter (decoder trims its start):
            // those frames are the END of the packet's slot.
            let got = pcm.count / max(p.channels, 1)
            let start = p.hostSampleTime + Int64(max(0, p.frameCount - got))
            opusNext = start + Int64(got)
            return AudioPacket(sequence: p.sequence, hostSampleTime: start, sampleRate: p.sampleRate,
                               channels: p.channels, format: .float32, samples: pcm)
        }
    }

    public func receive(_ data: Data) {
        guard var p = AudioPacket.decode(data), p.channels > 0 else { return }
        if p.format == .opus {
            guard let pcm = decodeOpus(p) else { return }
            p = pcm
        }
        let now = HostClock.now
        lock.withLock {
            let frames = p.frameCount
            // Resample-free path assumes 48 kHz; Logic at 44.1 still captures at 48 via SCK.
            let pc = p.channels, ch = channels
            for f in 0..<frames {
                let abs = p.hostSampleTime + Int64(f)
                let slot = Int(abs.mod(Int64(ringFrames)))
                stamps[slot] = abs
                for c in 0..<ch {
                    ring[slot * ch + c] = pc == 1 ? p.samples[f] : (c < pc ? p.samples[f * pc + c] : 0)
                }
            }
            let end = p.hostSampleTime + Int64(frames)
            newest = max(newest, end)
            _stats.receivedPackets += 1
            if let last = lastSequence {
                let gap = p.sequence &- last
                if gap > 1 && gap < 3000 { _stats.lostPackets += Int(gap - 1) }   // ignore reorders and restarts
                if gap < 3000 { lastSequence = p.sequence }
                else if last &- p.sequence > 3000 { lastSequence = p.sequence }  // sender restarted
            } else {
                lastSequence = p.sequence
            }
            lastArrival = now

            if offset == nil {
                let guestNow = Int64((now * sampleRate).rounded()) + renderLeadFrames
                offset = guestNow - (end - Int64(initialLatency * sampleRate))
                windowStart = now
            }
            guard let offset else { return }

            // How early did this packet arrive relative to when it will be read?
            let readingNow = Int64((now * sampleRate).rounded()) + renderLeadFrames - offset
            let margin = p.hostSampleTime - readingNow
            if margin < 0 {
                _stats.latePackets += 1
                if fixed { return }
                // Too late: grow the buffer immediately (one small glitch, then stable).
                pendingJump = max(pendingJump, -margin + Int64(0.02 * sampleRate))
            }
            windowMinMargin = min(windowMinMargin, margin)

            // Every 5 s, if even the latest packet had lots of slack, shrink slowly.
            if !fixed, now - windowStart > 3 {
                let spare = windowMinMargin - Int64(0.03 * sampleRate)
                if spare > Int64(0.01 * sampleRate) { slewRemaining = -spare / 2 }
                windowMinMargin = .max
                windowStart = now
            }
        }
    }

    // MARK: Audio thread

    private func renderIO(_ outData: UnsafeMutablePointer<AudioBufferList>, _ outTime: UnsafePointer<AudioTimeStamp>) {
        let buffers = UnsafeMutableAudioBufferListPointer(outData)
        for b in buffers { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        guard let first = buffers.first, first.mNumberChannels > 0 else { return }
        let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * Int(first.mNumberChannels))
        guard frames > 0 else { return }

        // Device channel dc -> (buffer, interleaved offset, stride)
        var targets: [(ptr: UnsafeMutablePointer<Float>, offset: Int, stride: Int)] = []
        for b in buffers {
            guard let d = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let n = Int(b.mNumberChannels)
            for c in 0..<n { targets.append((d, c, n)) }
        }

        lock.lock()
        defer { lock.unlock() }
        _stats.renders += 1

        guard var off = offset else { return }
        if fixed {
            // constant delay
        } else if pendingJump > 0 {
            off += pendingJump
            pendingJump = 0
            slewRemaining = 0
        } else if slewRemaining < -Int64(0.08 * sampleRate) {
            off += slewRemaining   // lots of spare buffer: drop it in one step (one tiny skip)
            slewRemaining = 0
        } else if slewRemaining < 0 {
            let step = max(slewRemaining, -4)   // ~4 samples per buffer: inaudible
            off += step
            slewRemaining -= step
        }
        offset = off

        let hostT = outTime.pointee.mFlags.contains(.hostTimeValid)
            ? HostClock.seconds(fromMachTime: outTime.pointee.mHostTime) : HostClock.now
        let startPos = (hostT + outputLatency) * sampleRate - Double(off)
        let ratio = sampleRate / max(deviceRate, 1)   // 1.0 unless the device isn't at 48 kHz

        // Which stream channel feeds each device channel.
        let deviceChannels = targets.count
        var map = [Int](repeating: -1, count: deviceChannels)
        if let channelMap {
            for dc in 0..<min(deviceChannels, channelMap.count) { map[dc] = channelMap[dc] < channels ? channelMap[dc] : -1 }
        } else {
            for dc in 0..<deviceChannels { map[dc] = dc < channels ? dc : (channels == 1 && dc == 1 ? 0 : -1) }
        }

        @inline(__always) func sample(_ abs: Int64, _ sc: Int) -> Float {
            let slot = Int(abs.mod(Int64(ringFrames)))
            return stamps[slot] == abs ? ring[slot * channels + sc] : 0
        }

        var pl: Float = 0, pr: Float = 0
        let gain = _volume
        for i in 0..<frames {
            let pos = startPos + Double(i) * ratio
            let base = Int64(pos.rounded(.down))
            let frac = Float(pos - Double(base))
            for dc in 0..<deviceChannels {
                let sc = map[dc]
                guard sc >= 0 else { continue }
                var v = sample(base, sc)
                if ratio != 1 { v += (sample(base + 1, sc) - v) * frac }
                v *= gain
                let t = targets[dc]
                t.ptr[i * t.stride + t.offset] = v
                if sc == 0 { pl = max(pl, Swift.abs(v)) } else if sc == 1 { pr = max(pr, Swift.abs(v)) }
            }
        }
        if channels == 1 { pr = pl }
        _stats.peakL = pl
        _stats.peakR = pr
        _stats.bufferMs = (Double(newest) - startPos) / sampleRate * 1000
    }
}

extension Int64 {
    @inline(__always) func mod(_ m: Int64) -> Int64 {
        let r = self % m
        return r < 0 ? r + m : r
    }
}
