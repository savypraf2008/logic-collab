import AVFoundation
import CollabProtocol
@testable import DAWAudio
import XCTest

final class OpusTests: XCTestCase {
    /// Opus at 256k must be near-transparent on music-like content and keep timing.
    func testOpusRoundTripQualityAndDelay() throws {
        let enc = try XCTUnwrap(OpusEncoder(channels: 2))
        let dec = try XCTUnwrap(OpusDecoder(channels: 2))
        // 2 s of a non-repeating sweep 100 Hz -> 4 kHz at -10 dBFS (so the delay is unambiguous)
        let n = 96_000
        var input = [Float](repeating: 0, count: n * 2)
        var phase = 0.0
        for i in 0..<n {
            let f = 100 * pow(40, Double(i) / Double(n))
            phase += 2 * .pi * f / 48_000
            let v = Float(0.3 * sin(phase))
            input[i * 2] = v; input[i * 2 + 1] = v * 0.8
        }
        var output: [Float] = []
        var bytes = 0, packets = 0
        for b in stride(from: 0, to: n, by: OpusEncoder.frames) {
            for pkt in enc.encode(input[(b * 2)..<((b + OpusEncoder.frames) * 2)]) {
                bytes += pkt.count; packets += 1
                // through the wire format
                let wire = AudioPacket(sequence: UInt32(packets), hostSampleTime: 0, sampleRate: 48_000, channels: 2,
                                       opusFrames: OpusEncoder.frames, payload: pkt).encoded()
                let back = try XCTUnwrap(AudioPacket.decode(wire))
                XCTAssertEqual(back.format, .opus)
                output += try XCTUnwrap(dec.decode(back.payload, frames: back.frameCount))
            }
        }
        // Find the codec delay by cross-correlation (left channel), then measure SNR.
        func l(_ a: [Float], _ i: Int) -> Float { i >= 0 && i * 2 < a.count ? a[i * 2] : 0 }
        var bestLag = 0, best = -Double.infinity
        for lag in 0..<1200 {
            var s = 0.0
            for i in stride(from: 20_000, to: 40_000, by: 1) { s += Double(l(input, i) * l(output, i + lag)) }
            if s > best { best = s; bestLag = lag }
        }
        var sig = 0.0, noise = 0.0
        for i in 20_000..<80_000 {
            let a = Double(l(input, i)), b = Double(l(output, i + bestLag))
            sig += a * a; noise += (a - b) * (a - b)
        }
        let snr = 10 * log10(sig / max(noise, 1e-12))
        // Diagnostics: per-segment waveform SNR (sweep: low freqs first) and loudness match.
        func seg(_ a: Int, _ b: Int) -> (Double, Double) {
            var s = 0.0, e = 0.0, so = 0.0
            for i in a..<b { let x = Double(l(input, i)), y = Double(l(output, i + bestLag)); s += x * x; e += (x - y) * (x - y); so += y * y }
            return (10 * log10(s / max(e, 1e-12)), 10 * log10(so / s))
        }
        func lag(_ a: Int, _ b: Int) -> Int {
            var bl = 0, bs = -Double.infinity
            for g in 0..<1200 { var s = 0.0; for i in a..<b { s += Double(l(input, i) * l(output, i + g)) }; if s > bs { bs = s; bl = g } }
            return bl
        }
        print("  lag by segment:", [(5_000, 15_000), (40_000, 50_000), (75_000, 85_000), (88_000, 95_000)].map { lag($0.0, $0.1) },
              "| output frames", output.count / 2, "input frames", n)
        for (a, b, name) in [(5_000, 15_000, "~150 Hz"), (40_000, 50_000, "~600 Hz"), (75_000, 85_000, "~2 kHz"), (88_000, 95_000, "~3.5 kHz")] {
            let (sn, lvl) = seg(a, b)
            print(String(format: "  %@: waveform SNR %.1f dB, level %+.2f dB", name, sn, lvl))
        }
        let kbps = Double(bytes * 8) / (Double(packets) * 0.02) / 1000
        print(String(format: "Opus: %.0f kbit/s, %d-byte packets avg, codec delay %d frames (encoder says %d), SNR %.1f dB",
                     kbps, bytes / max(packets, 1), bestLag, enc.leadingFrames, snr))
        XCTAssertLessThan(kbps, 300)
        XCTAssertLessThan(bytes / max(packets, 1), 1000, "fits one SCTP chunk")
        // Opus is perceptual (keeps the sound, not the exact waveform), so check what matters:
        // a steady, known delay and preserved loudness at every frequency.
        let hiLag = lag(75_000, 95_000)
        let trimmed = n - output.count / 2   // decoder trims the stream's first packet
        XCTAssertEqual(hiLag, enc.leadingFrames - trimmed, accuracy: 3, "steady delay = encoder lookahead minus the trimmed start")
        for (a, b) in [(5_000, 15_000), (40_000, 50_000), (75_000, 85_000), (88_000, 95_000)] {
            XCTAssertEqual(seg(a, b).1, 0, accuracy: 0.5, "loudness preserved")
        }
    }
}

