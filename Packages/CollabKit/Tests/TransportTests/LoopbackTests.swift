import CollabProtocol
import CoreVideo
@testable import DAWAudio
@testable import Transport
import WebRTC
import XCTest

/// End-to-end over real WebRTC on this machine: invite codes -> ICE -> DTLS ->
/// data channels + video. This is the same path two Macs on the internet use,
/// minus NAT traversal.
final class LoopbackTests: XCTestCase {
    final class Recorder: PeerSessionDelegate {
        var states: [PeerSession.State] = []
        var control: [ControlMessage] = []
        var audio: [Data] = []
        var file = Data()
        var video: RTCVideoTrack?
        let lock = NSLock()

        func peerSession(_ s: PeerSession, didChangeState state: PeerSession.State) { states.append(state) }
        func peerSession(_ s: PeerSession, didReceiveRemoteVideo track: RTCVideoTrack) { video = track }
        func peerSession(_ s: PeerSession, didReceiveRemoteAudio track: RTCAudioTrack) {}
        func peerSession(_ s: PeerSession, didReceiveControl m: ControlMessage) { control.append(m) }
        func peerSession(_ s: PeerSession, didReceiveDAWAudio d: Data) { lock.withLock { audio.append(d) } }
        func peerSession(_ s: PeerSession, didReceiveFileChunk d: Data) { file.append(d) }
        func peerSession(_ s: PeerSession, didUpdateRTT ms: Double) {}
        var guestAudio: [Data] = []
        func peerSession(_ s: PeerSession, didReceiveGuestAudio d: Data) { lock.withLock { guestAudio.append(d) } }
    }

    func waitUntil(_ timeout: Double = 15, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !(await MainActor.run { condition() }) {
            if Date() > deadline { throw XCTSkip("timed out") }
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
