import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

/// What to share from the Host Mac.
public enum CaptureTarget: Sendable {
    case display(CGDirectDisplayID)
    /// Capture a single app's windows (e.g. Logic Pro, bundle id "com.apple.logic10").
    case application(bundleID: String)
}

public struct CaptureSettings: Sendable {
    public var fps: Int = 60
    /// Max long edge in pixels. 1920 keeps H.264/VP9 encode cheap on Apple Silicon;
    /// raise to 2560+ for Retina-sharp plugin UIs on fast links.
    public var maxDimension: Int = 1920
    public var showsCursor: Bool = true
    public var captureAudio: Bool = true
    /// 48 kHz stereo is what Opus runs at natively; avoids a resample step.
    public var audioSampleRate: Int = 48_000
    public var audioChannels: Int = 2

    public init() {}
}

/// Receives frames and audio from ScreenCaptureKit. Called on capture queues — do not block.
public protocol ScreenAudioCaptureDelegate: AnyObject {
    func capture(_ capture: ScreenAudioCapture, didOutputVideo pixelBuffer: CVPixelBuffer, timestamp: CMTime)
    /// Float32, non-interleaved, `audioChannels` channels at `audioSampleRate`.
    func capture(_ capture: ScreenAudioCapture, didOutputAudio buffer: AVAudioPCMBuffer, timestamp: CMTime)
    func capture(_ capture: ScreenAudioCapture, didStopWithError error: Error?)
}

/// Thin wrapper around SCStream. One stream delivers both the screen and the
/// system/app audio, so A/V stay on the same clock.
public final class ScreenAudioCapture: NSObject, @unchecked Sendable {
    public weak var delegate: ScreenAudioCaptureDelegate?
    public private(set) var isRunning = false

    private var stream: SCStream?
    private let videoQueue = DispatchQueue(label: "capture.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "capture.audio", qos: .userInteractive)
    private var audioFormat: AVAudioFormat?

    public override init() {}

    /// Triggers the Screen Recording permission prompt on first call.
    public static func hasPermission() async -> Bool {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return true
        } catch {
            return false
        }
    }

    public func start(target: CaptureTarget, settings: CaptureSettings = .init()) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let filter: SCContentFilter
        let sourceSize: CGSize

        switch target {
        case .display(let id):
            guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else {
                throw CaptureError.targetNotFound
            }
            // Exclude every instance of this app (video AND audio): the guest doesn't
            // see our windows, and when testing two instances on one Mac the guest's
            // playback isn't captured again (no feedback loop / hall of mirrors).
            let ownApps = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            sourceSize = CGSize(width: display.width, height: display.height)

        case .application(let bundleID):
            guard let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }),
                  let display = content.displays.first else {
                throw CaptureError.targetNotFound
            }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
            sourceSize = CGSize(width: display.width, height: display.height)
        }

        let config = SCStreamConfiguration()
        let scale = min(1.0, Double(settings.maxDimension) / Double(max(sourceSize.width, sourceSize.height)))
        config.width = Int(sourceSize.width * scale) & ~1  // encoders want even dimensions
        config.height = Int(sourceSize.height * scale) & ~1
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.fps))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange  // NV12: zero-copy into VideoToolbox
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = settings.showsCursor
        config.queueDepth = 5

        config.capturesAudio = settings.captureAudio
        config.sampleRate = settings.audioSampleRate
        config.channelCount = settings.audioChannels
        // Don't capture our own talkback playback into the DAW stream.
        config.excludesCurrentProcessAudio = true

        audioFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(settings.audioSampleRate),
            channels: AVAudioChannelCount(settings.audioChannels),
            interleaved: false
        )

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        if settings.captureAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        try await stream.startCapture()
        self.stream = stream
        isRunning = true
    }

    public func stop() async {
        guard let stream else { return }
        try? await stream.stopCapture()
        self.stream = nil
        isRunning = false
    }

    public enum CaptureError: Error {
        case targetNotFound
    }
}

extension ScreenAudioCapture: SCStreamOutput, SCStreamDelegate {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        let pts = sampleBuffer.presentationTimeStamp

        switch type {
        case .screen:
            // Skip idle/blank frames: SCK only marks a frame .complete when content changed.
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: statusRaw) == .complete,
                  let pixelBuffer = sampleBuffer.imageBuffer else { return }
            delegate?.capture(self, didOutputVideo: pixelBuffer, timestamp: pts)

        case .audio:
            guard let format = audioFormat, let pcm = Self.pcmBuffer(from: sampleBuffer, format: format) else { return }
            delegate?.capture(self, didOutputAudio: pcm, timestamp: pts)

        default:
            break
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        isRunning = false
        delegate?.capture(self, didStopWithError: error)
    }

    /// Copies SCK's float32 non-interleaved audio into an AVAudioPCMBuffer without conversion.
    static func pcmBuffer(from sampleBuffer: CMSampleBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        pcm.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList
        )
        return status == noErr ? pcm : nil
    }
}
