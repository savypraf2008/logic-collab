import CollabProtocol
import CoreMedia
import CoreVideo
@testable import DAWAudio
@testable import Transport
import WebRTC
import XCTest

/// End-to-end over real WebRTC on this machine: invite codes -> ICE -> DTLS ->
/// data channels + video. This is the same path two Macs on the internet use,
/// minus NAT traversal.
final class LoopbackTests: XCTestCase {
    class Recorder: PeerSessionDelegate {
        var onVoiceForward: ((Data) -> Void)?
        var states: [PeerSession.State] = []
        var control: [ControlMessage] = []
        var audio: [Data] = []
        var file = Data()
        var video: RTCVideoTrack?
        var camera: RTCVideoTrack?
        func peerSession(_ s: PeerSession, didReceiveRemoteCamera track: RTCVideoTrack) { camera = track }
        let lock = NSLock()

        func peerSession(_ s: PeerSession, didChangeState state: PeerSession.State) { states.append(state) }
        func peerSession(_ s: PeerSession, didReceiveRemoteVideo track: RTCVideoTrack) { video = track }
        func peerSession(_ s: PeerSession, didReceiveRemoteAudio track: RTCAudioTrack) {}
        func peerSession(_ s: PeerSession, didReceiveControl m: ControlMessage) { control.append(m) }
        func peerSession(_ s: PeerSession, didReceiveDAWAudio d: Data) { lock.withLock { audio.append(d) } }
        func peerSession(_ s: PeerSession, didReceiveFileChunk d: Data) { file.append(d) }
        func peerSession(_ s: PeerSession, didUpdateRTT ms: Double) {}
        var linkStats: [PeerSession.LinkStats] = []
        func peerSession(_ s: PeerSession, didUpdateLinkStats st: PeerSession.LinkStats) { linkStats.append(st) }
        var guestAudio: [Data] = []
        func peerSession(_ s: PeerSession, didReceiveGuestAudio d: Data) { lock.withLock { guestAudio.append(d) } }
        func peerSession(_ s: PeerSession, didReceiveVoice d: Data) { onVoiceForward?(d) }
    }

    struct TimeoutError: Error, CustomStringConvertible {
        let line: UInt
        var description: String { "timed out waiting (line \(line))" }
    }

