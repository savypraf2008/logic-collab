import CollabProtocol
import Foundation
import WebRTC

public protocol PeerSessionDelegate: AnyObject {
    func peerSession(_ session: PeerSession, didChangeState state: PeerSession.State)
    func peerSession(_ session: PeerSession, didReceiveRemoteVideo track: RTCVideoTrack)
    /// The other person's webcam (separate from the screen share).
    func peerSession(_ session: PeerSession, didReceiveRemoteCamera track: RTCVideoTrack)
    func peerSession(_ session: PeerSession, didReceiveRemoteAudio track: RTCAudioTrack)
    func peerSession(_ session: PeerSession, didReceiveControl message: ControlMessage)
    /// Called on a WebRTC thread — keep it fast.
    func peerSession(_ session: PeerSession, didReceiveDAWAudio data: Data)
    func peerSession(_ session: PeerSession, didReceiveFileChunk data: Data)
    /// Called on a WebRTC thread — keep it fast.
    func peerSession(_ session: PeerSession, didReceiveGuestAudio data: Data)
    /// Called on a WebRTC thread — keep it fast.
    func peerSession(_ session: PeerSession, didReceiveVoice data: Data)
    func peerSession(_ session: PeerSession, didUpdateRTT ms: Double)
    /// Every second: video loss (both directions) and whether we're relayed.
    func peerSession(_ session: PeerSession, didUpdateLinkStats stats: PeerSession.LinkStats)
}

/// One RTCPeerConnection carrying everything:
///   - screen video (host -> guest), H.264 hardware encode
///   - talkback mic (both ways) through WebRTC's voice pipeline (echo cancel etc.)
///   - data channels: `control` (reliable), `daw-audio` (unreliable), `files` (reliable)
///
/// Connection setup is serverless: the host's offer and the guest's answer are
/// exchanged as `InviteCode` text. We wait for ICE gathering to finish before
/// producing a code, so each side's code already contains all its candidates.
public final class PeerSession: NSObject {
    public struct LinkStats: Sendable, Equatable {
        public var rttMs: Double?
        public var videoLossPercent: Double
        public var relayed: Bool
    }

    public enum State: String, Sendable {
        case new, waitingForResponse, connecting, connected, disconnected, failed
    }

    public let role: PeerRole
    public weak var delegate: PeerSessionDelegate?
    public private(set) var state: State = .new {
        didSet { if state != oldValue { notify { $0.peerSession(self, didChangeState: self.state) } } }
    }

    public private(set) var localMicTrack: RTCAudioTrack?
    public private(set) var remoteVoiceTrack: RTCAudioTrack?

    let pc: RTCPeerConnection
    private var cameraTransceiver: RTCRtpTransceiver?
    private var screenTransceiver: RTCRtpTransceiver?
    public private(set) var cameraMid: String?
    private var channels: [DataChannelLabel: RTCDataChannel] = [:]
    private var statsTimer: Timer?
    private var lastVideoCounts: (lost: Int, received: Int)?
    private var gatheringContinuation: CheckedContinuation<Void, Never>?

