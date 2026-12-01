import CollabProtocol
import Foundation
import WebRTC

/// Shared libwebrtc setup.
///
/// Why two factories: libwebrtc binds ONE audio device module (ADM) per
/// RTCPeerConnectionFactory, and the ADM is where AEC/AGC/NS live.
///  - `voice`  uses the default ADM (mic in, speakers out) with full voice processing.
///  - `daw`    is created with audio processing disabled; its audio track is fed
///             from ScreenCaptureKit PCM via a custom ADM (see DAWAudioDevice).
public enum WebRTCFactory {
    public static let voice: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),  // VideoToolbox H.264 HW encode
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )
    }()

    public static let daw: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        // TODO(phase 1b): pass `audioDevice: DAWAudioDevice()` once the custom ADM
        // is wired (RTCPeerConnectionFactory(encoderFactory:decoderFactory:audioDevice:)).
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )
    }()

    public static func configuration(iceServers: [IceServerConfig]) -> RTCConfiguration {
        let config = RTCConfiguration()
        config.iceServers = iceServers.map {
            RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        config.continualGatheringPolicy = .gatherContinually
        config.tcpCandidatePolicy = .disabled  // UDP only; TURN/TLS fallback covers strict networks
        return config
    }

    /// Constraints that turn OFF every voice-processing stage. Used for the DAW track.
    public static let rawAudioConstraints = RTCMediaConstraints(
        mandatoryConstraints: [
            "googEchoCancellation": "false",
            "googAutoGainControl": "false",
            "googNoiseSuppression": "false",
            "googHighpassFilter": "false",
            "googTypingNoiseDetection": "false",
        ],
        optionalConstraints: nil
    )

    /// Normal voice processing for talkback.
    public static let voiceAudioConstraints = RTCMediaConstraints(
        mandatoryConstraints: [
            "googEchoCancellation": "true",
            "googAutoGainControl": "true",
            "googNoiseSuppression": "true",
            "googHighpassFilter": "true",
        ],
        optionalConstraints: nil
    )
}
