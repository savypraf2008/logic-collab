import CollabProtocol
import Foundation
import WebRTC

public protocol PeerSessionDelegate: AnyObject {
    func peerSession(_ session: PeerSession, didChangeState state: RTCIceConnectionState)
    func peerSession(_ session: PeerSession, didReceiveRemoteVideo track: RTCVideoTrack)
    func peerSession(_ session: PeerSession, didReceiveRemoteAudio track: RTCAudioTrack)
    func peerSession(_ session: PeerSession, didReceiveControl message: ControlMessage)
    func peerSession(_ session: PeerSession, didUpdateRTT ms: Double)
}

/// One RTCPeerConnection for one MediaChannel (.daw or .talkback).
/// The Host is always the offerer; the Guest answers.
public final class PeerSession: NSObject {
    public let channel: MediaChannel
    public let role: PeerRole
    public weak var delegate: PeerSessionDelegate?

    let factory: RTCPeerConnectionFactory
    let pc: RTCPeerConnection
    private let signaling: SignalingClient
    private var controlChannel: RTCDataChannel?
    private var statsTimer: Timer?

    public init(channel: MediaChannel, role: PeerRole, iceServers: [IceServerConfig], signaling: SignalingClient) {
        self.channel = channel
        self.role = role
        self.signaling = signaling
        self.factory = channel == .daw ? WebRTCFactory.daw : WebRTCFactory.voice
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let config = WebRTCFactory.configuration(iceServers: iceServers)
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: nil) else {
            fatalError("Failed to create RTCPeerConnection")
        }
        self.pc = pc
        super.init()
        pc.delegate = self

        if channel == .daw && role == .host {
            // Ordered + reliable: a dropped mouseUp would leave a button stuck down.
            let cfg = RTCDataChannelConfiguration()
            cfg.isOrdered = true
            controlChannel = pc.dataChannel(forLabel: "control", configuration: cfg)
            controlChannel?.delegate = self
        }
    }

    // MARK: Tracks

    /// Host: add the screen video track (send-only).
    public func addScreenTrack(_ track: RTCVideoTrack) {
        let init_ = RTCRtpTransceiverInit()
        init_.direction = .sendOnly
        init_.streamIds = ["daw"]
        let transceiver = pc.addTransceiver(with: track, init: init_)
        preferCodec(transceiver, mimePrefix: "video/H264")
        // Favor sharp frames (text in plugin UIs) and cap bitrate.
        if let sender = transceiver?.sender {
            let params = sender.parameters
            params.degradationPreference = NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
            for enc in params.encodings {
                enc.maxBitrateBps = 12_000_000
                enc.maxFramerate = 60
            }
            sender.parameters = params
        }
    }

    /// Adds an audio track. For .daw this is the raw stereo DAW mix; for
    /// .talkback it's the mic with voice processing.
    public func addLocalAudio(trackID: String) -> RTCAudioTrack {
        let constraints = channel == .daw ? WebRTCFactory.rawAudioConstraints : WebRTCFactory.voiceAudioConstraints
        let source = factory.audioSource(with: constraints)
        let track = factory.audioTrack(with: source, trackId: trackID)
        pc.add(track, streamIds: [channel.rawValue])
        return track
    }

    // MARK: Negotiation

    public func makeOffer() {
        let c = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        pc.offer(for: c) { [weak self] sdp, _ in
            guard let self, let sdp else { return }
            let munged = self.munge(sdp)
            self.pc.setLocalDescription(munged) { _ in
                self.signaling.send(.offer(sdp: munged.sdp, channel: self.channel))
            }
        }
    }

    public func handle(_ message: SignalMessage) {
        switch message {
        case let .offer(sdp, ch) where ch == channel:
            pc.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: sdp)) { [weak self] _ in
                guard let self else { return }
                let c = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
                self.pc.answer(for: c) { sdp, _ in
                    guard let sdp else { return }
                    let munged = self.munge(sdp)
                    self.pc.setLocalDescription(munged) { _ in
                        self.signaling.send(.answer(sdp: munged.sdp, channel: self.channel))
                    }
                }
            }
        case let .answer(sdp, ch) where ch == channel:
            pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { _ in }
        case let .candidate(sdp, idx, mid, ch) where ch == channel:
            pc.add(RTCIceCandidate(sdp: sdp, sdpMLineIndex: idx, sdpMid: mid)) { _ in }
        default:
            break
        }
    }

    public func close() {
        statsTimer?.invalidate()
        controlChannel?.close()
        pc.close()
    }

    // MARK: Control channel

    public func sendControl(_ message: ControlMessage) {
        guard let dc = controlChannel, dc.readyState == .open,
              let data = try? WireCoder.encode(message) else { return }
        dc.sendData(RTCDataBuffer(data: data, isBinary: true))
    }

    // MARK: Private

    private func munge(_ sdp: RTCSessionDescription) -> RTCSessionDescription {
        guard channel == .daw else { return sdp }
        return RTCSessionDescription(type: sdp.type, sdp: SDPMunger.enableHighQualityStereoOpus(sdp.sdp))
    }

    private func preferCodec(_ transceiver: RTCRtpTransceiver?, mimePrefix: String) {
        guard let transceiver else { return }
        let caps = factory.rtpSenderCapabilities(forKind: kRTCMediaStreamTrackKindVideo)
        let preferred = caps.codecs.filter { $0.mimeType.hasPrefix(mimePrefix) }
        let rest = caps.codecs.filter { !$0.mimeType.hasPrefix(mimePrefix) }
        try? transceiver.setCodecPreferences(preferred + rest, error: ())
    }

    private func startStats() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.pc.statistics { report in
                for stat in report.statistics.values where stat.type == "candidate-pair" {
                    if stat.values["nominated"] as? Bool == true,
                       let rtt = stat.values["currentRoundTripTime"] as? Double {
                        self.delegate?.peerSession(self, didUpdateRTT: rtt * 1000)
                    }
                }
            }
        }
    }
}

extension PeerSession: RTCPeerConnectionDelegate {
    public func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        signaling.send(.candidate(sdp: candidate.sdp, sdpMLineIndex: candidate.sdpMLineIndex,
                                  sdpMid: candidate.sdpMid, channel: channel))
    }

    public func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        DispatchQueue.main.async {
            if newState == .connected { self.startStats() }
            self.delegate?.peerSession(self, didChangeState: newState)
        }
    }

    public func peerConnection(_ pc: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver) {
        DispatchQueue.main.async {
            if let v = transceiver.receiver.track as? RTCVideoTrack {
                self.delegate?.peerSession(self, didReceiveRemoteVideo: v)
            } else if let a = transceiver.receiver.track as? RTCAudioTrack {
                self.delegate?.peerSession(self, didReceiveRemoteAudio: a)
            }
        }
    }

    public func peerConnection(_ pc: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        controlChannel = dataChannel
        dataChannel.delegate = self
    }

    public func peerConnection(_ pc: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    public func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    public func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    public func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    public func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    public func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}

extension PeerSession: RTCDataChannelDelegate {
    public func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {}

    public func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard let msg = try? WireCoder.decode(ControlMessage.self, from: buffer.data) else { return }
        DispatchQueue.main.async { self.delegate?.peerSession(self, didReceiveControl: msg) }
    }
}
