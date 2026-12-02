import AVFoundation
import CollabProtocol
import Foundation

/// Talk-back voice as PCM, used to relay guests' voices to each other in
/// sessions with more than one guest (the host gets voices over WebRTC).
/// Silence is gated so idle mics cost no bandwidth. Core Audio input (not
/// AVAudioEngine), so call audio can't stop it.
public final class VoiceCapture: @unchecked Sendable {
    public let sender = DAWAudioSender()
    private let capture = DeviceAudioCapture()
    private var converter: AVAudioConverter?
    private var openUntil: Double = 0
    private let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!

    public init(send: @escaping (Data) -> Void) {
        sender.format = .pcm16
        sender.send = send
        capture.onBuffer = { [weak self] buf, t in self?.handle(buf, t) }
    }

    public func start() throws {
        let def = AudioDevices.defaultDevice(input: true)
        guard let device = AudioDevices.inputs.first(where: { $0.id == def }) ?? AudioDevices.inputs.first else { return }
        try capture.start(device: device, native: true)
    }

    public func stop() { capture.stop() }

    private func handle(_ buffer: AVAudioPCMBuffer, _ t: Double) {
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: mono)
        }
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
        sender.push(out, hostTime: t)
    }
}
