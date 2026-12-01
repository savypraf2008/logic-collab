import AVFoundation
import CollabProtocol
import Foundation

/// Guest side: records the guest's audio interface/mic losslessly (24-bit WAV)
/// at the device's native rate — no voice processing, no compression.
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

    private let engine = AVAudioEngine()
    private let monitorMixer = AVAudioMixerNode()
    private var keepAlive: EngineKeepAlive?
    private var monitoring = false
    private var inputDeviceID: AudioDeviceID?
    private var monitorConnected = false

    /// Zero-network self-monitoring: your own input straight to your headphones
    /// (a few ms, like a hardware mixer), alongside the host's delayed DAW stream.
    /// Leave at 0 if your interface does direct monitoring.
    public var monitorVolume: Float {
        get { monitorMixer.outputVolume }
        set { monitorMixer.outputVolume = newValue }
    }
    private var writer: WAVWriter?
    private var hostTimeAtFirstSample: Double?
    private var awaitingFirstBuffer = false
    private let queue = DispatchQueue(label: "take.recorder")
    private weak var player: DAWAudioPlayer?

    public init(player: DAWAudioPlayer?) {
        self.player = player
        engine.attach(monitorMixer)
        monitorMixer.outputVolume = 0
    }

    public var inputChannelCount: Int {
        Int(engine.inputNode.inputFormat(forBus: 0).channelCount)
    }

    public func setInputDevice(_ id: AudioDeviceID) throws {
        let wasRunning = engine.isRunning
        stopMonitoring()
        if monitorConnected {
            engine.disconnectNodeInput(monitorMixer)
            monitorConnected = false
        }
        try engine.inputNode.auAudioUnit.setDeviceID(id)
        inputDeviceID = id
        if wasRunning { try startMonitoring() }
    }

    /// Starts the input engine (meters only). Recording begins with `start`.
    public func startMonitoring() throws {
        guard !engine.isRunning else { return }
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 512, format: format) { [weak self] buffer, when in
            self?.handle(buffer, when: when)
        }
        if !monitorConnected, format.channelCount > 0 {
            engine.connect(input, to: monitorMixer, format: format)
            engine.connect(monitorMixer, to: engine.mainMixerNode, format: nil)
            monitorConnected = true
        }
        engine.prepare()
        try engine.start()
        monitoring = true
        if keepAlive == nil {
            keepAlive = EngineKeepAlive(engine, restore: { [weak self] in
                if let self, let id = self.inputDeviceID { try? self.engine.inputNode.auAudioUnit.setDeviceID(id) }
            }, shouldRun: { [weak self] in self?.monitoring ?? false })
        }
    }

    public func stopMonitoring() {
        monitoring = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    public func start(to url: URL) throws {
        try startMonitoring()
        let rate = engine.inputNode.inputFormat(forBus: 0).sampleRate
        let available = inputChannelCount
        let channels = channelSelection.filter { $0 < available }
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

    private func handle(_ buffer: AVAudioPCMBuffer, when: AVAudioTime) {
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
            if let sender = _liveSender { streamLive(buffer, when: when, to: sender) }
            guard isRecording, let writer else { return }
            if awaitingFirstBuffer {
                awaitingFirstBuffer = false
                // Time the first sample hit the converter = buffer time - input latency.
                let t = when.isHostTimeValid ? HostClock.seconds(fromMachTime: when.hostTime) : HostClock.now
                let captured = t - engine.inputNode.presentationLatency
                hostTimeAtFirstSample = player?.hostTime(forGuestTime: captured)
            }
            var interleaved = [Float](repeating: 0, count: frames * channelSelection.count)
            for (i, c) in channelSelection.enumerated() where c < available {
                let src = data[c]
                for f in 0..<frames { interleaved[f * channelSelection.count + i] = src[f] }
            }
            try? writer.write(interleaved: interleaved)
        }
    }

    /// Runs on `queue`.
    private func streamLive(_ buffer: AVAudioPCMBuffer, when: AVAudioTime, to sender: DAWAudioSender) {
        guard let data = buffer.floatChannelData, let player else { return }
        let t = when.isHostTimeValid ? HostClock.seconds(fromMachTime: when.hostTime) : HostClock.now
        guard let heard = player.hostTime(forGuestTime: t - engine.inputNode.presentationLatency) else { return }
        let available = Int(buffer.format.channelCount)
        let selection = channelSelection.filter { $0 < available }
        guard !selection.isEmpty else { return }
        let frames = buffer.frameLength
        let rate = buffer.format.sampleRate
        guard let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                           channels: AVAudioChannelCount(selection.count), interleaved: false),
              let selected = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames),
              let dst = selected.floatChannelData else { return }
        selected.frameLength = frames
        for (i, c) in selection.enumerated() {
            dst[i].update(from: data[c], count: Int(frames))
        }
        if rate == 48_000 {
            sender.push(selected, hostTime: heard)
            return
        }
        // Interface at 44.1/88.2/96 kHz: resample to the 48 kHz stream rate.
        let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                      channels: inFormat.channelCount, interleaved: false)!
        if converter == nil || converter?.inputFormat != inFormat {
            converter = AVAudioConverter(from: inFormat, to: outFormat)
        }
        guard let converter,
              let out = AVAudioPCMBuffer(pcmFormat: outFormat,
                                         frameCapacity: AVAudioFrameCount(Double(frames) * 48_000 / rate) + 64) else { return }
        var supplied = false
        converter.convert(to: out, error: nil) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return selected
        }
        if out.frameLength > 0 { sender.push(out, hostTime: heard) }
    }
}
