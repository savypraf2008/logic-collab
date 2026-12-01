import AVFoundation
import CollabProtocol
import CoreMedia
import DAWAudio
import HostCapture
import Transport

/// Host: ScreenCaptureKit -> (screen video track, DAW audio packets) -> all guests.
/// Runs on capture queues, off the main thread.
final class HostPipeline: ScreenAudioCaptureDelegate, @unchecked Sendable {
    let capture = ScreenAudioCapture()
    let audioSender = DAWAudioSender()
    let videoSource: ScreenVideoSource
    var onStopped: ((Error?) -> Void)?
    /// Off in studio sync: Logic's audio then comes from BlackHole 2ch instead.
    var useSCKAudio = true

    /// `broadcast` gets every DAW audio packet (sent to all connected guests).
    init(format: AudioPacket.Format, broadcast: @escaping (Data) -> Void) {
        videoSource = ScreenVideoSource(factory: PeerSession.factory)
        audioSender.format = format
        audioSender.send = broadcast
        capture.delegate = self
    }

    func start(display: CGDirectDisplayID) async throws {
        var settings = CaptureSettings()
        settings.fps = 60
        try await capture.start(target: .display(display), settings: settings)
    }

    private var synthTimers: [DispatchSourceTimer] = []

    /// Self-test: moving test frames + a quiet test tone instead of the real screen.
    func startSynthetic() {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        let video = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        var frame: Int64 = 0
        video.schedule(deadline: .now(), repeating: .milliseconds(33))
        video.setEventHandler { [weak self] in
            guard let self, let pb else { return }
            self.videoSource.push(pb, timestamp: CMTime(value: frame, timescale: 30)); frame += 1
        }
        video.resume()
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let audio = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        var next = HostClock.now
        var phase = 0.0
        audio.schedule(deadline: .now(), repeating: .milliseconds(10))
        audio.setEventHandler { [weak self] in
            guard let self, self.useSCKAudio else { return }
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 480)!
            buf.frameLength = 480
            for f in 0..<480 {
                let v = Float(sin(phase)) * 0.001; phase += 0.0577
                buf.floatChannelData![0][f] = v; buf.floatChannelData![1][f] = v
            }
            self.audioSender.push(buf, hostTime: next)
            next += 0.01
        }
        audio.resume()
        synthTimers = [video, audio]
    }

    func stop() async {
        synthTimers.forEach { $0.cancel() }
        synthTimers = []
        await capture.stop()
        audioSender.reset()
    }

    func capture(_ capture: ScreenAudioCapture, didOutputVideo pixelBuffer: CVPixelBuffer, timestamp: CMTime) {
        videoSource.push(pixelBuffer, timestamp: timestamp)
    }

    func capture(_ capture: ScreenAudioCapture, didOutputAudio buffer: AVAudioPCMBuffer, timestamp: CMTime) {
        // SCK timestamps are on the host clock, same as HostClock / CoreMIDI.
        guard useSCKAudio else { return }
        audioSender.push(buffer, hostTime: CMTimeGetSeconds(timestamp))
    }

    func capture(_ capture: ScreenAudioCapture, didStopWithError error: Error?) {
        onStopped?(error)
    }
}
