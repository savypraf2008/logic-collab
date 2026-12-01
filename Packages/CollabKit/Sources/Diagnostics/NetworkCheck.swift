import CoreWLAN
import Darwin
import Foundation
import SystemConfiguration

/// Pre-session network check: how you're connected, whether a VPN is in the way,
/// whether direct connections will work (NAT), real UDP latency/jitter/loss
/// (the kind audio uses), and upload/download speed.
public enum NetworkCheck {
    public enum Verdict: Int, Comparable, Sendable {
        case good = 0, ok = 1, risky = 2, bad = 3
        public static func < (a: Verdict, b: Verdict) -> Bool { a.rawValue < b.rawValue }
        public var label: String { ["Good", "OK", "Risky", "Bad"][rawValue] }
    }

    public struct Item: Identifiable, Sendable {
        public var id: String { title }
        public var title: String
        public var value: String
        public var verdict: Verdict
        public var advice: String?
    }

    public struct Report: Sendable {
        public var items: [Item]
        public var uploadMbps: Double?
        public var downloadMbps: Double?
        public var overall: Verdict { items.map(\.verdict).max() ?? .ok }
        /// How many guests the host's upload can carry at a given per-guest rate.
        public func guestsSupported(perGuestMbps: Double) -> Int {
            guard let up = uploadMbps else { return 0 }
            return max(0, min(4, Int((up * 0.8) / perGuestMbps)))
        }
    }

    // MARK: Connection type

    public enum Link: Equatable, Sendable { case ethernet, wifi(rssi: Int?), other(String), none }

    public static func primaryLink() -> Link {
        guard let store = SCDynamicStoreCreate(nil, "LogicCollab" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let name = global["PrimaryInterface"] as? String else { return .none }
        let wifiNames = CWWiFiClient.shared().interfaceNames() ?? []
        if wifiNames.contains(name) {
            let rssi = CWWiFiClient.shared().interface(withName: name)?.rssiValue()
            return .wifi(rssi: rssi.flatMap { $0 == 0 ? nil : $0 })
        }
        if name.hasPrefix("en") { return .ethernet }
        return .other(name)
    }

    static func linkItem(_ link: Link) -> Item {
        switch link {
        case .ethernet:
            return Item(title: "Connection", value: "Ethernet cable", verdict: .good)
        case .wifi(let rssi):
            guard let rssi else {
                return Item(title: "Connection", value: "Wi-Fi", verdict: .ok,
                            advice: "Ethernet is steadier. On Wi-Fi, sit close to the router.")
            }
            let v: Verdict = rssi >= -60 ? .ok : rssi >= -70 ? .risky : .bad
            return Item(title: "Connection", value: "Wi-Fi, signal \(rssi) dBm (\(rssi >= -60 ? "strong" : rssi >= -70 ? "fair" : "weak"))",
                        verdict: v, advice: "Use an Ethernet cable if you can, or move closer to the router.")
        case .other(let name):
            return Item(title: "Connection", value: "Through \(name)", verdict: .risky,
                        advice: "Looks like a VPN, hotspot or tethered phone. Home Wi-Fi or Ethernet works better.")
        case .none:
            return Item(title: "Connection", value: "Not connected", verdict: .bad, advice: "Connect to the internet.")
        }
    }

    // MARK: VPN

    /// Tunnels with a real (non link-local) address: WARP/1.1.1.1, corporate VPNs, etc.
    public static func activeVPNInterfaces() -> [String] {
        var result = Set<String>()
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let name = String(cString: ptr.pointee.ifa_name)
            guard name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") || name.hasPrefix("tun"),
                  let sa = ptr.pointee.ifa_addr, (ptr.pointee.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            if sa.pointee.sa_family == UInt8(AF_INET) {
                let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                let b0 = UInt8(truncatingIfNeeded: addr)
                if !(b0 == 169) { result.insert(name) }      // skip 169.254 link-local
            } else if sa.pointee.sa_family == UInt8(AF_INET6) {
                let b0 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr.__u6_addr.__u6_addr8.0 }
                if b0 & 0xE0 == 0x20 { result.insert(name) } // global unicast 2000::/3 (not fe80 link-local)
            }
        }
        return result.sorted()
    }

    static func vpnItem(_ tunnels: [String]) -> Item {
        tunnels.isEmpty
            ? Item(title: "VPN", value: "None", verdict: .good)
            : Item(title: "VPN", value: "Active (\(tunnels.joined(separator: ", ")))", verdict: .risky,
                   advice: "Turn off VPNs (e.g. Cloudflare WARP / 1.1.1.1) during sessions: they add delay and can block direct connections.")
    }

