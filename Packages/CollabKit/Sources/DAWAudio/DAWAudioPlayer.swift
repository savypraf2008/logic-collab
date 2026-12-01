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
    }
    public var stats: Stats { lock.withLock { _stats } }

    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode!
    private var keepAlive: EngineKeepAlive?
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

    /// - Parameters:
    ///   - channels: stream channel count to play (mono packets are copied to all).
    ///   - direct: bypass the mixer and feed the output device's channels discretely
    ///     (needed to target specific inputs of a virtual device via `setOutputDevice(_:channelMap:)`).
    public init(channels: Int = 2, direct: Bool = false) {
        self.channels = max(1, min(channels, 32))
        ring = .allocate(capacity: ringFrames * self.channels)
        ring.initialize(repeating: 0, count: ringFrames * self.channels)
        stamps = .allocate(capacity: ringFrames)
        stamps.initialize(repeating: .min, count: ringFrames)

        let format: AVAudioFormat
        if self.channels <= 2 {
            format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(self.channels))!
        } else {
            let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(self.channels))!
            format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
        }
        sourceNode = AVAudioSourceNode(format: format) { [unowned self] _, timestamp, frameCount, abl in
            self.render(timestamp: timestamp, frames: Int(frameCount), abl: abl)
            return noErr
        }
        engine.attach(sourceNode)
        engine.connect(sourceNode, to: direct ? engine.outputNode : engine.mainMixerNode, format: format)
        keepAlive = EngineKeepAlive(engine, restore: { [weak self] in self?.applyDevice() },
                                    shouldRun: { [weak self] in self?.wantsRunning ?? false })
    }

    deinit {
        engine.stop()
        ring.deallocate()
        stamps.deallocate()
    }

    public func start() throws {
        wantsRunning = true
        try engine.start()
        let out = engine.outputNode
        let lead = out.presentationLatency + Double(engine.outputNode.auAudioUnit.maximumFramesToRender) / sampleRate
        lock.withLock {
            outputLatency = out.presentationLatency
            renderLeadFrames = Int64(lead * sampleRate)
        }
    }

    public func stop() {
        wantsRunning = false
        engine.stop()
    }

    /// Change the output device (Core Audio device ID). Restarts the engine.
    ///
    /// `channelMap[i]` = which stream channel feeds the device's output channel i
    /// (-1 = silent). E.g. on a 16-ch BlackHole, `[-1,-1,0,1,-1,…]` puts a stereo
    /// stream on channels 3-4, which Logic sees as inputs 3-4.
    public func setOutputDevice(_ id: AudioDeviceID, channelMap: [Int]? = nil) throws {
        engine.stop()
        deviceID = id
        self.channelMap = channelMap
        try engine.outputNode.auAudioUnit.setDeviceID(id)
        if let channelMap {
            engine.outputNode.auAudioUnit.channelMap = channelMap.map { NSNumber(value: $0) }
        }
        try start()
    }

    private func applyDevice() {
        guard let deviceID else { return }
        try? engine.outputNode.auAudioUnit.setDeviceID(deviceID)
        if let channelMap { engine.outputNode.auAudioUnit.channelMap = channelMap.map { NSNumber(value: $0) } }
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

    public func receive(_ data: Data) {
        guard let p = AudioPacket.decode(data), p.channels > 0 else { return }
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
            if !fixed, now - windowStart > 5 {
                let spare = windowMinMargin - Int64(0.03 * sampleRate)
                if spare > Int64(0.01 * sampleRate) { slewRemaining = -spare / 2 }
                windowMinMargin = .max
                windowStart = now
            }
        }
    }

    // MARK: Audio thread

    private func render(timestamp: UnsafePointer<AudioTimeStamp>, frames: Int, abl: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(abl)
        let outs: [UnsafeMutablePointer<Float>] = buffers.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
        guard !outs.isEmpty else { return }
        let ch = min(channels, outs.count)

        lock.lock()
        defer { lock.unlock() }

        guard var off = offset else {
            for o in outs { for i in 0..<frames { o[i] = 0 } }
            return
        }
        if fixed {
            // constant delay
        } else if pendingJump > 0 {
            off += pendingJump
            pendingJump = 0
            slewRemaining = 0
        } else if slewRemaining < 0 {
            off -= 1          // skip one sample this buffer: inaudible, ~1 ms/s of catch-up
            slewRemaining += 1
        }
        offset = off

        let hostT = timestamp.pointee.mFlags.contains(.hostTimeValid)
            ? HostClock.seconds(fromMachTime: timestamp.pointee.mHostTime) : HostClock.now
        let guestSample = Int64(((hostT + outputLatency) * sampleRate).rounded())
        let start = guestSample - off

        var pl: Float = 0, pr: Float = 0
        let gain = _volume
        for i in 0..<frames {
            let abs = start + Int64(i)
            let slot = Int(abs.mod(Int64(ringFrames)))
            if stamps[slot] == abs {
                for c in 0..<ch {
                    let v = ring[slot * channels + c] * gain
                    outs[c][i] = v
                    if c == 0 { pl = max(pl, Swift.abs(v)) } else if c == 1 { pr = max(pr, Swift.abs(v)) }
                }
            } else {
                for c in 0..<ch { outs[c][i] = 0 }
            }
        }
        if ch == 1 { pr = pl }
        _stats.peakL = pl
        _stats.peakR = pr
        _stats.bufferMs = Double(newest - start) / sampleRate * 1000
    }
}

extension Int64 {
    @inline(__always) func mod(_ m: Int64) -> Int64 {
        let r = self % m
        return r < 0 ? r + m : r
    }
}