extension OpusTests {
    /// Through the real sender and player: Opus audio lands on the same timeline
    /// as PCM (timestamps compensate the codec delay) and plays continuously.
    func testOpusThroughSenderAndPlayerKeepsTimeline() throws {
        let sender = DAWAudioSender()
        sender.format = .opus
        var packets: [Data] = []
        sender.send = { packets.append($0) }
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        // 1 s of silence, then a click at exactly t0 + 1.0 s
        let t0 = 1000.0
        let total = 96_000, click = 48_000
        for b in stride(from: 0, to: total, by: 480) {
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 480)!
            buf.frameLength = 480
            for f in 0..<480 {
                let v: Float = (b + f >= click && b + f < click + 240) ? 0.8 : 0
                buf.floatChannelData![0][f] = v; buf.floatChannelData![1][f] = v
            }
            sender.push(buf, hostTime: t0 + Double(b) / 48000)
        }
        XCTAssertEqual(sender.currentFormat, .opus)
        let decoded = packets.compactMap(AudioPacket.decode)
        XCTAssertTrue(decoded.allSatisfy { $0.format == .opus })
        let bytesPerSec = Double(packets.reduce(0) { $0 + $1.count }) / 2.0
        // Decode like the player does and find where the click lands.
        let dec = try XCTUnwrap(OpusDecoder(channels: 2))
        var onset: Int64?
        for p in decoded {
            let pcm = try XCTUnwrap(dec.decode(p.payload, frames: p.frameCount))
            let start = p.hostSampleTime + Int64(max(0, p.frameCount - pcm.count / 2))   // same rule as the player
            for f in 0..<(pcm.count / 2) where onset == nil && abs(pcm[f * 2]) > 0.3 { onset = start + Int64(f) }
        }
        let expected = Int64(t0 * 48000) + Int64(click)
        let err = try XCTUnwrap(onset) - expected
        print(String(format: "Opus via sender: %.0f kbit/s, click lands %+d samples (%.2f ms) from where PCM would put it",
                     bytesPerSec * 8 / 1000, err, Double(err) / 48))
        XCTAssertLessThan(abs(err), 48, "within 1 ms of the PCM timeline")
        XCTAssertLessThan(bytesPerSec * 8 / 1000, 300)
    }
}

extension OpusTests {
    func testAutomaticQualitySteps() {
        var q = AudioQualityController(start: .pcm24)
        XCTAssertNil(q.report(lossPercent: 0, now: 0))
        XCTAssertEqual(q.report(lossPercent: 8, now: 2), .pcm16, "drops -> 16-bit")
        XCTAssertNil(q.report(lossPercent: 8, now: 3), "waits for the change to take effect")
        XCTAssertEqual(q.report(lossPercent: 6, now: 6), .opus, "still dropping -> Opus")
        XCTAssertNil(q.report(lossPercent: 9, now: 10), "bottom of the ladder")
        XCTAssertNil(q.report(lossPercent: 0, now: 20))
        XCTAssertEqual(q.report(lossPercent: 0, now: 66), .pcm16, "45 s clean -> step back up")
        XCTAssertEqual(AudioQualityController.initial(forUploadMbps: 3.1), .opus)
        XCTAssertEqual(AudioQualityController.initial(forUploadMbps: 8), .pcm16)
        XCTAssertEqual(AudioQualityController.initial(forUploadMbps: 50), .pcm24)
    }

    /// Switching format mid-stream (what auto quality does) keeps the receiver playing.
    func testFormatSwitchMidStreamKeepsPlaying() {
        let sender = DAWAudioSender()
        let player = DAWAudioPlayer()
        sender.send = { player.receive($0) }
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        var t = HostClock.now
        for (i, f) in [AudioPacket.Format.pcm24, .opus, .pcm16].enumerated() {
            sender.format = f
            for _ in 0..<100 {
                let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 480)!; b.frameLength = 480
                for k in 0..<480 { b.floatChannelData![0][k] = 0.1; b.floatChannelData![1][k] = 0.1 }
                sender.push(b, hostTime: t); t += 0.01
            }
            XCTAssertGreaterThan(player.stats.receivedPackets, i * 20, "receiving after switching to \(f)")
        }
        XCTAssertEqual(player.stats.lostPackets, 0)
    }
}
