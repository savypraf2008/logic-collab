import CoreMedia
import CoreVideo
import WebRTC

/// Pushes ScreenCaptureKit NV12 pixel buffers into a WebRTC video track
/// without copying (RTCCVPixelBuffer wraps the IOSurface-backed buffer).
public final class ScreenVideoSource {
    public let source: RTCVideoSource
    public let track: RTCVideoTrack
    private let capturer: RTCVideoCapturer

    public init(factory: RTCPeerConnectionFactory, trackID: String = "screen") {
        source = factory.videoSource(forScreenCast: true)  // screencast mode: favors resolution over fps
        capturer = RTCVideoCapturer(delegate: source)
        track = factory.videoTrack(with: source, trackId: trackID)
    }

    /// Optional downscale target; WebRTC will adapt further under congestion.
    public func adaptOutput(width: Int32, height: Int32, fps: Int32) {
        source.adaptOutputFormat(toWidth: width, height: height, fps: fps)
    }

    public func push(_ pixelBuffer: CVPixelBuffer, timestamp: CMTime) {
        let buffer = RTCCVPixelBuffer(pixelBuffer: pixelBuffer)
        let ns = Int64(CMTimeGetSeconds(timestamp) * 1_000_000_000)
        let frame = RTCVideoFrame(buffer: buffer, rotation: ._0, timeStampNs: ns)
        source.capturer(capturer, didCapture: frame)
    }
}