    public static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    public init(role: PeerRole, iceServers: [IceServerConfig]) {
        self.role = role
        let config = RTCConfiguration()
        config.iceServers = iceServers.map {
            RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        config.continualGatheringPolicy = .gatherOnce
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.factory.peerConnection(with: config, constraints: constraints, delegate: nil) else {
            fatalError("Failed to create RTCPeerConnection")
        }
        self.pc = pc
        super.init()
        pc.delegate = self

        if role == .host {
            makeChannel(.control, ordered: true, maxRetransmits: nil)
            makeChannel(.dawAudio, ordered: false, maxRetransmits: 0)
            makeChannel(.files, ordered: true, maxRetransmits: nil)
            makeChannel(.guestAudio, ordered: false, maxRetransmits: 0)
            makeChannel(.voice, ordered: false, maxRetransmits: 0)
        }
    }

    // MARK: Tracks

    /// Host: screen video, send-only.
    public func addScreenTrack(_ track: RTCVideoTrack, maxBitrate: Int = 6_000_000) {
        let initDict = RTCRtpTransceiverInit()
        initDict.direction = .sendOnly
        initDict.streamIds = ["screen"]
        guard let transceiver = pc.addTransceiver(with: track, init: initDict) else { return }
        screenTransceiver = transceiver
        let caps = Self.factory.rtpSenderCapabilities(forKind: kRTCMediaStreamTrackKindVideo)
        let h264 = caps.codecs.filter { $0.mimeType.lowercased().hasSuffix("h264") }
        if !h264.isEmpty {
            try? transceiver.setCodecPreferences(h264 + caps.codecs.filter { !$0.mimeType.lowercased().hasSuffix("h264") }, error: ())
        }
        let params = transceiver.sender.parameters
        params.degradationPreference = NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
        for enc in params.encodings {
            enc.maxBitrateBps = NSNumber(value: maxBitrate)
            enc.maxFramerate = 60
        }
        transceiver.sender.parameters = params
    }

    /// Cap the screen share's bitrate live (audio-first: lowered when audio drops out).
    public func setVideoMaxBitrate(_ bps: Int) {
        guard let sender = screenTransceiver?.sender else { return }
        let params = sender.parameters
        for enc in params.encodings { enc.maxBitrateBps = NSNumber(value: bps) }
        sender.parameters = params
    }

    /// Host: reserve a two-way webcam slot before `createInvite` (the camera can
    /// be switched on later without renegotiating).
    public func addCameraSlot(track: RTCVideoTrack? = nil) {
        let initDict = RTCRtpTransceiverInit()
        initDict.direction = .sendRecv
        initDict.streamIds = ["camera"]
        cameraTransceiver = track.flatMap { pc.addTransceiver(with: $0, init: initDict) }
            ?? pc.addTransceiver(of: .video, init: initDict)
        limitCamera()
    }

    /// Start/stop sending my webcam (nil = stop). No renegotiation needed.
    public func setCameraTrack(_ track: RTCVideoTrack?) {
        cameraTransceiver?.sender.track = track
        limitCamera()
    }

    private func limitCamera() {
        guard let sender = cameraTransceiver?.sender else { return }
        let params = sender.parameters
        for enc in params.encodings {
            enc.maxBitrateBps = NSNumber(value: 900_000)  // face cam: keep bandwidth for audio + screen
            enc.maxFramerate = 30
        }
        sender.parameters = params
    }

    /// Guest: make sure the offer/answer has a receive slot for video.
    public func addVideoReceiver() {
        let initDict = RTCRtpTransceiverInit()
        initDict.direction = .recvOnly
        pc.addTransceiver(of: .video, init: initDict)
    }

    /// Both: talkback mic with echo cancellation, noise suppression and AGC.
    public func addTalkbackMic() {
        let constraints = RTCMediaConstraints(mandatoryConstraints: [
            "googEchoCancellation": "true",
            "googAutoGainControl": "true",
            "googNoiseSuppression": "true",
            "googHighpassFilter": "true",
        ], optionalConstraints: nil)
        let source = Self.factory.audioSource(with: constraints)
        let track = Self.factory.audioTrack(with: source, trackId: "mic")
        pc.add(track, streamIds: ["talkback"])
        localMicTrack = track
    }

    public var micEnabled: Bool {
        get { localMicTrack?.isEnabled ?? false }
        set { localMicTrack?.isEnabled = newValue }
    }

    /// 0...1 volume for the other person's voice.
    public func setVoiceVolume(_ v: Double) {
        remoteVoiceTrack?.source.volume = v * 10  // RTCAudioSource volume is 0...10
    }

    // MARK: Invite flow

    /// Host step 1: returns the invite code to send to the guest.
    public func createInvite(name: String) async throws -> String {
        let offer = try await pc.offer(for: Self.noConstraints)
        try await pc.setLocalDescription(offer)
        await waitForGathering()
        state = .waitingForResponse
        cameraMid = cameraTransceiver?.mid
        return try InviteCode(kind: .invite, sdp: pc.localDescription?.sdp ?? offer.sdp, name: name,
                              cameraMid: cameraMid).encoded()
    }

    /// Guest step: takes the host's invite, returns the response code to send back.
    public func acceptInvite(_ code: String, name: String) async throws -> (response: String, hostName: String) {
        let invite = try InviteCode.decode(code)
        guard invite.kind == .invite else { throw InviteCode.InviteError.wrongKind }
        // Known before applying the offer: the remote-track callbacks fire inside it.
        cameraMid = invite.cameraMid
        try await pc.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: invite.sdp))
        if let mid = invite.cameraMid, let t = pc.transceivers.first(where: { $0.mid == mid }) {
            // Answer the host's webcam slot as two-way so mine can go back.
            cameraTransceiver = t
            var dirError: NSError?
            t.setDirection(.sendRecv, error: &dirError)
            limitCamera()
        }
        let answer = try await pc.answer(for: Self.noConstraints)
        try await pc.setLocalDescription(answer)
        await waitForGathering()
        state = .connecting
        let response = try InviteCode(kind: .response, sdp: pc.localDescription?.sdp ?? answer.sdp, name: name).encoded()
        return (response, invite.name)
    }

    /// Host step 2: apply the guest's response code. Returns the guest's name.
    public func acceptResponse(_ code: String) async throws -> String {
        let response = try InviteCode.decode(code)
        guard response.kind == .response else { throw InviteCode.InviteError.wrongKind }
        try await pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: response.sdp))
        state = .connecting
        return response.name
    }

    public func close() {
        statsTimer?.invalidate()
        channels.values.forEach { $0.close() }
        pc.close()
        state = .disconnected
    }

    // MARK: Data channels

    public func sendControl(_ message: ControlMessage) {
        guard let data = try? WireCoder.encode(message) else { return }
        send(data, on: .control)
    }

    public func sendDAWAudio(_ data: Data) {
        // Drop rather than queue: if SCTP is backed up, old audio is worthless.
        guard let dc = channels[.dawAudio], dc.bufferedAmount < 64_000 else { return }
        send(data, on: .dawAudio)
    }

    public func sendGuestAudio(_ data: Data) {
        guard let dc = channels[.guestAudio], dc.bufferedAmount < 64_000 else { return }
        send(data, on: .guestAudio)
    }

    public func sendVoice(_ data: Data) {
        guard let dc = channels[.voice], dc.bufferedAmount < 64_000 else { return }
        send(data, on: .voice)
    }

    /// Reliable file bytes. Waits while the channel buffer is full.
    public func sendFile(_ url: URL, chunkSize: Int = 16_000, progress: @escaping (Double) -> Void) async throws {
        guard let dc = channels[.files] else { throw URLError(.notConnectedToInternet) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let total = Double((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 1)
        var sent = 0.0
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            while dc.bufferedAmount > 1_000_000 {
                try await Task.sleep(nanoseconds: 20_000_000)
                guard dc.readyState == .open else { throw URLError(.networkConnectionLost) }
            }
            dc.sendData(RTCDataBuffer(data: chunk, isBinary: true))
            sent += Double(chunk.count)
            progress(sent / total)
        }
    }

    private func send(_ data: Data, on label: DataChannelLabel) {
        guard let dc = channels[label], dc.readyState == .open else { return }
        dc.sendData(RTCDataBuffer(data: data, isBinary: true))
    }

    private func makeChannel(_ label: DataChannelLabel, ordered: Bool, maxRetransmits: Int32?) {
        let cfg = RTCDataChannelConfiguration()
        cfg.isOrdered = ordered
        if let maxRetransmits { cfg.maxRetransmits = maxRetransmits }
        if let dc = pc.dataChannel(forLabel: label.rawValue, configuration: cfg) {
            dc.delegate = self
            channels[label] = dc
        }
    }

    // MARK: Private

    private static let noConstraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)

    private func waitForGathering(timeout: Double = 5) async {
        if pc.iceGatheringState == .complete { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                self.gatheringContinuation = c
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { self.finishGathering() }
            }
        }
    }

    private func finishGathering() {
        gatheringContinuation?.resume()
        gatheringContinuation = nil
    }

    private func notify(_ body: @escaping (PeerSessionDelegate) -> Void) {
        DispatchQueue.main.async { [weak self] in
            if let d = self?.delegate { body(d) }
        }
    }

    private func startStats() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.pc.statistics { report in
                let all = report.statistics
                var rtt: Double?
                var relayed = false
                var lost = 0, received = 0
                var remoteFraction = 0.0
                for stat in all.values {
                    let v = stat.values
                    switch stat.type {
                    case "candidate-pair" where v["nominated"] as? Bool == true && (v["state"] as? String) == "succeeded":
                        if let r = (v["currentRoundTripTime"] as? NSNumber)?.doubleValue { rtt = r * 1000 }
                        for key in ["localCandidateId", "remoteCandidateId"] {
                            if let id = v[key] as? String, (all[id]?.values["candidateType"] as? String) == "relay" { relayed = true }
                        }
                    case "inbound-rtp" where (v["kind"] as? String) == "video":
                        lost += (v["packetsLost"] as? NSNumber)?.intValue ?? 0
                        received += (v["packetsReceived"] as? NSNumber)?.intValue ?? 0
                    case "remote-inbound-rtp" where (v["kind"] as? String) == "video":
                        remoteFraction = max(remoteFraction, ((v["fractionLost"] as? NSNumber)?.doubleValue ?? 0) * 100)
                    default: break
                    }
                }
                var inboundLoss = 0.0
                if let prev = self.lastVideoCounts {
                    let dl = max(0, lost - prev.lost), dr = max(0, received - prev.received)
                    if dl + dr > 0 { inboundLoss = Double(dl) / Double(dl + dr) * 100 }
                }
                self.lastVideoCounts = (lost, received)
                let stats = LinkStats(rttMs: rtt, videoLossPercent: max(inboundLoss, remoteFraction), relayed: relayed)
                if let rtt { self.notify { $0.peerSession(self, didUpdateRTT: rtt) } }
                self.notify { $0.peerSession(self, didUpdateLinkStats: stats) }
            }
        }
    }
}

