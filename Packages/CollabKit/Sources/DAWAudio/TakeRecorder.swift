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
    }

    /// Input channels to record, 0-based. [0] = mono input 1, [0, 1] = stereo 1+2.
    public var channelSelection: [Int] = [0]
    public private(set) var isRecording = false
    public private(set) var peak: Float = 0
    /// Live input level even when not recording (for the meter).
    public var onLevel: ((Float) -> Void)?

    private let engine = AVAudioEngine()
    private var writer: WAVWriter?
    private var hostTimeAtFirstSample: Double?
    private var awaitingFirstBuffer = false
    private let queue = DispatchQueue(label: "take.recorder")
    private weak var player: DAWAudioPlayer?

    public init(player: DAWAudioPlayer?) {
        self.player = player
    }

    public var inputChannelCount: Int {
        Int(engine.inputNode.inputFormat(forBus: 0).channelCount)
    }

    public func setInputDevice(_ id: AudioDeviceID) throws {
        let wasRunning = engine.isRunning
        stopMonitoring()
        try engine.inputNode.auAudioUnit.setDeviceID(id)
        if wasRunning { try startMonitoring() }
    }

    /// Starts the input engine (meters only). Recording begins with `start`.
    public func startMonitoring() throws {
        guard !engine.isRunning else { return }
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, when in
            self?.handle(buffer, when: when)
        }
        engine.prepare()
        try engine.start()
    }

    public func stopMonitoring() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    public func start(to url: URL) throws {
        try startMonitoring()
        let rate = engine.inputNode.inputFormat(forBus: 0).sampleRate
        let available = inputChannelCount
        let channels = channelSelection.filter { $0 < available }
        let selection = channels.isEmpty ? [0] : channels
        let w = try WAVWriter(url: url, sampleRate: rate, channels: selection.count, description: "Logic Collab guest take")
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
}
