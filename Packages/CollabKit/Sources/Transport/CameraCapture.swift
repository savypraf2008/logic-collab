import AVFoundation
import WebRTC

/// Webcam -> WebRTC video track (one track, shared by every connection).
public final class CameraCapture {
    public let track: RTCVideoTrack
    private let source: RTCVideoSource
    private let capturer: RTCCameraVideoCapturer
    public private(set) var device: AVCaptureDevice?

    public init(factory: RTCPeerConnectionFactory = PeerSession.factory) {
        source = factory.videoSource()
        capturer = RTCCameraVideoCapturer(delegate: source)
        track = factory.videoTrack(with: source, trackId: "camera")
    }

    public static var devices: [AVCaptureDevice] { RTCCameraVideoCapturer.captureDevices() }

    /// Picks ~720p30 (or the closest the camera offers) to keep CPU and bandwidth low.
    public func start(device: AVCaptureDevice? = nil) async throws {
        guard let device = device ?? AVCaptureDevice.default(for: .video) ?? Self.devices.first else {
            throw CocoaError(.featureUnsupported)
        }
        let formats = RTCCameraVideoCapturer.supportedFormats(for: device)
        func area(_ f: AVCaptureDevice.Format) -> Int32 {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width * d.height
        }
        let target: Int32 = 1280 * 720
        guard let format = formats.min(by: { abs(area($0) - target) < abs(area($1) - target) }) else {
            throw CocoaError(.featureUnsupported)
        }
        let maxFps = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
        let fps = Int(min(30, maxFps))
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            capturer.startCapture(with: device, format: format, fps: fps) { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            }
        }
        self.device = device
        track.isEnabled = true
    }

    public func stop() {
        capturer.stopCapture()
        track.isEnabled = false
        device = nil
    }
}