    // MARK: Run

    /// Runs everything (about 10 seconds). `includeSpeed` uploads ~8 MB and
    /// downloads ~20 MB to Cloudflare's public speed-test endpoints.
    public static func run(includeSpeed: Bool = true, progress: @escaping @Sendable (String) -> Void = { _ in }) async -> Report {
        var items: [Item] = []
        progress("Checking how you're connected…")
        items.append(linkItem(primaryLink()))
        items.append(vpnItem(activeVPNInterfaces()))

        progress("Checking whether direct connections work…")
        let nat = await Task.detached { STUNProbe.natCheck() }.value
        items.append(natItem(nat))

        progress("Measuring latency, jitter and packet loss…")
        let ping = await Task.detached { STUNProbe.ping(count: 20) }.value
        items.append(contentsOf: pingItems(ping))

        var up: Double?, down: Double?
        if includeSpeed {
            progress("Measuring upload speed…")
            up = await SpeedTest.upload()
            progress("Measuring download speed…")
            down = await SpeedTest.download()
            items.append(contentsOf: speedItems(up: up, down: down))
        }
        return Report(items: items, uploadMbps: up, downloadMbps: down)
    }

    static func natItem(_ nat: STUNProbe.NATResult) -> Item {
        switch nat {
        case .blocked:
            return Item(title: "Direct connections", value: "UDP blocked", verdict: .bad,
                        advice: "This network blocks the traffic sessions use (common on campus/office Wi-Fi). Use home internet, or add a TURN server in Settings.")
        case .cone:
            return Item(title: "Direct connections", value: "Supported", verdict: .good)
        case .symmetric:
            return Item(title: "Direct connections", value: "Strict NAT", verdict: .risky,
                        advice: "Connecting may fail if the other person is also on a strict network. If it does, add a TURN server in Settings.")
        }
    }

    static func pingItems(_ p: STUNProbe.PingResult) -> [Item] {
        guard p.received > 0, let avg = p.averageMs else {
            return [Item(title: "Latency", value: "No reply", verdict: .bad, advice: "Couldn't reach the internet over UDP.")]
        }
        let lat: Verdict = avg < 40 ? .good : avg < 100 ? .ok : .risky
        let jit: Verdict = p.jitterMs < 10 ? .good : p.jitterMs < 30 ? .ok : .risky
        let loss = p.lossPercent
        let los: Verdict = loss == 0 ? .good : loss <= 5 ? .risky : .bad
        return [
            Item(title: "Latency to the internet", value: String(format: "%.0f ms", avg), verdict: lat,
                 advice: lat > .ok ? "High before you even reach your partner. Check for downloads, VPNs or a busy network." : nil),
            Item(title: "Jitter", value: String(format: "%.0f ms", p.jitterMs), verdict: jit,
                 advice: jit > .ok ? "Your connection is uneven (usually Wi-Fi or other traffic). Expect a bigger audio buffer." : nil),
            Item(title: "Packet loss", value: String(format: "%.0f%%", loss), verdict: los,
                 advice: los > .good ? "Some packets get lost: live audio may click. Use Ethernet, stop other uploads, and record lossless takes." : nil),
        ]
    }

    /// Per-guest upload a host needs at default settings (24-bit audio + 4 Mbit/s screen + camera).
    public static let hostPerGuestMbps = 7.5
    /// With 16-bit audio, 2 Mbit/s screen, camera off.
    public static let hostPerGuestLowMbps = 3.8
    /// What a guest sends: live audio + camera + voice.
    public static let guestUploadMbps = 3.5

