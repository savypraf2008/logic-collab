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
        let recDevice = bh.id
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
        let recKeep = EngineKeepAlive(rec, restore: { try? rec.inputNode.auAudioUnit.setDeviceID(recDevice) }, shouldRun: { true })
        defer { _ = recKeep }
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
        let recDevice = bh.id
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
        // Player's device first (switching it would stop an already-running recorder).
        let feed = DAWAudioPlayer(channels: 2, direct: true)
        try feed.start()
        var map = [Int](repeating: -1, count: bh.outputChannels)
        map[2] = 0; map[3] = 1
        try feed.setOutputDevice(bh.id, channelMap: map)
        defer { feed.stop() }
        try rec.start()
        let recKeep = EngineKeepAlive(rec, restore: { try? rec.inputNode.auAudioUnit.setDeviceID(recDevice) }, shouldRun: { true })
        defer { _ = recKeep }
        defer { rec.stop() }
        Thread.sleep(forTimeInterval: 0.2)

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

extension BlackHoleTests {
    /// Studio sync: the host's DAW monitor and a guest's live audio are played by
    /// two separate players at the same fixed delay. A beat in the music and the
    /// guest's note played on that beat must come out at the same instant.
    func testDAWAndGuestMonitorsComeOutTogether() throws {
        guard ProcessInfo.processInfo.environment["LC_BLACKHOLE"] != nil else { throw XCTSkip("set LC_BLACKHOLE=1") }
        let bh = try XCTUnwrap(AudioDevices.all().first { $0.name.contains("BlackHole 16ch") })

        let rec = AVAudioEngine()
        try rec.inputNode.auAudioUnit.setDeviceID(bh.id)
        let recDevice = bh.id
        let fmt = rec.inputNode.inputFormat(forBus: 0)
        var onsets = [Int: Double]()
        let lock = NSLock()
        rec.inputNode.installTap(onBus: 0, bufferSize: 256, format: fmt) { buf, when in
            guard let d = buf.floatChannelData else { return }
            let t0 = HostClock.seconds(fromMachTime: when.hostTime)
            for c in [0, 2] {
                lock.withLock {
                    guard onsets[c] == nil else { return }
                    for f in 0..<Int(buf.frameLength) where abs(d[c][f]) > 0.2 {
                        onsets[c] = t0 + Double(f) / fmt.sampleRate; break
                    }
                }
            }
        }
        func player(channel: Int) throws -> DAWAudioPlayer {
            let p = DAWAudioPlayer(channels: 1, direct: true)
            try p.start()
            var map = [Int](repeating: -1, count: bh.outputChannels)
            map[channel] = 0
            try p.setOutputDevice(bh.id, channelMap: map)
            return p
        }
        let dawMonitor = try player(channel: 0)    // "Logic" (host DAW, delayed)
        let guestMonitor = try player(channel: 2)  // "guest singing on the beat"
        defer { dawMonitor.stop(); guestMonitor.stop() }
        Thread.sleep(forTimeInterval: 0.5)   // let BlackHole settle after the previous test's engines stop
        try rec.start()          // after the players own the device (see testRecorderSurvives…)
        let recKeep = EngineKeepAlive(rec, restore: { try? rec.inputNode.auAudioUnit.setDeviceID(recDevice) }, shouldRun: { true })
        defer { _ = recKeep }
        defer { rec.stop() }
        Thread.sleep(forTimeInterval: 0.2)

        // The guest's audio arrives ~180 ms later over the network than the
        // DAW audio is produced locally, but both carry the same host timestamp.
        let start = Int64(HostClock.now * 48000)
        let beat = start + 24_000
        func packet(_ t: Int64, _ seq: UInt32) -> Data {
            AudioPacket(sequence: seq, hostSampleTime: t, sampleRate: 48000, channels: 1, format: .float32,
                        samples: (0..<240).map { i in t + Int64(i) >= beat ? (i % 2 == 0 ? 0.7 : -0.7) : 0 }).encoded()
        }
        dawMonitor.receive(packet(start, 0)); guestMonitor.receive(packet(start, 0))
        dawMonitor.setFixedDelay(0.4); guestMonitor.setFixedDelay(0.4)
        var t = start + 240, seq: UInt32 = 1
        var guestQueue: [(Double, Data)] = []
        let end = HostClock.now + 1.8
        while HostClock.now < end {
            let now = HostClock.now
            while t < Int64(now * 48000) + 480 {
                let d = packet(t, seq)
                dawMonitor.receive(d)                          // local, immediate
                guestQueue.append((now + 0.18, d))             // network-delayed
                t += 240; seq += 1
            }
            while let first = guestQueue.first, first.0 <= now { guestMonitor.receive(first.1); guestQueue.removeFirst() }
            Thread.sleep(forTimeInterval: 0.002)
        }
        let o = lock.withLock { onsets }
        let daw = try XCTUnwrap(o[0], "no DAW beat heard"), guest = try XCTUnwrap(o[2], "no guest note heard")
        print(String(format: "Studio sync: guest note vs DAW beat = %+.2f ms apart (beat heard %.0f ms after it was played)",
                     (guest - daw) * 1000, (daw - Double(beat) / 48000) * 1000))
        XCTAssertEqual(guest, daw, accuracy: 0.003, "within 3 ms")
    }

