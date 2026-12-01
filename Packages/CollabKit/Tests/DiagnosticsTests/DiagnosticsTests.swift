@testable import Diagnostics
import XCTest

final class DiagnosticsTests: XCTestCase {
    func testParsesXorMappedAddress() {
        let id: [UInt8] = Array(1...12)
        // Binding Success, XOR-MAPPED-ADDRESS for 203.0.113.7:54321
        let port: UInt16 = 54321 ^ 0x2112
        let ip: [UInt8] = zip([203, 0, 113, 7], [0x21, 0x12, 0xA4, 0x42]).map { $0 ^ $1 }
        let attr: [UInt8] = [0x00, 0x20, 0x00, 0x08, 0x00, 0x01, UInt8(port >> 8), UInt8(port & 0xFF)] + ip
        let msg: [UInt8] = [0x01, 0x01, 0x00, UInt8(attr.count), 0x21, 0x12, 0xA4, 0x42] + id + attr
        let m = STUNProbe.parseMapped(msg, id: id)
        XCTAssertEqual(m?.ip, "203.0.113.7")
        XCTAssertEqual(m?.port, 54321)
        XCTAssertNil(STUNProbe.parseMapped(msg, id: Array(repeating: 0, count: 12)), "wrong transaction id")
    }

    func testQualityLevels() {
        XCTAssertEqual(ConnectionQuality(rttMs: 180).level, .good)
        XCTAssertEqual(ConnectionQuality(rttMs: 350).level, .fair)
        XCTAssertEqual(ConnectionQuality(rttMs: 180, audioLossPercent: 1).level, .fair)
        XCTAssertEqual(ConnectionQuality(rttMs: 180, videoLossPercent: 10).level, .poor)
        XCTAssertEqual(ConnectionQuality(rttMs: 500).level, .poor)
    }

    func testVerdictsAndGuestCapacity() {
        let fast = NetworkCheck.speedItems(up: 40, down: 100)
        XCTAssertEqual(fast.first?.verdict, .good)
        XCTAssertTrue(fast.first?.value.contains("4 guests") ?? false)
        XCTAssertEqual(NetworkCheck.speedItems(up: 5, down: 50).first?.verdict, .ok)
        XCTAssertEqual(NetworkCheck.speedItems(up: 2, down: 50).first?.verdict, .bad)
        let p = STUNProbe.PingResult(sent: 20, received: 18, rtts: [20, 22, 21, 60])
        let items = NetworkCheck.pingItems(p)
        XCTAssertEqual(items.first { $0.title == "Packet loss" }?.verdict, .bad)   // 10%
        XCTAssertEqual(NetworkCheck.vpnItem(["utun6"]).verdict, .risky)
        XCTAssertEqual(NetworkCheck.natItem(.symmetric).verdict, .risky)
    }

    /// Opt-in (LC_NETWORK=1): the real checks on this Mac.
    func testRealNetworkOnThisMac() throws {
        guard ProcessInfo.processInfo.environment["LC_NETWORK"] != nil else { throw XCTSkip("set LC_NETWORK=1") }
        print("link:", NetworkCheck.primaryLink(), "| VPN tunnels:", NetworkCheck.activeVPNInterfaces())
        let nat = STUNProbe.natCheck()
        let ping = STUNProbe.ping(count: 10)
        print("NAT:", nat, String(format: "| UDP latency %.0f ms, jitter %.1f ms, loss %.0f%%",
                                  ping.averageMs ?? -1, ping.jitterMs, ping.lossPercent))
        XCTAssertNotEqual(nat, .blocked)
        XCTAssertGreaterThan(ping.received, 5)
    }
}
