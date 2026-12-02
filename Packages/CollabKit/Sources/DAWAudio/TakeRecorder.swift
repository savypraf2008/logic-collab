import AVFoundation
import CollabProtocol
import CoreAudio
import Foundation

/// Guest side: records the guest's audio interface/mic losslessly (24-bit or
/// 32-bit float WAV) at the device's native rate: no voice processing, no
/// compression. Also streams the selected inputs live and plays them back to
/// the guest ("hear myself").
///
/// Input and self-monitoring use Core Audio directly (not AVAudioEngine), so
/// call audio starting on the same devices can't stop them.
///
/// The first recorded sample is stamped with the HOST time of the DAW audio the
/// guest was hearing at that instant (via `DAWAudioPlayer.hostTime(forGuestTime:)`),
/// so the host can drop the take exactly where it was performed.
public final class TakeRecorder: @unchecked Sendable {
    public struct Result: Sendable {
        public var url: URL
        public var sampleRate: Double
        public var channels: Int
        public var frameCount: Int64
        public var hostTimeAtFirstSample: Double?

        public init(url: URL, sampleRate: Double, channels: Int, frameCount: Int64, hostTimeAtFirstSample: Double?) {
            self.url = url; self.sampleRate = sampleRate; self.channels = channels
            self.frameCount = frameCount; self.hostTimeAtFirstSample = hostTimeAtFirstSample
        }
    }

    /// Input channels to record, 0-based. [0] = mono input 1, [0, 1] = stereo 1+2.
    public var channelSelection: [Int] = [0]
    /// Record takes as 32-bit float WAV instead of 24-bit.
    public var float32 = false
    public private(set) var isRecording = false
    public private(set) var peak: Float = 0
    /// Live input level even when not recording (for the meter).
    public var onLevel: ((Float) -> Void)?

    /// When set, the selected input channels are also streamed live (48 kHz),
    /// each buffer stamped with the HOST time of the DAW audio heard at that moment,
    /// so the host can feed them into Logic at a fixed, known delay.
    public var liveSender: DAWAudioSender? {
        get { queue.sync { _liveSender } }
        set { queue.sync { _liveSender = newValue; converter = nil } }
    }
    private var _liveSender: DAWAudioSender?
    private var converter: AVAudioConverter?
    private var monitorConverter: AVAudioConverter?

    private let capture = DeviceAudioCapture()
    private var device: AudioDevice?
    /// "Hear myself": your input on your own Mac, a few ms after you play.
    private let monitor = DAWAudioPlayer(channels: 2)
    private let monitorSender = DAWAudioSender()
    private var monitorStarted = false

    public var monitorVolume: Float {
        get { monitor.volume }
        set { monitor.volume = newValue }
    }
    private var writer: WAVWriter?
    private var hostTimeAtFirstSample: Double?
    private var awaitingFirstBuffer = false
    private let queue = DispatchQueue(label: "take.recorder")
    private weak var player: DAWAudioPlayer?

    public init(player: DAWAudioPlayer?) {
        self.player = player
        monitor.volume = 0
        monitor.initialLatency = 0.012
        monitorSender.format = .float32
        monitorSender.send = { [weak monitor] d in monitor?.receive(d) }
        capture.onBuffer = { [weak self] buf, t in self?.handle(buf, capturedAt: t) }
    }

    public var inputChannelCount: Int { device?.inputChannels ?? 0 }

    public func setInputDevice(_ id: AudioDeviceID) throws {
        let wasRunning = capture.isRunning
        stopMonitoring()
        device = AudioDevices.inputs.first { $0.id == id }
        if wasRunning { try startMonitoring() }
    }

    /// Starts reading the input (meters, live sending, hear-myself). Recording begins with `start`.
    public func startMonitoring() throws {
        guard !capture.isRunning else { return }
        if device == nil {
            let def = AudioDevices.defaultDevice(input: true)
            device = AudioDevices.inputs.first { $0.id == def } ?? AudioDevices.inputs.first
        }
        guard let device else { throw CocoaError(.fileNoSuchFile) }
        try capture.start(device: device, native: true)
        if !monitorStarted { try? monitor.start(); monitorStarted = true }
    }

    public func stopMonitoring() {
        capture.stop()
        monitorSender.reset()
    }

