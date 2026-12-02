import AVFoundation
import CollabProtocol
import CoreAudio
import Foundation

/// Captures an input device, e.g. "BlackHole 2ch" with Logic's output routed
/// into it, as 48 kHz stereo buffers stamped with the host clock.
///
/// Uses a Core Audio IOProc directly on the device instead of AVAudioEngine:
/// an engine also binds the Mac's default *output* device, so when the call
/// audio (WebRTC) starts on that device, macOS reconfigures it and stops the
/// engine, which silenced Logic the moment a guest joined. An IOProc on
/// BlackHole alone isn't affected by anything happening on other devices.
public final class DeviceAudioCapture: @unchecked Sendable {
    public var onBuffer: ((AVAudioPCMBuffer, Double) -> Void)?
    /// Peak of the latest buffer (for "is Logic playing into it?" meters).
    public private(set) var peak: Float = 0
    public private(set) var lastSignalAt: Double = 0
    public private(set) var deviceName = ""
    /// Callbacks received (diagnostics: a frozen counter means capture stopped).
    public private(set) var callbacks = 0
    public var isRunning: Bool { procID != nil }

    private var deviceID = AudioDeviceID(0)
    private var procID: AudioDeviceIOProcID?
    private var converter: AVAudioConverter?
    private let queue = DispatchQueue(label: "logiccollab.device-capture", qos: .userInteractive)
    private var inputLatency: Double = 0

    public init() {}

    public func start(deviceNameContains match: String, exactChannels: Int? = 2) throws {
        let candidates = AudioDevices.inputs.filter { $0.name.localizedCaseInsensitiveContains(match) }
        guard let device = candidates.first(where: { exactChannels == nil || $0.inputChannels == exactChannels }) ?? candidates.first else {
            throw CocoaError(.fileNoSuchFile)
        }
        try start(device: device, native: false)
    }

    /// Any input device. `native`: deliver every channel at the device's own
    /// rate (for recording); otherwise 48 kHz stereo.
    public func start(device: AudioDevice, native: Bool) throws {
        stop()
        deviceID = device.id
        deviceName = device.name
        inputLatency = Self.inputLatencySeconds(device.id)

        let rate = Self.sampleRate(device.id)
        let channels = max(1, device.inputChannels)
        // >2 channels needs an explicit (discrete) layout or AVAudioFormat refuses.
        let inFormat: AVAudioFormat
        if channels <= 2 {
            guard let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                        channels: AVAudioChannelCount(channels), interleaved: false) else { throw CocoaError(.featureUnsupported) }
            inFormat = f
        } else {
            guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)) else {
                throw CocoaError(.featureUnsupported)
            }
            inFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
        }
        let stereo = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        converter = (!native && (rate != 48_000 || channels != 2)) ? AVAudioConverter(from: inFormat, to: stereo) : nil

        var proc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, deviceID, nil) { [weak self] _, inputData, inputTime, _, _ in
            self?.handle(inputData, inputTime, inFormat: inFormat, stereo: stereo)
        }
        guard status == noErr, let proc else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        procID = proc
        let s = AudioDeviceStart(deviceID, proc)
        guard s == noErr else {
            AudioDeviceDestroyIOProcID(deviceID, proc)
            procID = nil
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(s))
        }
    }

    public func stop() {
        guard let procID else { return }
        AudioDeviceStop(deviceID, procID)
        AudioDeviceDestroyIOProcID(deviceID, procID)
        self.procID = nil
    }

    deinit { stop() }

    /// Core Audio IO thread: copy out and hand off quickly.
    private func handle(_ abl: UnsafePointer<AudioBufferList>, _ time: UnsafePointer<AudioTimeStamp>,
                        inFormat: AVAudioFormat, stereo: AVAudioFormat) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: abl))
        guard let first = list.first, first.mDataByteSize > 0 else { return }
        // BlackHole delivers one interleaved buffer (or one per channel).
        let channels = Int(inFormat.channelCount)
        let frames: Int
        if list.count == 1 {
            frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * max(Int(first.mNumberChannels), 1))
        } else {
            frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
        }
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(frames)),
              let dst = buf.floatChannelData else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        var p: Float = 0
        if list.count == 1, let src = first.mData?.assumingMemoryBound(to: Float.self) {
            let n = Int(first.mNumberChannels)
            for f in 0..<frames {
                for c in 0..<channels {
                    let v = c < n ? src[f * n + c] : 0
                    dst[c][f] = v
                    p = max(p, abs(v))
                }
            }
        } else {
            for c in 0..<min(channels, list.count) {
                guard let src = list[c].mData?.assumingMemoryBound(to: Float.self) else { continue }
                for f in 0..<frames { dst[c][f] = src[f]; p = max(p, abs(src[f])) }
            }
        }
        let host = time.pointee.mFlags.contains(.hostTimeValid)
            ? HostClock.seconds(fromMachTime: time.pointee.mHostTime) : HostClock.now
        let stamp = host - inputLatency
        queue.async { [weak self] in
            guard let self else { return }
            self.callbacks += 1
            self.peak = p
            if p > 0.0005 { self.lastSignalAt = HostClock.now }
            self.deliver(buf, stamp, stereo: stereo)
        }
    }

    private func deliver(_ buffer: AVAudioPCMBuffer, _ t: Double, stereo: AVAudioFormat) {
        guard let converter else { onBuffer?(buffer, t); return }
        guard let out = AVAudioPCMBuffer(pcmFormat: stereo,
                                         frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 48_000 / buffer.format.sampleRate) + 64)
        else { return }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return buffer
        }
        if out.frameLength > 0 { onBuffer?(out, t) }
    }

    // MARK: Device properties

    static func sampleRate(_ id: AudioDeviceID) -> Double {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = Float64(48_000)
        var size = UInt32(MemoryLayout<Float64>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate)
        return rate
    }

    /// Device + safety-offset latency on the input side, in seconds.
    static func inputLatencySeconds(_ id: AudioDeviceID) -> Double {
        func get(_ sel: AudioObjectPropertySelector) -> UInt32 {
            var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeInput,
                                                  mElement: kAudioObjectPropertyElementMain)
            var v = UInt32(0)
            var size = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v)
            return v
        }
        let frames = get(kAudioDevicePropertyLatency) + get(kAudioDevicePropertySafetyOffset)
        return Double(frames) / max(sampleRate(id), 1)
    }
}
