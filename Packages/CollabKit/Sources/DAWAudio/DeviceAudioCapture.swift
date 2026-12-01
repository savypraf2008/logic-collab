import AVFoundation
import CollabProtocol
import Foundation

/// Captures an input device, e.g. "BlackHole 2ch" with Logic's output routed
/// into it, as 48 kHz stereo buffers stamped with the host clock.
///
/// Used by studio sync: Logic plays into BlackHole (silently), we stream that
/// to guests and play it back to the host *delayed* so it lines up with the
/// guests' live audio.
public final class DeviceAudioCapture: @unchecked Sendable {
    public var onBuffer: ((AVAudioPCMBuffer, Double) -> Void)?
    /// Peak of the latest buffer (for "is Logic playing into it?" meters).
    public private(set) var peak: Float = 0
    public private(set) var lastSignalAt: Double = 0
    private let engine = AVAudioEngine()
    private var keepAlive: EngineKeepAlive?
    private var running = false
    private var converter: AVAudioConverter?
    public private(set) var deviceName = ""

    public init() {}

    public func start(deviceNameContains match: String, exactChannels: Int? = 2) throws {
        let candidates = AudioDevices.inputs.filter { $0.name.localizedCaseInsensitiveContains(match) }
        guard let device = candidates.first(where: { exactChannels == nil || $0.inputChannels == exactChannels }) ?? candidates.first else {
            throw CocoaError(.fileNoSuchFile)
        }
        try engine.inputNode.auAudioUnit.setDeviceID(device.id)
        deviceName = device.name
        let id = device.id
        let input = engine.inputNode
        let inFormat = input.inputFormat(forBus: 0)
        let stereo = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        if inFormat.sampleRate != 48_000 || inFormat.channelCount != 2 {
            converter = AVAudioConverter(from: inFormat, to: stereo)
        }
        let latency = input.presentationLatency
        input.installTap(onBus: 0, bufferSize: 480, format: inFormat) { [weak self] buffer, when in
            guard let self else { return }
            let t = (when.isHostTimeValid ? HostClock.seconds(fromMachTime: when.hostTime) : HostClock.now) - latency
            if let d = buffer.floatChannelData {
                var p: Float = 0
                for c in 0..<Int(buffer.format.channelCount) {
                    for f in 0..<Int(buffer.frameLength) { p = max(p, abs(d[c][f])) }
                }
                self.peak = p
                if p > 0.0005 { self.lastSignalAt = HostClock.now }
            }
            if let converter = self.converter {
                guard let out = AVAudioPCMBuffer(pcmFormat: stereo,
                                                 frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 48_000 / inFormat.sampleRate) + 64)
                else { return }
                var given = false
                converter.convert(to: out, error: nil) { _, status in
                    if given { status.pointee = .noDataNow; return nil }
                    given = true; status.pointee = .haveData; return buffer
                }
                if out.frameLength > 0 { self.onBuffer?(out, t) }
            } else {
                self.onBuffer?(buffer, t)
            }
        }
        try engine.start()
        running = true
        keepAlive = EngineKeepAlive(engine, restore: { [weak self] in try? self?.engine.inputNode.auAudioUnit.setDeviceID(id) },
                                    shouldRun: { [weak self] in self?.running ?? false })
    }

    public func stop() {
        running = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}