    func waitUntil(_ timeout: Double = 15, line: UInt = #line, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !(await MainActor.run { condition() }) {
            if Date() > deadline { throw TimeoutError(line: line) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func testFullSessionOverLoopback() async throws {
        // The macOS Application Firewall silently drops inbound UDP to test-runner
        // processes (they can't show the "Allow incoming connections?" prompt), so
        // run ICE over the loopback adapter, which the firewall doesn't filter.
        // The real app gets the normal prompt on first connection.
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreLoopbackNetworkAdapter = false
        options.ignoreEthernetNetworkAdapter = true
        options.ignoreWiFiNetworkAdapter = true
        options.ignoreVPNNetworkAdapter = true
        options.ignoreCellularNetworkAdapter = true
        PeerSession.factory.setOptions(options)
        let hostEvents = Recorder(), guestEvents = Recorder()
        let host = PeerSession(role: .host, iceServers: [])
        let guest = PeerSession(role: .guest, iceServers: [])
        host.delegate = hostEvents
        guest.delegate = guestEvents

        // Screen track (host -> guest)
        let screen = ScreenVideoSource(factory: PeerSession.factory)
        host.addScreenTrack(screen.track)
        guest.addVideoReceiver()

        // Serverless handshake via codes
        let invite = try await host.createInvite(name: "Host")
        XCTAssertTrue(invite.hasPrefix("LCI1-"))
        let (response, hostName) = try await guest.acceptInvite(invite, name: "Guest")
        XCTAssertEqual(hostName, "Host")
        let guestName = try await host.acceptResponse(response)
        XCTAssertEqual(guestName, "Guest")
        print("invite code: \(invite.count) chars, response: \(response.count) chars")

        do {
            try await waitUntil { hostEvents.states.contains(.connected) && guestEvents.states.contains(.connected) }
        } catch {
            XCTFail("never connected: host \(hostEvents.states) guest \(guestEvents.states)")
            return
        }
        // Control channel opens on both sides (synthetic hello)
        try await waitUntil { guestEvents.control.contains { if case .hello = $0 { true } else { false } } }

        // Control: guest -> host
        guest.sendControl(.requestControl)
        try await waitUntil { hostEvents.control.contains(.requestControl) }

        // Push video frames so the guest's receiver starts
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 400, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        for i in 0..<30 {
            screen.push(pb!, timestamp: CMTime(value: CMTimeValue(i), timescale: 30))
            try await Task.sleep(nanoseconds: 33_000_000)
        }

        // DAW audio: 1 second of 48 kHz stereo through the real sender
        let sender = DAWAudioSender()
        sender.send = { host.sendDAWAudio($0) }
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        var t = 500.0
        for _ in 0..<50 {
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 960)!
            buf.frameLength = 960
            for f in 0..<960 { buf.floatChannelData![0][f] = 0.25; buf.floatChannelData![1][f] = -0.25 }
            sender.push(buf, hostTime: t)
            t += 0.02
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await waitUntil(5) { guestEvents.lock.withLock { guestEvents.audio.count } > 250 }
        let packets = guestEvents.lock.withLock { guestEvents.audio.compactMap(AudioPacket.decode) }
        XCTAssertEqual(packets.first?.samples.first ?? 0, 0.25, accuracy: 1e-6)
        XCTAssertEqual(packets.first?.samples[1] ?? 0, -0.25, accuracy: 1e-6)
        print("DAW audio: received \(packets.count) of 300 packets")

        // Live guest input: guest -> host on the unreliable guest-audio channel
        for i in 0..<100 {
            guest.sendGuestAudio(AudioPacket(sequence: UInt32(i), hostSampleTime: Int64(i) * 320, sampleRate: 48000,
                                             channels: 1, format: .pcm24, samples: [Float](repeating: 0.5, count: 320)).encoded())
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await waitUntil(5) { hostEvents.lock.withLock { hostEvents.guestAudio.count } >= 95 }
        print("guest live audio: received \(hostEvents.lock.withLock { hostEvents.guestAudio.count }) of 100 packets")

        // File transfer: 3 MB "take", guest -> host
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lc-loop-\(UUID()).bin")
        let payload = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try payload.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let started = Date()
        try await guest.sendFile(url) { _ in }
        try await waitUntil(30) { hostEvents.file.count >= payload.count }
        XCTAssertEqual(hostEvents.file, payload)
        try await waitUntil(5) { hostEvents.linkStats.contains { $0.rttMs != nil } }
        let ls = try XCTUnwrap(hostEvents.linkStats.last { $0.rttMs != nil })
        XCTAssertFalse(ls.relayed, "direct connection")
        print("link stats: rtt \(ls.rttMs ?? -1) ms, video loss \(ls.videoLossPercent)%, relayed \(ls.relayed)")
        print("file: 3 MB in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")

        try await waitUntil(5) { guestEvents.video != nil }
        XCTAssertNotNil(guestEvents.video, "guest should receive the screen track")

        host.close()
        guest.close()
    }
}

extension LoopbackTests {
    func testInviteContainsCandidates() async throws {
        PeerSession.factory.setOptions(RTCPeerConnectionFactoryOptions())
        let host = PeerSession(role: .host, iceServers: [])
        let invite = try await host.createInvite(name: "H")
        let sdp = try InviteCode.decode(invite).sdp
        let cands = sdp.components(separatedBy: "\n").filter { $0.hasPrefix("a=candidate") }
        print("candidates:\n" + cands.joined(separator: "\n"))
        XCTAssertFalse(cands.isEmpty)
        host.close()
    }
}

/// Opt-in (LC_NETWORK=1): two parties rendezvous in a room over the real relay.
final class RoomTests: XCTestCase {
    func testRoomRendezvousOverRelay() async throws {
        guard ProcessInfo.processInfo.environment["LC_NETWORK"] != nil else { throw XCTSkip("set LC_NETWORK=1") }
        let link = RoomLink(name: "lc-test-\(UUID().uuidString.prefix(6))", key: RoomLink.newKey())
        let host = RoomSignaling(link: link), guest = RoomSignaling(link: link)
        var hostGot: [RoomSignaling.Message] = [], guestGot: [RoomSignaling.Message] = []
        let lock = NSLock()
        host.onMessage = { m in lock.withLock { hostGot.append(m) } }
        guest.onMessage = { m in lock.withLock { guestGot.append(m) } }
        host.start(); guest.start()
        defer { host.stop(); guest.stop() }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let bigCode = String(repeating: "LCI1-abcdefghij", count: 130)  // ~2 KB like a real invite
        try await guest.publish(.hello(from: "g1", name: "Guest"))
        try await host.publish(.invite(to: "g1", code: bigCode))
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let done = lock.withLock { hostGot.contains(.hello(from: "g1", name: "Guest")) && guestGot.contains(.invite(to: "g1", code: bigCode)) }
            if done { return }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTFail("rendezvous failed: host saw \(hostGot.count), guest saw \(guestGot.count)")
    }

    func testRoomLinkParsing() {
        let l = RoomLink(name: "Praful Studio!", key: "abcDEF234567")
        XCTAssertEqual(l.name, "praful-studio")
        XCTAssertEqual(RoomLink.parse(l.appURL.absoluteString), l)
        XCTAssertEqual(RoomLink.parse("https://x.github.io/logic-collab/room.html#praful-studio?k=abcDEF234567"), l)
        XCTAssertNil(RoomLink.parse("hello"))
    }
}

extension LoopbackTests {
    /// Star topology: one host, two guests, one shared screen track; DAW audio
    /// broadcast to both; guest A's voice relayed by the host to guest B.
    func testHostWithTwoGuests() async throws {
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreLoopbackNetworkAdapter = false
        options.ignoreEthernetNetworkAdapter = true
        options.ignoreWiFiNetworkAdapter = true
        options.ignoreVPNNetworkAdapter = true
        options.ignoreCellularNetworkAdapter = true
        PeerSession.factory.setOptions(options)

        let screen = ScreenVideoSource(factory: PeerSession.factory)
        var hosts: [PeerSession] = [], guests: [PeerSession] = []
        var hostEv: [Recorder] = [], guestEv: [Recorder] = []
        for i in 0..<2 {
            let h = PeerSession(role: .host, iceServers: []), g = PeerSession(role: .guest, iceServers: [])
            let he = Recorder(), ge = Recorder()
            h.delegate = he; g.delegate = ge
            h.addScreenTrack(screen.track)
            g.addVideoReceiver()
            let invite = try await h.createInvite(name: "Host")
            let (resp, _) = try await g.acceptInvite(invite, name: "Guest\(i)")
            _ = try await h.acceptResponse(resp)
            hosts.append(h); guests.append(g); hostEv.append(he); guestEv.append(ge)
        }
        try await waitUntil { hostEv.allSatisfy { $0.states.contains(.connected) } && guestEv.allSatisfy { $0.states.contains(.connected) } }
        try await waitUntil { guestEv.allSatisfy { $0.control.contains { if case .hello = $0 { true } else { false } } } }

        // Broadcast 100 DAW packets to both guests
        for i in 0..<100 {
            let d = AudioPacket(sequence: UInt32(i), hostSampleTime: Int64(i) * 160, sampleRate: 48000, channels: 2,
                                format: .pcm24, samples: [Float](repeating: 0.1, count: 320)).encoded()
            hosts.forEach { $0.sendDAWAudio(d) }
            try await Task.sleep(nanoseconds: 3_000_000)
        }
        try await waitUntil(5) { guestEv.allSatisfy { g in g.lock.withLock { g.audio.count } >= 95 } }

        // Voice relay: guest 0 -> host -> guest 1 (tagged with slot byte)
        var voices: [Data] = []
        let vlock = NSLock()
        let relayHost = hosts[1]
        hostEv[0].onVoiceForward = { data in var t = Data([1]); t.append(data); relayHost.sendVoice(t) }
        guestEv[1].onVoiceForward = { data in vlock.withLock { voices.append(data) } }
        for i in 0..<20 {
            guests[0].sendVoice(AudioPacket(sequence: UInt32(i), hostSampleTime: Int64(i) * 480, sampleRate: 48000, channels: 1,
                                            format: .pcm16, samples: [Float](repeating: 0.2, count: 480)).encoded())
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await waitUntil(5) { vlock.withLock { voices.count } >= 18 }
        let first = try XCTUnwrap(vlock.withLock { voices.first })
        XCTAssertEqual(first.first, 1, "tagged with speaker slot")
        XCTAssertNotNil(AudioPacket.decode(first.dropFirst()))
        print("2 guests: DAW \(guestEv.map { $0.audio.count }) packets, relayed voice \(voices.count) packets")
        (hosts + guests).forEach { $0.close() }
    }
}

/// Counts frames a track delivers (stands in for a video view).
final class FrameCounter: NSObject, RTCVideoRenderer {
    private let lock = NSLock()
    private var n = 0
    var lastWidth: Int32 = 0
    var count: Int { lock.withLock { n } }
    func setSize(_ size: CGSize) {}
    func renderFrame(_ frame: RTCVideoFrame?) {
        lock.withLock { n += 1; lastWidth = frame?.width ?? 0 }
    }
}

extension LoopbackTests {
    /// Screen (host->guest) + webcams both ways on one connection; each side must
    /// get the other's camera on the camera callback, with real frames.
    func testTwoWayCameraAlongsideScreen() async throws {
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreLoopbackNetworkAdapter = false
        options.ignoreEthernetNetworkAdapter = true
        options.ignoreWiFiNetworkAdapter = true
        options.ignoreVPNNetworkAdapter = true
        options.ignoreCellularNetworkAdapter = true
        PeerSession.factory.setOptions(options)

        func source(_ w: Int, _ h: Int) -> (ScreenVideoSource, CVPixelBuffer) {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
            return (ScreenVideoSource(factory: PeerSession.factory, trackID: "src\(w)"), pb!)
        }
        let (screen, screenPB) = source(1280, 800)
        let (hostCam, hostCamPB) = source(640, 480)
        let (guestCam, guestCamPB) = source(320, 240)

        let host = PeerSession(role: .host, iceServers: []), guest = PeerSession(role: .guest, iceServers: [])
        let he = Recorder(), ge = Recorder()
        host.delegate = he; guest.delegate = ge
        host.addScreenTrack(screen.track)
        host.addCameraSlot(track: hostCam.track)
        let invite = try await host.createInvite(name: "Host")
        XCTAssertNotNil(try InviteCode.decode(invite).cameraMid)
        let (resp, _) = try await guest.acceptInvite(invite, name: "Guest")
        guest.setCameraTrack(guestCam.track)
        _ = try await host.acceptResponse(resp)
        try await waitUntil { he.states.contains(.connected) && ge.states.contains(.connected) }

        let pumping = Task {
            for i in 0..<90 {
                let t = CMTime(value: CMTimeValue(i), timescale: 30)
                screen.push(screenPB, timestamp: t); hostCam.push(hostCamPB, timestamp: t); guestCam.push(guestCamPB, timestamp: t)
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
        do {
            try await waitUntil(5) { ge.camera != nil && ge.video != nil && he.camera != nil }
        } catch {
            XCTFail("tracks: guest camera \(ge.camera != nil), guest screen \(ge.video != nil), host camera \(he.camera != nil)")
            throw error
        }
        let guestSeesScreen = FrameCounter(), guestSeesHostCam = FrameCounter(), hostSeesGuestCam = FrameCounter()
        await MainActor.run {
            ge.video?.add(guestSeesScreen); ge.camera?.add(guestSeesHostCam); he.camera?.add(hostSeesGuestCam)
        }
        try await waitUntil(8) { guestSeesScreen.count > 5 && guestSeesHostCam.count > 5 && hostSeesGuestCam.count > 5 }
        pumping.cancel()
        print("frames: guest<-screen \(guestSeesScreen.count) (\(guestSeesScreen.lastWidth)w), guest<-hostcam \(guestSeesHostCam.count) (\(guestSeesHostCam.lastWidth)w), host<-guestcam \(hostSeesGuestCam.count) (\(hostSeesGuestCam.lastWidth)w)")
        XCTAssertEqual(guestSeesHostCam.lastWidth, 640, "camera callback carries the camera, not the screen")
        XCTAssertEqual(hostSeesGuestCam.lastWidth, 320)
        host.close(); guest.close()
    }
}
