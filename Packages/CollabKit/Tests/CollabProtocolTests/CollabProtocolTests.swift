import AVFoundation
import CollabProtocol
import CoreGraphics
@testable import DAWAudio
@testable import RemoteInput
import XCTest

final class CollabProtocolTests: XCTestCase {
    func testControlMessageRoundTrip() throws {
        let msg = ControlMessage.input(.key(keyCode: 0x01, isDown: true, modifiers: [.command, .shift]))
        XCTAssertEqual(try WireCoder.decode(ControlMessage.self, from: WireCoder.encode(msg)), msg)
        let take = ControlMessage.takeOffer(TakeMetadata(id: "t1", byteCount: 10, sampleRate: 48000, channels: 1,
                                                         frameCount: 3, hostTimeAtFirstSample: 12.5, guestName: "A"))
        XCTAssertEqual(try WireCoder.decode(ControlMessage.self, from: WireCoder.encode(take)), take)
    }

    // MARK: Invite codes

    func testInviteCodeRoundTripSurvivesChatMangling() throws {
        let sdp = String(repeating: "a=candidate:1 1 udp 2122260223 192.168.1.20 54321 typ host\r\n", count: 40)
        let code = try InviteCode(kind: .invite, sdp: sdp, name: "Praful").encoded()
        XCTAssertTrue(code.hasPrefix("LCI1-"))
        XCTAssertLessThan(code.count, sdp.count, "should compress")
        // Chat apps wrap long text and add spaces.
        let mangled = "  " + code.enumerated().map { $0.offset % 60 == 59 ? "\($0.element)\n" : String($0.element) }.joined() + " \n"
        let decoded = try InviteCode.decode(mangled)
        XCTAssertEqual(decoded.sdp, sdp)
        XCTAssertEqual(decoded.kind, .invite)
        XCTAssertEqual(decoded.name, "Praful")
    }

    func testInviteCodeRejectsGarbage() {
        XCTAssertThrowsError(try InviteCode.decode("hello"))
        XCTAssertThrowsError(try InviteCode.decode("LCI1-!!!!"))
    }

    // MARK: Audio packets

    func testAudioPacketPCM24IsLosslessAt24Bits() throws {
        let samples: [Float] = [0, 0.5, -0.5, 1, -1, 0.123456, -0.987654, 1e-6]
        let p = AudioPacket(sequence: 7, hostSampleTime: 123_456_789_012, sampleRate: 48000, channels: 2, format: .pcm24, samples: samples)
        let d = try XCTUnwrap(AudioPacket.decode(p.encoded()))
        XCTAssertEqual(d.sequence, 7)
        XCTAssertEqual(d.hostSampleTime, 123_456_789_012)
        XCTAssertEqual(d.channels, 2)
        XCTAssertEqual(d.frameCount, 4)
        for (a, b) in zip(samples, d.samples) { XCTAssertEqual(a, b, accuracy: 1.0 / 8_388_607) }
    }

    func testAudioPacketPCM16() throws {
        let samples: [Float] = [0.25, -0.25]
        let p = AudioPacket(sequence: 1, hostSampleTime: -5, sampleRate: 48000, channels: 1, format: .pcm16, samples: samples)
        let d = try XCTUnwrap(AudioPacket.decode(p.encoded()))
        XCTAssertEqual(d.hostSampleTime, -5)
        for (a, b) in zip(samples, d.samples) { XCTAssertEqual(a, b, accuracy: 1.0 / 32767) }
        XCTAssertNil(AudioPacket.decode(Data([1, 2, 3])))
    }

    func testSenderKeepsTimelineContinuousDespiteTimestampJitter() throws {
        let sender = DAWAudioSender()
        var packets: [AudioPacket] = []
        sender.send = { packets.append(AudioPacket.decode($0)!) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        var t = 100.0
        for i in 0..<10 {
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
            buf.frameLength = 1024
            let jitter = (i % 2 == 0 ? 1.0 : -1.0) * 0.0003  // ±0.3 ms timestamp noise
            sender.push(buf, hostTime: t + jitter)
            t += 1024.0 / 48000
        }
        XCTAssertGreaterThan(packets.count, 10)
        for (a, b) in zip(packets, packets.dropFirst()) {
            XCTAssertEqual(b.hostSampleTime, a.hostSampleTime + Int64(a.frameCount), "no gaps or overlaps")
            XCTAssertLessThanOrEqual(a.encoded().count, 1000, "fits one SCTP chunk")
        }
    }

    func testPlayerMapsGuestTimeToHostTimeline() throws {
        let player = DAWAudioPlayer()
        XCTAssertNil(player.hostTime(forGuestTime: HostClock.now))
        let p = AudioPacket(sequence: 0, hostSampleTime: Int64(HostClock.now * 48000) - 10_000, sampleRate: 48000,
                            channels: 2, format: .pcm24, samples: [Float](repeating: 0.1, count: 320))
        player.receive(p.encoded())
        let now = HostClock.now
        let heard = try XCTUnwrap(player.hostTime(forGuestTime: now))
        XCTAssertLessThan(heard, now, "guest hears host audio in the past")
        XCTAssertGreaterThan(heard, now - 2)
    }

    // MARK: BWF

    func testWAVWriterProducesReadableBWFWithTimeReference() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lc-test-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try WAVWriter(url: url, sampleRate: 48000, channels: 2)
        try w.write(interleaved: (0..<9600).map { Float(sin(Double($0) * 0.01)) * 0.5 })
        try w.finish()
        try WAVWriter.setTimeReference(3600 * 48000, in: url)

        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.length, 4800)
        XCTAssertEqual(file.fileFormat.channelCount, 2)
        XCTAssertEqual(file.fileFormat.sampleRate, 48000)