    /// Logic -> BlackHole 2ch -> DeviceAudioCapture keeps host-clock timestamps.
    func testDeviceCaptureTimestamps() throws {
        guard ProcessInfo.processInfo.environment["LC_BLACKHOLE"] != nil else { throw XCTSkip("set LC_BLACKHOLE=1") }
        let bh2 = try XCTUnwrap(AudioDevices.all().first { $0.name.contains("BlackHole 2ch") })
        let logic = DAWAudioPlayer(channels: 2)      // stands in for Logic's output
        try logic.start()
        try logic.setOutputDevice(bh2.id)
        defer { logic.stop() }
        let cap = DeviceAudioCapture()
        var onset: Double?
        let lock = NSLock()
        cap.onBuffer = { buf, t in
            guard let d = buf.floatChannelData else { return }
            lock.withLock {
                guard onset == nil else { return }
                for f in 0..<Int(buf.frameLength) where abs(d[0][f]) > 0.2 { onset = t + Double(f) / 48000; break }
            }
        }
        try cap.start(deviceNameContains: "BlackHole 2ch")
        defer { cap.stop() }

        let start = Int64(HostClock.now * 48000)
        let burst = start + 24_000
        logic.receive(AudioPacket(sequence: 0, hostSampleTime: start, sampleRate: 48000, channels: 2, format: .pcm24,
                                  samples: [Float](repeating: 0, count: 480)).encoded())
        logic.setFixedDelay(0.2)
        var t = start + 240, seq: UInt32 = 1
        while t < start + 60_000 {
            let s = (0..<240).flatMap { i -> [Float] in let v: Float = t + Int64(i) >= burst ? (i % 2 == 0 ? 0.6 : -0.6) : 0; return [v, v] }
            logic.receive(AudioPacket(sequence: seq, hostSampleTime: t, sampleRate: 48000, channels: 2, format: .pcm24, samples: s).encoded())
            t += 240; seq += 1
        }
        let deadline = Date().addingTimeInterval(2)
        while lock.withLock({ onset }) == nil, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        let heard = try XCTUnwrap(lock.withLock { onset })
        let measured = heard - Double(burst) / 48000
        print(String(format: "BlackHole 2ch capture: burst played at T+200 ms, captured stamped T+%.1f ms", measured * 1000))
        XCTAssertEqual(measured, 0.2, accuracy: 0.01)
    }
}

extension BlackHoleTests {
    /// The studio sync switch: Logic audio produced in real time (10 ms chunks,
    /// like the BlackHole capture) is heard near-live, then 400 ms delayed after
    /// switching on, then near-live again after switching off.
    func testStudioSyncToggleTiming() throws {
        guard ProcessInfo.processInfo.environment["LC_BLACKHOLE"] != nil else { throw XCTSkip("set LC_BLACKHOLE=1") }
        let bh = try XCTUnwrap(AudioDevices.all().first { $0.name.contains("BlackHole 16ch") })
        let rec = AVAudioEngine()
        try rec.inputNode.auAudioUnit.setDeviceID(bh.id)
        let recDevice = bh.id
        let fmt = rec.inputNode.inputFormat(forBus: 0)
        var onsets: [Double] = []
        var armed = true
        var tapPeak: Float = 0
        var tapCalls = 0
        var playerPeak: Float = 0
        let lock = NSLock()
        rec.inputNode.installTap(onBus: 0, bufferSize: 256, format: fmt) { buf, when in
            guard let d = buf.floatChannelData else { return }
            let t0 = HostClock.seconds(fromMachTime: when.hostTime)
            lock.withLock {
                tapCalls += 1
                for f in 0..<Int(buf.frameLength) {
                    tapPeak = max(tapPeak, abs(d[0][f]))
                    let loud = abs(d[0][f]) > 0.2
                    if loud && armed { onsets.append(t0 + Double(f) / fmt.sampleRate); armed = false }
                    if !loud && !armed { armed = true }
                }
            }
        }
        // Configure the player's device first: switching an engine's device
        // reconfigures BlackHole and would stop a recorder that's already running.
        let monitor = DAWAudioPlayer(channels: 1, direct: true)
        monitor.initialLatency = 0.03
        try monitor.start()
        var map = [Int](repeating: -1, count: bh.outputChannels); map[0] = 0
        try monitor.setOutputDevice(bh.id, channelMap: map)
        defer { monitor.stop() }
        try rec.start()
        let recKeep = EngineKeepAlive(rec, restore: { try? rec.inputNode.auAudioUnit.setDeviceID(recDevice) }, shouldRun: { true })
        defer { _ = recKeep }
        defer { rec.stop() }
        Thread.sleep(forTimeInterval: 0.2)

        // Three clicks (20 ms each) at 0.5 s, 1.5 s, 2.5 s; switch on at 1.0 s, off at 2.0 s.
        let start = Int64(HostClock.now * 48000)
        let clicks = [24_000, 72_000, 120_000].map { start + Int64($0) }
        var t = start, seq: UInt32 = 0
        var switchedOn = false, switchedOff = false
        while t < start + 160_000 {
            let now = Int64(HostClock.now * 48000)
            while t <= now {   // only what has "happened" so far, like a live capture
                let s = (0..<480).map { i -> Float in
                    let x = t + Int64(i)
                    return clicks.contains { x >= $0 && x < $0 + 960 } ? (i % 2 == 0 ? 0.7 : -0.7) : 0
                }
                monitor.receive(AudioPacket(sequence: seq, hostSampleTime: t, sampleRate: 48000, channels: 1,
                                            format: .float32, samples: s).encoded())
                t += 480; seq += 1
            }
            playerPeak = max(playerPeak, monitor.stats.peakL)
            if !switchedOn, now - start > 48_000 { monitor.setFixedDelay(0.4); switchedOn = true }
            if !switchedOff, now - start > 96_000 { monitor.setDelay(0.03, fixed: false); switchedOff = true }
            Thread.sleep(forTimeInterval: 0.004)
        }
        Thread.sleep(forTimeInterval: 0.6)
        let o = lock.withLock { onsets }
        let st = monitor.stats
        print("debug: tapCalls \(tapCalls) tapPeak \(tapPeak) playerPeak \(playerPeak) latency \(monitor.latencyInfo), onsets \(o.count), received \(st.receivedPackets), late \(st.latePackets), buffer \(Int(st.bufferMs)) ms, delay \(monitor.currentDelay.map { Int($0 * 1000) } ?? -1) ms")
        guard o.count == 3 else { XCTFail("expected 3 clicks, heard \(o.count)"); return }
        let delays = zip(o, clicks).map { ($0 - Double($1) / 48000) * 1000 }
        print("Sync toggle: click heard after", delays.map { String(format: "%.0f ms", $0) }, "(off, ON, off)")
        XCTAssertLessThan(delays[0], 80, "sync off: near-live")
        XCTAssertEqual(delays[1], 400, accuracy: 5, "sync on: exactly the sync delay")
        XCTAssertLessThan(delays[2], 80, "sync off again: back to near-live immediately")
    }
}