    public func start(to url: URL) throws {
        try startMonitoring()
        guard let device else { throw CocoaError(.fileNoSuchFile) }
        let rate = DeviceAudioCapture.sampleRate(device.id)
        let channels = channelSelection.filter { $0 < device.inputChannels }
        let selection = channels.isEmpty ? [0] : channels
        let w = try WAVWriter(url: url, sampleRate: rate, channels: selection.count, float32: float32,
                              description: "Logic Collab guest take")
        queue.sync {
            channelSelection = selection
            writer = w
            hostTimeAtFirstSample = nil
            awaitingFirstBuffer = true
            isRecording = true
        }
    }

    public func stop() throws -> Result? {
        var result: Result?
        try queue.sync {
            guard let w = writer else { return }
            isRecording = false
            writer = nil
            try w.finish()
            result = Result(url: w.url, sampleRate: w.sampleRate, channels: w.channels,
                            frameCount: w.framesWritten, hostTimeAtFirstSample: hostTimeAtFirstSample)
        }
        return result
    }

    /// `t` = host-clock time the first frame entered the interface (input latency removed).
    private func handle(_ buffer: AVAudioPCMBuffer, capturedAt t: Double) {
        guard let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let available = Int(buffer.format.channelCount)

        var p: Float = 0
        for c in 0..<min(available, 2) {
            for f in 0..<frames { p = max(p, abs(data[c][f])) }
        }
        peak = p
        onLevel?(p)

        queue.sync {
            let selection = channelSelection.filter { $0 < available }
            if monitor.volume > 0 { selfMonitor(buffer, selection: selection, at: t) }
            if let sender = _liveSender { streamLive(buffer, selection: selection, at: t, to: sender) }
            guard isRecording, let writer else { return }
            if awaitingFirstBuffer {
                awaitingFirstBuffer = false
                hostTimeAtFirstSample = player?.hostTime(forGuestTime: t)
            }
            var interleaved = [Float](repeating: 0, count: frames * channelSelection.count)
            for (i, c) in channelSelection.enumerated() where c < available {
                let src = data[c]
                for f in 0..<frames { interleaved[f * channelSelection.count + i] = src[f] }
            }
            try? writer.write(interleaved: interleaved)
        }
    }

    /// Selected channels -> a new 48 kHz buffer (resampled if the interface runs at another rate).
    private func select(_ buffer: AVAudioPCMBuffer, _ selection: [Int], stereoMix: Bool,
                        converter conv: inout AVAudioConverter?) -> AVAudioPCMBuffer? {
        guard let data = buffer.floatChannelData, !selection.isEmpty else { return nil }
        let frames = buffer.frameLength
        let outCh = stereoMix ? 2 : selection.count
        let rate = buffer.format.sampleRate
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                      channels: AVAudioChannelCount(outCh), interleaved: false),
              let sel = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames),
              let dst = sel.floatChannelData else { return nil }
        sel.frameLength = frames
        if stereoMix {
            // 1 input -> centre; 2+ -> first two left/right.
            let l = selection[0], r = selection.count > 1 ? selection[1] : selection[0]
            dst[0].update(from: data[l], count: Int(frames))
            dst[1].update(from: data[r], count: Int(frames))
        } else {
            for (i, c) in selection.enumerated() { dst[i].update(from: data[c], count: Int(frames)) }
        }
        if rate == 48_000 { return sel }
        let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                   channels: AVAudioChannelCount(outCh), interleaved: false)!
        if conv == nil || conv?.inputFormat != fmt { conv = AVAudioConverter(from: fmt, to: outFmt) }
        guard let c = conv, let out = AVAudioPCMBuffer(pcmFormat: outFmt,
                                                       frameCapacity: AVAudioFrameCount(Double(frames) * 48_000 / rate) + 64) else { return nil }
        var given = false
        c.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return sel
        }
        return out.frameLength > 0 ? out : nil
    }

    /// Runs on `queue`.
    private func selfMonitor(_ buffer: AVAudioPCMBuffer, selection: [Int], at t: Double) {
        guard let b = select(buffer, selection, stereoMix: true, converter: &monitorConverter) else { return }
        monitorSender.push(b, hostTime: t)   // own clock: plays ~12 ms after it was played
    }

    /// Runs on `queue`.
    private func streamLive(_ buffer: AVAudioPCMBuffer, selection: [Int], at t: Double, to sender: DAWAudioSender) {
        guard let player, let heard = player.hostTime(forGuestTime: t),
              let b = select(buffer, selection, stereoMix: false, converter: &converter) else { return }
        sender.push(b, hostTime: heard)
    }
}
