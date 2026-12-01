import AVFoundation
import CollabProtocol
import Foundation

/// Talk-back voice as PCM, used to relay guests' voices to each other in
/// sessions with more than one guest (the host gets voices over WebRTC).
/// Silence is gated so idle mics cost no bandwidth.
public final class VoiceCapture: @unchecked Sendable {
    public let sender = DAWAudioSender()
    private let engine = AVAudioEngine()
    private var keepAlive: EngineKeepAlive?
    private var running = false
    private var converter: AVAudioConverter?
    private var openUntil: Double = 0

    public init(send: @escaping (Data) -> Void) {
        sender.format = .pcm16
        sender.send = send
    }

    public func start() throws {
        let input = engine.inputNode
        let inFormat = input.inputFormat(forBus: 0)
        guard inFormat.channelCount > 0 else { return }
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        converter = AVAudioConverter(from: inFormat, to: mono)
        input.installTap(onBus: 0, bufferSize: 960, format: inFormat) { [weak self] buffer, when in
            self?.handle(buffer, when: when, mono: mono)
        }
        try engine.start()
        running = true
        keepAlive = EngineKeepAlive(engine, restore: {}, shouldRun: { [weak self] in self?.running ?? false })
    }

    public func stop() {
        running = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func handle(_ buffer: AVAudioPCMBuffer, when: AVAudioTime, mono: AVAudioFormat) {
        guard let converter,
              let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 48_000 / buffer.format.sampleRate) + 64)
        else { return }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return buffer
        }
        guard out.frameLength > 0, let d = out.floatChannelData?[0] else { return }
        var peak: Float = 0
        for i in 0..<Int(out.frameLength) { peak = max(peak, abs(d[i])) }
        let now = HostClock.now
        if peak > 0.01 { openUntil = now + 0.4 }   // ~-40 dBFS gate with 400 ms hold
        guard now < openUntil else { return }
        let t = when.isHostTimeValid ? HostClock.seconds(fromMachTime: when.hostTime) : now
        sender.push(out, hostTime: t)
    }
}