extension PeerSession: RTCPeerConnectionDelegate {
    public func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        if newState == .complete { DispatchQueue.main.async { self.finishGathering() } }
    }

    @objc(peerConnection:didChangeConnectionState:)
    public func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        DispatchQueue.main.async {
            switch newState {
            case .connected:
                self.state = .connected
                self.startStats()
            case .disconnected: self.state = .disconnected
            case .failed: self.state = .failed
            case .closed: self.state = .disconnected
            default: break
            }
        }
    }

    @objc(peerConnection:didStartReceivingOnTransceiver:)
    public func peerConnection(_ pc: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver) {
        let track = transceiver.receiver.track
        let isCamera = cameraMid != nil && transceiver.mid == cameraMid
        DispatchQueue.main.async {
            if let v = track as? RTCVideoTrack, isCamera {
                self.delegate?.peerSession(self, didReceiveRemoteCamera: v)
            } else if let v = track as? RTCVideoTrack {
                self.delegate?.peerSession(self, didReceiveRemoteVideo: v)
            } else if let a = track as? RTCAudioTrack {
                self.remoteVoiceTrack = a
                self.delegate?.peerSession(self, didReceiveRemoteAudio: a)
            }
        }
    }

    public func peerConnection(_ pc: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        guard let label = DataChannelLabel(rawValue: dataChannel.label) else { return }
        dataChannel.delegate = self
        DispatchQueue.main.async { self.channels[label] = dataChannel }
    }

    public func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    public func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceConnectionState) { if ProcessInfo.processInfo.environment["LC_DEBUG"] != nil { print("[\(role)] ice state \(newState.rawValue)") } }
    public func peerConnection(_ pc: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    public func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    public func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    public func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    public func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}

extension PeerSession: RTCDataChannelDelegate {
    public func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.label == DataChannelLabel.control.rawValue, dataChannel.readyState == .open {
            notify { $0.peerSession(self, didReceiveControl: .hello(role: self.role == .host ? .guest : .host, appVersion: "")) }
        }
    }

    public func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        switch DataChannelLabel(rawValue: dataChannel.label) {
        case .dawAudio:
            delegate?.peerSession(self, didReceiveDAWAudio: buffer.data)
        case .guestAudio:
            delegate?.peerSession(self, didReceiveGuestAudio: buffer.data)
        case .voice:
            delegate?.peerSession(self, didReceiveVoice: buffer.data)
        case .files:
            let data = buffer.data
            notify { $0.peerSession(self, didReceiveFileChunk: data) }
        case .control:
            guard let msg = try? WireCoder.decode(ControlMessage.self, from: buffer.data) else { return }
            notify { $0.peerSession(self, didReceiveControl: msg) }
        case nil:
            break
        }
    }
}
