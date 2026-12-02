import AVFoundation
import CollabProtocol
@testable import DAWAudio
@testable import Transport
import WebRTC
import XCTest

/// Regression for the first real session: Logic routed through BlackHole 2ch was
/// fine until a guest joined, then capture and the host's monitor went silent.
/// A guest joining starts WebRTC call audio (mic + playout on the default devices).
final class GuestJoinAudioTests: XCTestCase {
    func testLogicCaptureAndMonitorSurviveCallAudioStarting() async throws {
        guard ProcessInfo.processInfo.environment["LC_BLACKHOLE"] != nil else { throw XCTSkip("set LC_BLACKHOLE=1") }
        let opts = RTCPeerConnectionFactoryOptions()
        opts.ignoreLoopbackNetworkAdapter = false
        opts.ignoreEthernetNetworkAdapter = true; opts.ignoreWiFiNetworkAdapter = true
        opts.ignoreVPNNetworkAdapter = true; opts.ignoreCellularNetworkAdapter = true
        PeerSession.factory.setOptions(opts)

        // "Logic" plays a quiet tone into BlackHole 2ch.
        let bh2 = try XCTUnwrap(AudioDevices.all().first { $0.name.contains("BlackHole 2ch") })
        let logic = DAWAudioPlayer(channels: 2)
        try logic.start()
        try logic.setOutputDevice(bh2.id)
        defer { logic.stop() }
        var t = Int64(HostClock.now * 48000)
        logic.receive(AudioPacket(sequence: 0, hostSampleTime: t, sampleRate: 48000, channels: 2, format: .pcm24,
                                  samples: [Float](repeating: 0, count: 960)).encoded())
        logic.setFixedDelay(0.05)

        // The app: capture BlackHole 2ch -> sender -> monitor on the Mac's default output (near-silent).
        let capture = DeviceAudioCapture()
        let sender = DAWAudioSender()
        let monitor = DAWAudioPlayer()
        monitor.initialLatency = 0.03
        monitor.volume = 0.0001
        sender.send = { monitor.receive($0) }
        capture.onBuffer = { b, ts in sender.push(b, hostTime: ts) }
        try monitor.start()
        try capture.start(deviceNameContains: "BlackHole 2ch")
        defer { capture.stop(); monitor.stop() }

        var seq: UInt32 = 1
        func feedLogic(seconds: Double) async {
            let end = HostClock.now + seconds
            while HostClock.now < end {
                while t < Int64(HostClock.now * 48000) + 4800 {
                    let s = (0..<480).flatMap { i -> [Float] in let v = Float(sin(Double(t + Int64(i)) * 0.06)) * 0.2; return [v, v] }
                    logic.receive(AudioPacket(sequence: seq, hostSampleTime: t, sampleRate: 48000, channels: 2, format: .pcm24, samples: s).encoded())
                    t += 480; seq += 1
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        await feedLogic(seconds: 1.5)
        let beforeCap = capture.callbacks, beforeMon = monitor.stats.renders
        XCTAssertGreaterThan(beforeCap, 10, "capture running before the guest joins")
        XCTAssertGreaterThan(capture.peak, 0.05, "and hearing Logic")

        // Guest joins: both sides start WebRTC call audio (mic + playout).
        let host = PeerSession(role: .host, iceServers: []), guest = PeerSession(role: .guest, iceServers: [])
        host.addTalkbackMic(); guest.addTalkbackMic()
        let invite = try await host.createInvite(name: "Host")
        let (resp, _) = try await guest.acceptInvite(invite, name: "Guest")
        _ = try await host.acceptResponse(resp)
        defer { host.close(); guest.close() }

        await feedLogic(seconds: 4)
        let capDelta = capture.callbacks - beforeCap, monDelta = monitor.stats.renders - beforeMon
        print("after guest joined (4 s): capture callbacks +\(capDelta), monitor renders +\(monDelta), capture peak \(capture.peak), sender peak \(sender.peak.0)")
        XCTAssertGreaterThan(capDelta, 100, "Logic capture keeps running after call audio starts")
        XCTAssertGreaterThan(capture.peak, 0.05, "and still hears Logic (not silence / not the mic)")
        XCTAssertGreaterThan(monDelta, 100, "host monitor keeps playing")
    }
}

extension GuestJoinAudioTests {
    /// Guest side: interface input (live sending + hear-myself + recording a take)
    /// keeps working when call audio starts.
    func testGuestInputSurvivesCallAudioStarting() async throws {
        guard ProcessInfo.processInfo.environment["LC_BLACKHOLE"] != nil else { throw XCTSkip("set LC_BLACKHOLE=1") }
        let opts = RTCPeerConnectionFactoryOptions()
        opts.ignoreLoopbackNetworkAdapter = false
        opts.ignoreEthernetNetworkAdapter = true; opts.ignoreWiFiNetworkAdapter = true
        opts.ignoreVPNNetworkAdapter = true; opts.ignoreCellularNetworkAdapter = true
        PeerSession.factory.setOptions(opts)

        // The guest's "interface": a tone on BlackHole 16ch input 1.
        let bh16 = try XCTUnwrap(AudioDevices.all().first { $0.name.contains("BlackHole 16ch") })
        let instrument = DAWAudioPlayer(channels: 1)
        var map = [Int](repeating: -1, count: bh16.outputChannels); map[0] = 0
        try instrument.setOutputDevice(bh16.id, channelMap: map)
        defer { instrument.stop() }
        var t = Int64(HostClock.now * 48000)
        instrument.receive(AudioPacket(sequence: 0, hostSampleTime: t, sampleRate: 48000, channels: 1, format: .float32,
                                       samples: [Float](repeating: 0, count: 480)).encoded())
        instrument.setFixedDelay(0.03)

        let dawPlayer = DAWAudioPlayer()          // host's music arriving at the guest
        dawPlayer.volume = 0.0001
        try dawPlayer.start()
        dawPlayer.receive(AudioPacket(sequence: 0, hostSampleTime: Int64(HostClock.now * 48000), sampleRate: 48000, channels: 2,
                                      format: .pcm16, samples: [Float](repeating: 0, count: 960)).encoded())
        let recorder = TakeRecorder(player: dawPlayer)
        try recorder.setInputDevice(bh16.id)
        recorder.channelSelection = [0]
        recorder.monitorVolume = 0.0001           // hear-myself on, near-silent
        var livePackets = 0
        let live = DAWAudioSender()
        let lock = NSLock()
        live.send = { _ in lock.withLock { livePackets += 1 } }
        recorder.liveSender = live
        try recorder.startMonitoring()
        defer { recorder.stopMonitoring(); dawPlayer.stop() }

        var seq: UInt32 = 1
        func play(_ seconds: Double) async {
            let end = HostClock.now + seconds
            while HostClock.now < end {
                while t < Int64(HostClock.now * 48000) + 4800 {
                    let s = (0..<480).map { i in Float(sin(Double(t + Int64(i)) * 0.05)) * 0.3 }
                    instrument.receive(AudioPacket(sequence: seq, hostSampleTime: t, sampleRate: 48000, channels: 1,
                                                   format: .float32, samples: s).encoded())
                    t += 480; seq += 1
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        await play(1.5)
        XCTAssertGreaterThan(recorder.peak, 0.1, "guest input heard before joining")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lc-join-take-\(UUID()).wav")
        try recorder.start(to: url)

        // Call audio starts (the guest joins).
        let host = PeerSession(role: .host, iceServers: []), guest = PeerSession(role: .guest, iceServers: [])
        host.addTalkbackMic(); guest.addTalkbackMic()
        let invite = try await host.createInvite(name: "Host")
        let (resp, _) = try await guest.acceptInvite(invite, name: "Guest")
        _ = try await host.acceptResponse(resp)
        defer { host.close(); guest.close() }

        let liveBefore = lock.withLock { livePackets }
        await play(4)
        let result = try XCTUnwrap(try recorder.stop())
        defer { try? FileManager.default.removeItem(at: url) }
        let liveAfter = lock.withLock { livePackets } - liveBefore
        let file = try AVAudioFile(forReading: result.url)
        let seconds = Double(file.length) / file.fileFormat.sampleRate
        print(String(format: "guest after call audio: input peak %.2f, live packets +%d, take %.1f s", recorder.peak, liveAfter, seconds))
        XCTAssertGreaterThan(recorder.peak, 0.1, "still hearing the interface")
        XCTAssertGreaterThan(liveAfter, 300, "live input keeps streaming")
        XCTAssertGreaterThan(seconds, 3.5, "take recorded straight through the join")
    }
}
