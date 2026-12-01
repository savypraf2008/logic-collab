import CryptoKit
import Foundation

/// A permanent room: a fixed name + secret key. The same link works every
/// session, for up to 4 guests at a time, whenever the host has the room open.
///
///   logiccollab://room/praful-studio?k=Q7x9…
public struct RoomLink: Equatable, Sendable {
    public var name: String
    public var key: String

    public init(name: String, key: String) {
        self.name = RoomLink.sanitize(name)
        self.key = key
    }

    public static func newKey() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<16).map { _ in chars.randomElement(using: &rng)! })
    }

    public static func sanitize(_ s: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        let lowered = s.lowercased().replacingOccurrences(of: " ", with: "-")
        return String(lowered.filter { allowed.contains($0) }.prefix(40))
    }

    public var appURL: URL { URL(string: "logiccollab://room/\(name)?k=\(key)")! }

    /// Web link that opens the app (served by the repo's GitHub Pages site).
    public func webURL(base: String) -> URL { URL(string: "\(base)#\(name)?k=\(key)")! }

    /// Accepts the app link, the web link, or "name?k=key".
    public static func parse(_ text: String) -> RoomLink? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var tail = t
        if let r = t.range(of: "room/") { tail = String(t[r.upperBound...]) }
        else if let r = t.range(of: "#") { tail = String(t[r.upperBound...]) }
        let parts = tail.components(separatedBy: "?k=")
        guard parts.count == 2 else { return nil }
        let name = sanitize(parts[0])
        let key = parts[1].components(separatedBy: CharacterSet.alphanumerics.inverted).first ?? ""
        guard !name.isEmpty, key.count >= 8 else { return nil }
        return RoomLink(name: name, key: key)
    }

    /// Relay topic: derived from name + key, so it can't be guessed from the name.
    var topic: String {
        "lc" + SHA256.hash(data: Data("topic|\(name)|\(key)".utf8)).map { String(format: "%02x", $0) }.joined().prefix(40)
    }

    var symmetricKey: SymmetricKey {
        SymmetricKey(data: SHA256.hash(data: Data("key|\(name)|\(key)".utf8)))
    }
}

/// Serverless rendezvous for rooms over ntfy.sh (free public pub/sub, no account).
/// Only the invite/response codes pass through it, AES-GCM encrypted with the
/// room key; audio, video and files go directly between the Macs.
public final class RoomSignaling: @unchecked Sendable {
    public enum Message: Codable, Equatable, Sendable {
        case hello(from: String, name: String)
        case invite(to: String, code: String)
        case response(from: String, code: String)
        case full(to: String)
    }

    public let link: RoomLink
    public let server: URL
    public var onMessage: ((Message) -> Void)?
    private var task: Task<Void, Never>?
    private var seen = Set<String>()
    private let session: URLSession

    public init(link: RoomLink, server: URL = URL(string: "https://ntfy.sh")!) {
        self.link = link
        self.server = server
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 24 * 3600
        session = URLSession(configuration: cfg)
    }

    public func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.listenOnce()
                try? await Task.sleep(nanoseconds: 2_000_000_000)  // reconnect
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    public func publish(_ message: Message) async throws {
        let json = try JSONEncoder().encode(message)
        let sealed = try AES.GCM.seal(json, using: link.symmetricKey)
        guard let combined = sealed.combined else { return }
        var req = URLRequest(url: server.appendingPathComponent(link.topic))
        req.httpMethod = "POST"
        req.setValue("no", forHTTPHeaderField: "Firebase")
        req.httpBody = Data(combined.base64EncodedString().utf8)
        let (_, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 300 {
            throw URLError(.badServerResponse)
        }
    }

    private func listenOnce() async {
        // since=2m replays very recent messages, so a host that opens the room
        // a moment after a guest knocked still sees the knock.
        var comps = URLComponents(url: server.appendingPathComponent(link.topic).appendingPathComponent("json"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "since", value: "2m")]
        guard let url = comps.url, let (bytes, _) = try? await session.bytes(from: url) else { return }
        do {
            for try await line in bytes.lines {
                if Task.isCancelled { return }
                guard let data = line.data(using: .utf8),
                      let event = try? JSONDecoder().decode(Event.self, from: data),
                      event.event == "message", let body = event.message,
                      seen.insert(event.id).inserted,
                      let sealedData = Data(base64Encoded: body),
                      let box = try? AES.GCM.SealedBox(combined: sealedData),
                      let plain = try? AES.GCM.open(box, using: link.symmetricKey),
                      let msg = try? JSONDecoder().decode(Message.self, from: plain) else { continue }
                onMessage?(msg)
            }
        } catch {}
    }

    private struct Event: Decodable {
        var id: String
        var event: String
        var message: String?
    }
}
