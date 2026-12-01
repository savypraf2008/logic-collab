import AVFoundation
import CollabProtocol
@testable import DAWAudio
import XCTest

/// Hardware check (opt-in: LC_BLACKHOLE=1): stream packets into BlackHole at a
/// fixed delay, then record BlackHole's input side the way Logic would, and
/// verify the tone arrives exactly `delay` after its timestamp.
final class BlackHoleTests: XCTestCase {
    func testFixedDelayFeedReachesLogicInput() throws {
        guard ProcessInfo.processInfo.environment["LC_BLACKHOLE"] != nil else { throw XCTSkip("set LC_BLACKHOLE=1") }
        let devices = AudioDevices.all().filter { $0.name.contains("BlackHole 2ch") }
        let bh = try XCTUnwrap(devices.first, "BlackHole 2ch not installed")

        // "Logic": record from BlackHole input
        let rec = AVAudioEngine()
        try rec.inputNode.auAudioUnit.setDeviceID(bh.id)
        var onsetHostTime: Double?
        let fmt = rec.inputNode.inputFormat(forBus: 0)
        let inLatency = rec.inputNode.presentationLatency
        var maxSeen: Float = 0
        rec.inputNode.installTap(onBus: 0, bufferSize: 256, format: fmt) { buf, when in
            guard onsetHostTime == nil, let d = buf.floatChannelData else { return }
            for f in 0..<Int(buf.frameLength) {
                maxSeen = max(maxSeen, abs(d[0][f]))
                if abs(d[0][f]) > 0.2 {
                    let t = HostClock.seconds(fromMachTime: when.hostTime) - inLatency
                    onsetHostTime = t + Double(f) / fmt.sampleRate
                    break
                }
            }
        }
        try rec.start()
        defer { rec.stop() }

        // Host feed: fixed 300 ms delay into BlackHole
        let feed = DAWAudioPlayer()
        try feed.start()
        try feed.setOutputDevice(bh.id)
        defer { feed.stop() }
        let delay = 0.3
        let start = Int64(HostClock.now * 48000)
        feed.receive(AudioPacket(sequence: 0, hostSampleTime: start, sampleRate: 48000, channels: 1, format: .pcm24,
                                 samples: [Float](repeating: 0, count: 320)).encoded())
        feed.setFixedDelay(delay)

        // Silence for 0.5 s then a loud burst, stamped on the host timeline.
        let burstAt = start + 24_000
        var t = start + 320
        var seq: UInt32 = 1
        while t < start + 48_000 {
            let samples = (0..<320).map { i -> Float in t + Int64(i) >= burstAt ? (i % 2 == 0 ? 0.8 : -0.8) : 0 }
            feed.receive(AudioPacket(sequence: seq, hostSampleTime: t, sampleRate: 48000, channels: 1,
                                     format: .pcm24, samples: samples).encoded())
            seq += 1; t += 320
        }
        let deadline = Date().addingTimeInterval(2.5)
        while onsetHostTime == nil, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }

        guard let onset = onsetHostTime else {
            XCTFail("no signal on BlackHole input (max \(maxSeen)) — microphone permission for this terminal may be off")
            return
        }
        let measured = onset - Double(burstAt) / 48000
        print(String(format: "BlackHole: burst stamped T arrived at Logic's input at T + %.1f ms (target %.0f ms)", measured * 1000, delay * 1000))
        XCTAssertEqual(measured, delay, accuracy: 0.015)
    }
}

extension BlackHoleTests {
    /// Second participant routed to inputs 3-4 of BlackHole 16ch, 32-bit float.
    func testChannelMapPlacesStreamOnInputs3And4() throws {
        guard ProcessInfo.processInfo.environment["LC_BLACKHOLE"] != nil else { throw XCTSkip("set LC_BLACKHOLE=1") }
        let bh = try XCTUnwrap(AudioDevices.all().first { $0.name.contains("BlackHole 16ch") }, "BlackHole 16ch not installed")

        let rec = AVAudioEngine()
        try rec.inputNode.auAudioUnit.setDeviceID(bh.id)
        let fmt = rec.inputNode.inputFormat(forBus: 0)
        var peaks = [Float](repeating: 0, count: Int(fmt.channelCount))
        let lock = NSLock()
        rec.inputNode.installTap(onBus: 0, bufferSize: 512, format: fmt) { buf, _ in
            guard let d = buf.floatChannelData else { return }
            lock.withLock {
                for c in 0..<Int(buf.format.channelCount) {
                    for f in 0..<Int(buf.frameLength) { peaks[c] = max(peaks[c], abs(d[c][f])) }
                }
            }
        }
        try rec.start()
        defer { rec.stop() }

        let feed = DAWAudioPlayer(channels: 2, direct: true)
        try feed.start()
        var map = [Int](repeating: -1, count: bh.outputChannels)
        map[2] = 0; map[3] = 1
        try feed.setOutputDevice(bh.id, channelMap: map)
        defer { feed.stop() }

        var t = Int64(HostClock.now * 48000)
        let end = Date().addingTimeInterval(1.2)
        var seq: UInt32 = 0
        while Date() < end {
            // L = 0.5, R = 0.25 so we can tell channels apart
            let s = (0..<240).flatMap { i -> [Float] in [(i % 2 == 0 ? 0.5 : -0.5), (i % 2 == 0 ? 0.25 : -0.25)] }
            feed.receive(AudioPacket(sequence: seq, hostSampleTime: t, sampleRate: 48000, channels: 2,
                                     format: .float32, samples: s).encoded())
            seq += 1; t += 240
            Thread.sleep(forTimeInterval: 0.004)
        }
        let p = lock.withLock { peaks }
        print("BlackHole 16ch input peaks:", p.prefix(6).map { String(format: "%.2f", $0) })
        XCTAssertLessThan(p[0], 0.01); XCTAssertLessThan(p[1], 0.01)
        XCTAssertEqual(p[2], 0.5, accuracy: 0.01)
        XCTAssertEqual(p[3], 0.25, accuracy: 0.01)
    }
}
