import AVFoundation
import CollabProtocol
import CoreMedia
import DAWAudio
import HostCapture
import Transport

/// Host: ScreenCaptureKit -> (screen video track, DAW audio packets) -> peer.
/// Runs on capture queues, off the main thread.
final class HostPipeline: ScreenAudioCaptureDelegate, @unchecked Sendable {
    let capture = ScreenAudioCapture()
    let audioSender = DAWAudioSender()
    let videoSource: ScreenVideoSource
    var onStopped: ((Error?) -> Void)?

    init(peer: PeerSession, format: AudioPacket.Format) {
        videoSource = ScreenVideoSource(factory: PeerSession.factory)
        audioSender.format = format
        audioSender.send = { [weak peer] data in peer?.sendDAWAudio(data) }
        capture.delegate = self
    }

    func start(display: CGDirectDisplayID) async throws {
        var settings = CaptureSettings()
        settings.fps = 60
        try await capture.start(target: .display(display), settings: settings)
    }

    func stop() async {
        await capture.stop()
        audioSender.reset()
    }

    func capture(_ capture: ScreenAudioCapture, didOutputVideo pixelBuffer: CVPixelBuffer, timestamp: CMTime) {
        videoSource.push(pixelBuffer, timestamp: timestamp)
    }

    func capture(_ capture: ScreenAudioCapture, didOutputAudio buffer: AVAudioPCMBuffer, timestamp: CMTime) {
        // SCK timestamps are on the host clock, same as HostClock / CoreMIDI.
        audioSender.push(buffer, hostTime: CMTimeGetSeconds(timestamp))
    }

    func capture(_ capture: ScreenAudioCapture, didStopWithError error: Error?) {
        onStopped?(error)
    }
}
