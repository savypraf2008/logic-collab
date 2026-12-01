import Foundation

/// Serverless connection setup. Instead of a signaling server, the two people
/// swap two text codes over any chat app (iMessage, WhatsApp, Discord):
///
///   Host  -> "invite code"   (contains the host's SDP offer + ICE candidates)
///   Guest -> "response code" (contains the guest's SDP answer + ICE candidates)
///
/// Codes are zlib-compressed JSON, base64url encoded, with a short prefix so a
/// pasted code can be recognized and validated.
public struct InviteCode: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case invite, response }

    public var kind: Kind
    public var sdp: String
    public var name: String
    public var version: Int = 1
    /// Which media section carries webcam video (vs. the screen share).
    public var cameraMid: String?

    public init(kind: Kind, sdp: String, name: String, cameraMid: String? = nil) {
        self.kind = kind
        self.sdp = sdp
        self.name = name
        self.cameraMid = cameraMid
    }

    static let invitePrefix = "LCI1-"
    static let responsePrefix = "LCR1-"

    public func encoded() throws -> String {
        let json = try JSONEncoder().encode(self)
        let compressed = try (json as NSData).compressed(using: .zlib) as Data
        let b64 = compressed.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return (kind == .invite ? Self.invitePrefix : Self.responsePrefix) + b64
    }

    public static func decode(_ text: String) throws -> InviteCode {
        // Chat apps love to add whitespace, line breaks and smart punctuation.
        let cleaned = text.components(separatedBy: .whitespacesAndNewlines).joined()
        let body: String
        if cleaned.hasPrefix(invitePrefix) {
            body = String(cleaned.dropFirst(invitePrefix.count))
        } else if cleaned.hasPrefix(responsePrefix) {
            body = String(cleaned.dropFirst(responsePrefix.count))
        } else {
            throw InviteError.notACode
        }
        var b64 = body.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let compressed = Data(base64Encoded: b64),
              let json = try? (compressed as NSData).decompressed(using: .zlib) as Data else {
            throw InviteError.corrupted
        }
        return try JSONDecoder().decode(InviteCode.self, from: json)
    }

    public enum InviteError: LocalizedError {
        case notACode, corrupted, wrongKind

        public var errorDescription: String? {
            switch self {
            case .notACode: "That doesn't look like a Logic Collab code."
            case .corrupted: "The code is incomplete or got mangled. Copy it again in full."
            case .wrongKind: "That's the wrong kind of code for this step."
            }
        }
    }
}