extension BlackHoleTests {
    /// A recorder already listening on BlackHole keeps working after another
    /// engine switches onto the same device (e.g. a second guest joins). This
    /// is the exact order that made the recorder go silent before EngineKeepAlive.
    func testRecorderSurvivesAnotherEngineSwitchingDevice() throws {
        guard ProcessInfo.processInfo.environment["LC_BLACKHOLE"] != nil else { throw XCTSkip("set LC_BLACKHOLE=1") }
        let bh = try XCTUnwrap(AudioDevices.all().first { $0.name.contains("BlackHole 16ch") })
        let rec = AVAudioEngine()
        try rec.inputNode.auAudioUnit.setDeviceID(bh.id)
        let recDevice = bh.id
        var calls = 0, peak: Float = 0
        let lock = NSLock()
        let fmt = rec.inputNode.inputFormat(forBus: 0)
        rec.inputNode.installTap(onBus: 0, bufferSize: 512, format: fmt) { buf, _ in
            lock.withLock { calls += 1; if let d = buf.floatChannelData { for f in 0..<Int(buf.frameLength) { peak = max(peak, abs(d[0][f])) } } }
        }
        try rec.start()                                                           // already listening...
        let recKeep = EngineKeepAlive(rec, restore: { try? rec.inputNode.auAudioUnit.setDeviceID(recDevice) }, shouldRun: { true })
        defer { _ = recKeep }
        let keep = EngineKeepAlive(rec, restore: { try? rec.inputNode.auAudioUnit.setDeviceID(bh.id) }, shouldRun: { true })
        defer { rec.stop(); _ = keep }
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        let p = DAWAudioPlayer(channels: 1, direct: true)                        // ...then another engine joins the device
        try p.start()
        var map = [Int](repeating: -1, count: bh.outputChannels); map[0] = 0
        try p.setOutputDevice(bh.id, channelMap: map)
        defer { p.stop() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        lock.withLock { calls = 0; peak = 0 }
        var t = Int64(HostClock.now * 48000), seq: UInt32 = 0
        p.receive(AudioPacket(sequence: 0, hostSampleTime: t, sampleRate: 48000, channels: 1, format: .float32,
                              samples: [Float](repeating: 0.5, count: 480)).encoded())
        p.setFixedDelay(0.1)
        let end = Date().addingTimeInterval(1.2)
        while Date() < end {
            while t < Int64(HostClock.now * 48000) + 4800 {
                p.receive(AudioPacket(sequence: seq, hostSampleTime: t, sampleRate: 48000, channels: 1, format: .float32,
                                      samples: [Float](repeating: 0.5, count: 480)).encoded())
                t += 480; seq += 1
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))   // lets the restart notification run
        }
        let (c, pk) = lock.withLock { (calls, peak) }
        print("Recorder after device switch: \(c) buffers, peak \(pk)")
        XCTAssertGreaterThan(c, 5, "recorder must keep running")
        XCTAssertEqual(pk, 0.5, accuracy: 0.01, "and still hear BlackHole, not the default mic")
    }
}