    static func speedItems(up: Double?, down: Double?) -> [Item] {
        var items: [Item] = []
        if let up {
            let v: Verdict = up >= hostPerGuestMbps * 1.25 ? .good : up >= hostPerGuestLowMbps * 1.25 ? .ok : up >= guestUploadMbps ? .risky : .bad
            let guests = max(0, min(4, Int(up * 0.8 / hostPerGuestMbps)))
            let advice: String? = switch v {
            case .good: nil
            case .ok: "Enough to host 1 guest at full quality, or more with Settings ▸ 16-bit audio and a 2 Mbit/s screen."
            case .risky: "Fine for joining. To host, use Settings ▸ 16-bit audio, a 2 Mbit/s screen and cameras off."
            case .bad: "Too slow to host and tight for joining. Stop other uploads or try another network."
            }
            items.append(Item(title: "Upload speed", value: String(format: "%.1f Mbit/s", up) + (guests > 0 ? " (hosts \(guests) guest\(guests == 1 ? "" : "s") at full quality)" : ""),
                              verdict: v, advice: advice))
        } else {
            items.append(Item(title: "Upload speed", value: "Couldn't measure", verdict: .ok))
        }
        if let down {
            let v: Verdict = down >= 15 ? .good : down >= 8 ? .ok : .risky
            items.append(Item(title: "Download speed", value: String(format: "%.1f Mbit/s", down), verdict: v,
                              advice: v > .ok ? "A guest receives ~7 Mbit/s (audio + screen + cameras). Close streaming and downloads." : nil))
        }
        return items
    }
}

// MARK: - STUN (the same UDP path WebRTC uses)

public enum STUNProbe {
    public static let servers: [(String, UInt16)] = [("stun.cloudflare.com", 3478), ("stun.l.google.com", 19302)]

    public enum NATResult: Sendable { case cone, symmetric, blocked }

    public struct PingResult: Sendable {
        public var sent: Int
        public var received: Int
        public var rtts: [Double]   // ms
        public var averageMs: Double? { rtts.isEmpty ? nil : rtts.reduce(0, +) / Double(rtts.count) }
        public var jitterMs: Double {
            guard rtts.count > 1 else { return 0 }
            return zip(rtts, rtts.dropFirst()).map { abs($0 - $1) }.reduce(0, +) / Double(rtts.count - 1)
        }
        public var lossPercent: Double { sent == 0 ? 0 : Double(sent - received) / Double(sent) * 100 }
    }

    /// Asks two STUN servers from the same socket: if they see the same public
    /// port, direct (peer-to-peer) connections work; if not, the NAT is strict.
    public static func natCheck() -> NATResult {
        guard let sock = UDPSocket() else { return .blocked }
        let mapped = servers.compactMap { s in sock.binding(host: s.0, port: s.1, timeout: 2)?.mapped }
        guard !mapped.isEmpty else { return .blocked }
        return Set(mapped.map(\.port)).count <= 1 ? .cone : .symmetric
    }

    /// `count` STUN round trips, 100 ms apart, to the first server.
    public static func ping(count: Int) -> PingResult {
        guard let sock = UDPSocket() else { return PingResult(sent: count, received: 0, rtts: []) }
        var rtts: [Double] = []
        for _ in 0..<count {
            if let r = sock.binding(host: servers[0].0, port: servers[0].1, timeout: 1) { rtts.append(r.rttMs) }
            usleep(100_000)
        }
        return PingResult(sent: count, received: rtts.count, rtts: rtts)
    }

    /// Builds a STUN Binding Request (RFC 5389).
    static func bindingRequest(id: [UInt8]) -> [UInt8] {
        [0x00, 0x01, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42] + id
    }

    /// Parses XOR-MAPPED-ADDRESS (or MAPPED-ADDRESS) from a Binding Success Response.
    static func parseMapped(_ b: [UInt8], id: [UInt8]) -> (ip: String, port: UInt16)? {
        guard b.count >= 20, b[0] == 0x01, b[1] == 0x01, Array(b[8..<20]) == id else { return nil }
        var i = 20
        while i + 4 <= b.count {
            let type = UInt16(b[i]) << 8 | UInt16(b[i + 1])
            let len = Int(UInt16(b[i + 2]) << 8 | UInt16(b[i + 3]))
            let v = i + 4
            guard v + len <= b.count else { break }
            if (type == 0x0020 || type == 0x0001), len >= 8, b[v + 1] == 0x01 {
                var port = UInt16(b[v + 2]) << 8 | UInt16(b[v + 3])
                var ip = Array(b[(v + 4)..<(v + 8)])
                if type == 0x0020 {
                    port ^= 0x2112
                    ip = zip(ip, [0x21, 0x12, 0xA4, 0x42]).map { $0 ^ $1 }
                }
                return (ip.map(String.init).joined(separator: "."), port)
            }
            i = v + ((len + 3) & ~3)
        }
        return nil
    }
}

/// Tiny blocking IPv4 UDP socket for STUN probes (run off the main thread).
final class UDPSocket {
    private let fd: Int32

    init?() {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = INADDR_ANY
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { close(fd); return nil }
    }

    deinit { close(fd) }