        let bytes = try Data(contentsOf: url)
        let tr = bytes.subdata(in: 358..<366).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        XCTAssertEqual(UInt64(littleEndian: tr), 3600 * 48000)
    }

    // MARK: MTC

    /// Builds the 8 quarter-frame messages for a given SMPTE time at 30 fps.
    private func quarterFrames(h: UInt8, m: UInt8, s: UInt8, f: UInt8) -> [[UInt8]] {
        let nibbles: [UInt8] = [f & 0xF, f >> 4, s & 0xF, s >> 4, m & 0xF, m >> 4, h & 0xF, ((h >> 4) & 1) | (3 << 1)]
        return nibbles.enumerated().map { [0xF1, UInt8($0.offset << 4) | $0.element] }
    }

    func testMTCDecoderMapsHostTimeToSMPTE() throws {
        var d = MTCDecoder()
        let qfInterval = 1.0 / 30 / 4
        var t = 1000.0
        // Two full cycles: 01:00:00:00 then 01:00:00:02
        for frame: UInt8 in [0, 2] {
            for msg in quarterFrames(h: 1, m: 0, s: 0, f: frame) {
                d.handle(msg, at: t)
                t += qfInterval
            }
        }
        let p0 = try XCTUnwrap(d.smpteSeconds(atHostTime: 1000))
        XCTAssertEqual(p0, 3600, accuracy: 0.001)
        let mid = try XCTUnwrap(d.smpteSeconds(atHostTime: 1000.05))
        XCTAssertEqual(mid, 3600.05, accuracy: 0.001)
        // Guest hit record 3 s before the host pressed play: extrapolate back.
        let before = try XCTUnwrap(d.smpteSeconds(atHostTime: 997))
        XCTAssertEqual(before, 3597, accuracy: 0.001)
        XCTAssertNil(d.smpteSeconds(atHostTime: 1010), "long after transport stopped")
    }

    func testMTCFullFrame() throws {
        var d = MTCDecoder()
        d.handle([0xF0, 0x7F, 0x7F, 0x01, 0x01, 0x61, 0x02, 0x03, 0x0F, 0xF7], at: 50)  // 30fps, 01:02:03:15
        XCTAssertEqual(try XCTUnwrap(d.smpteSeconds(atHostTime: 50)), 3723.5, accuracy: 0.001)
    }

    // MARK: Remote input

    func testInjectorMapsNormalizedCoordinates() {
        let injector = InputInjector(targetRect: CGRect(x: 100, y: 50, width: 1000, height: 500))
        XCTAssertEqual(injector.point(0.5, 0.5), CGPoint(x: 600, y: 300))
        XCTAssertEqual(injector.point(2, -1), CGPoint(x: 1100, y: 50), "clamped to target")
    }

    func testModifierFlags() {
        let f = InputInjector.cgFlags([.command, .option])
        XCTAssertTrue(f.contains(.maskCommand))
        XCTAssertTrue(f.contains(.maskAlternate))
        XCTAssertFalse(f.contains(.maskShift))
    }
}

