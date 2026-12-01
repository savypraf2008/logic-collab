import CollabProtocol
import CoreMIDI
@testable import DAWAudio
import XCTest

final class MIDITests: XCTestCase {
    /// The guest's note must appear on a virtual MIDI source that any app (Logic)
    /// can see, exactly `delay` after the host time the guest was hearing.
    func testVirtualSourceDeliversNoteAtScheduledTime() throws {
        let name = "Logic Collab – Test \(UUID().uuidString.prefix(4))"
        let source = try XCTUnwrap(MIDIVirtualSource(name: name))

        // A "Logic" client listening to that source
        var client = MIDIClientRef(), port = MIDIPortRef()
        var arrivals: [(UInt8, Double, Double)] = []
        let lock = NSLock()
        MIDIClientCreateWithBlock("test" as CFString, &client, nil)
        MIDIInputPortCreateWithBlock(client, "in" as CFString, &port) { list, _ in
            for p in list.unsafeSequence() {
                let status = p.pointee.data.0
                let stamp = HostClock.seconds(fromMachTime: p.pointee.timeStamp)
                lock.withLock { arrivals.append((status, HostClock.now, stamp)) }
            }
        }
        defer { MIDIClientDispose(client) }
        var found = false
        for i in 0..<MIDIGetNumberOfSources() where MIDIEndpointName(MIDIGetSource(i)) == name {
            MIDIPortConnectSource(port, MIDIGetSource(i), nil); found = true
        }
        XCTAssertTrue(found, "virtual source should be visible to other MIDI clients")

        let heard = HostClock.now
        source.send([0x90, 60, 100], at: heard + 0.25)   // note on, due in 250 ms
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let got = try XCTUnwrap(lock.withLock { arrivals.first })
        XCTAssertEqual(got.0, 0x90)
        let late = (got.1 - heard) * 1000
        let stamped = (got.2 - heard) * 1000
        print(String(format: "MIDI: packet timestamp %.2f ms, delivered %.1f ms after the guest's time (target 250)", stamped, late))
        XCTAssertEqual(stamped, 250, accuracy: 0.1, "timestamp DAWs record by is exact")
        XCTAssertEqual(late, 250, accuracy: 25, "delivery within MIDI server IPC latency, even on a busy machine")
    }

    func testDelayLockFreezesAfterThreeSeconds() {
        var d = DelayLock()
        d.observe(lateness: 0.31, now: 0)
        d.observe(lateness: 0.35, now: 1)
        XCTAssertNil(d.locked)
        d.observe(lateness: 0.30, now: 3.5)
        XCTAssertEqual(d.locked ?? 0, 0.39, accuracy: 1e-9)   // 0.35 + 0.04 headroom
    }
}