    func binding(host: String, port: UInt16, timeout: Double) -> (mapped: (ip: String, port: UInt16), rttMs: Double)? {
        guard var dest = Self.resolve(host, port) else { return nil }
        let id = (0..<12).map { _ in UInt8.random(in: 0...255) }
        let req = STUNProbe.bindingRequest(id: id)
        let start = Date()
        let sent = withUnsafePointer(to: &dest) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, req, req.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard sent == req.count else { return nil }
        var buf = [UInt8](repeating: 0, count: 512)
        while Date().timeIntervalSince(start) < timeout {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let left = Int32(max(1, (timeout - Date().timeIntervalSince(start)) * 1000))
            guard poll(&pfd, 1, left) > 0 else { return nil }
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { return nil }
            if let mapped = STUNProbe.parseMapped(Array(buf[0..<n]), id: id) {
                return (mapped, Date().timeIntervalSince(start) * 1000)
            }
        }
        return nil
    }

    static func resolve(_ host: String, _ port: UInt16) -> sockaddr_in? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let r = res, let a = r.pointee.ai_addr else { return nil }
        defer { freeaddrinfo(res) }
        return a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
    }
}

// MARK: - Speed test (Cloudflare's public speed-test endpoints)

public enum SpeedTest {
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    /// Mbit/s, best of two uploads of 4 MB.
    public static func upload() async -> Double? {
        var best: Double?
        for _ in 0..<2 {
            var req = URLRequest(url: URL(string: "https://speed.cloudflare.com/__up")!)
            req.httpMethod = "POST"
            let body = Data(count: 4_000_000)
            let start = Date()
            guard let (_, resp) = try? await session.upload(for: req, from: body),
                  (resp as? HTTPURLResponse)?.statusCode ?? 0 < 300 else { continue }
            let mbps = Double(body.count * 8) / Date().timeIntervalSince(start) / 1_000_000
            best = max(best ?? 0, mbps)
        }
        return best
    }

    /// Mbit/s, best of two downloads of 10 MB.
    public static func download() async -> Double? {
        var best: Double?
        for _ in 0..<2 {
            let start = Date()
            guard let (data, resp) = try? await session.data(from: URL(string: "https://speed.cloudflare.com/__down?bytes=10000000")!),
                  (resp as? HTTPURLResponse)?.statusCode ?? 0 < 300 else { continue }
            let mbps = Double(data.count * 8) / Date().timeIntervalSince(start) / 1_000_000
            best = max(best ?? 0, mbps)
        }
        return best
    }
}

// MARK: - Live connection quality (during a session)

/// Green / yellow / red for one connection, from WebRTC stats and our own
/// audio-packet loss counters.
public struct ConnectionQuality: Equatable, Sendable {
    public enum Level: Int, Comparable, Sendable {
        case good = 0, fair = 1, poor = 2
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public var rttMs: Double?
    /// % of video packets lost (either direction) over the last few seconds.
    public var videoLossPercent: Double = 0
    /// % of live audio packets lost or too late in the last few seconds.
    public var audioLossPercent: Double = 0
    /// Going through a TURN relay instead of direct.
    public var relayed = false

    public init(rttMs: Double? = nil, videoLossPercent: Double = 0, audioLossPercent: Double = 0, relayed: Bool = false) {
        self.rttMs = rttMs
        self.videoLossPercent = videoLossPercent
        self.audioLossPercent = audioLossPercent
        self.relayed = relayed
    }

    public var level: Level {
        let rtt = rttMs ?? 0
        if rtt > 450 || videoLossPercent > 8 || audioLossPercent > 3 { return .poor }
        if rtt > 300 || videoLossPercent > 2 || audioLossPercent > 0.5 { return .fair }
        return .good
    }

    public var summary: String {
        var parts: [String] = []
        if let r = rttMs { parts.append("\(Int(r)) ms") }
        parts.append(String(format: "%.1f%% audio loss", audioLossPercent))
        if videoLossPercent > 0.05 { parts.append(String(format: "%.1f%% video loss", videoLossPercent)) }
        if relayed { parts.append("via relay") }
        return parts.joined(separator: " · ")
    }

    public var advice: String? {
        switch level {
        case .good: return nil
        case .fair: return "Some delay or loss. Close other uploads; keep important takes lossless."
        case .poor: return "Unstable connection: live audio may drop out. Use Ethernet, turn off VPNs, lower quality in Settings, and record lossless takes."
        }
    }
}