extension CollabProtocolTests {
    /// Real Core Audio output: packets stamped "now" on the host clock must come
    /// out of the speakers ~initialLatency later. Amplitude is ~-60 dBFS.
    func testPlayerRendersStreamThroughCoreAudio() throws {
        let player = DAWAudioPlayer()
        player.initialLatency = 0.1
        try player.start()
        defer { player.stop() }
        let rate = 48_000.0
        var t = Int64(HostClock.now * rate)
        let frames = 160
        var maxPeak: Float = 0
        let end = Date().addingTimeInterval(1.0)
        var seq: UInt32 = 0
        while Date() < end {
            let samples = (0..<frames * 2).map { i in Float(sin(Double(t + Int64(i / 2)) * 0.05)) * 0.001 }
            player.receive(AudioPacket(sequence: seq, hostSampleTime: t, sampleRate: 48000, channels: 2,
                                       format: .pcm24, samples: samples).encoded())
            seq += 1
            t += Int64(frames)
            // Send in real time (a little ahead of the clock).
            let ahead = Double(t) / rate - HostClock.now
            if ahead > 0.01 { Thread.sleep(forTimeInterval: ahead - 0.01) }
            maxPeak = max(maxPeak, player.stats.peakL)
        }
        let s = player.stats
        print("player: peak \(maxPeak), buffer \(Int(s.bufferMs)) ms, late \(s.latePackets)/\(s.receivedPackets)")
        XCTAssertGreaterThan(maxPeak, 0.0005, "audio should be rendered")
        XCTAssertLessThan(s.latePackets, s.receivedPackets / 10)
    }
}

extension CollabProtocolTests {
    /// Feeding Logic needs a delay that never drifts, even when packets come late.
    func testFixedDelayStaysExact() throws {
        let player = DAWAudioPlayer()
        let now = Int64(HostClock.now * 48000)
        player.receive(AudioPacket(sequence: 0, hostSampleTime: now, sampleRate: 48000, channels: 1,
                                   format: .pcm24, samples: [Float](repeating: 0, count: 320)).encoded())
        player.setFixedDelay(0.45)
        XCTAssertEqual(try XCTUnwrap(player.currentDelay), 0.45, accuracy: 1.0 / 48000)
        // A packet 2 s late would make an adaptive player jump; a fixed one must not move.
        player.receive(AudioPacket(sequence: 1, hostSampleTime: now - 96_000, sampleRate: 48000, channels: 1,
                                   format: .pcm24, samples: [Float](repeating: 0, count: 320)).encoded())
        XCTAssertEqual(try XCTUnwrap(player.currentDelay), 0.45, accuracy: 1.0 / 48000)
        XCTAssertEqual(player.stats.latePackets, 1)
    }
}

extension CollabProtocolTests {
    func testFloat32PacketIsBitExact() throws {
        let samples: [Float] = [0.1, -1.5, 3.25, 1e-9]  // float keeps >0 dBFS and tiny values
        let d = try XCTUnwrap(AudioPacket.decode(AudioPacket(sequence: 0, hostSampleTime: 0, sampleRate: 48000, channels: 2,
                                                             format: .float32, samples: samples).encoded()))
        XCTAssertEqual(d.samples, samples)
    }

    func testFloatWAVReadsBack() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lc-f32-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try WAVWriter(url: url, sampleRate: 96000, channels: 1, float32: true)
        try w.write(interleaved: [0.5, -0.25, 1.5])
        try w.finish()
        let f = try AVAudioFile(forReading: url)
        XCTAssertEqual(f.length, 3)
        XCTAssertEqual(f.fileFormat.settings[AVLinearPCMIsFloatKey] as? Bool, true)
        let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 3)!
        try f.read(into: buf)
        XCTAssertEqual(buf.floatChannelData![0][2], 1.5)
    }
}

extension CollabProtocolTests {
    /// Regression: leaving a session reset the sender on the main thread while a
    /// capture thread was pushing audio, crashing the app.
    func testSenderSurvivesConcurrentResetWhilePushing() {
        let sender = DAWAudioSender()
        sender.send = { _ in }
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let done = expectation(description: "pushes")
        DispatchQueue.global().async {
            var t = 0.0
            for _ in 0..<20_000 {
                let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 480)!
                b.frameLength = 480
                sender.push(b, hostTime: t); t += 0.01
            }
            done.fulfill()
        }
        for _ in 0..<20_000 { sender.reset() }
        wait(for: [done], timeout: 30)
    }
}

extension CollabProtocolTests {
    /// Dropouts are counted from gaps in packet sequence numbers.
    func testPlayerCountsLostPackets() {
        let player = DAWAudioPlayer()
        let t = Int64(HostClock.now * 48000)
        for seq: UInt32 in [0, 1, 2, 5, 6, 10] {   // 3,4 and 7,8,9 lost
            player.receive(AudioPacket(sequence: seq, hostSampleTime: t + Int64(seq) * 160, sampleRate: 48000, channels: 1,
                                       format: .pcm16, samples: [Float](repeating: 0, count: 160)).encoded())
        }
        XCTAssertEqual(player.stats.lostPackets, 5)
        XCTAssertEqual(player.stats.receivedPackets, 6)
    }
}
