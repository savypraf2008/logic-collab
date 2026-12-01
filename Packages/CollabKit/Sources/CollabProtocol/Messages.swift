import Foundation

/// Which side of the session this app instance is.
public enum PeerRole: String, Codable, Sendable {
    case host   // runs the DAW, shares screen + DAW audio, receives input
    case guest  // views, listens, talks, optionally controls
}

// MARK: - Signaling (WebSocket, JSON)

/// Messages exchanged with the signaling server. The server only relays these
/// between the two peers in a room; media never touches it.
public enum SignalMessage: Codable, Sendable, Equatable {
    case join(room: String, role: PeerRole)
    case peerJoined(role: PeerRole)
    case peerLeft
    case offer(sdp: String, channel: MediaChannel)
    case answer(sdp: String, channel: MediaChannel)
    case candidate(sdp: String, sdpMLineIndex: Int32, sdpMid: String?, channel: MediaChannel)
    case iceServers([IceServerConfig])
    case error(String)
}

/// We run two independent peer connections so the DAW stream and the talkback
/// stream can use different audio processing (see docs/ARCHITECTURE.md).
public enum MediaChannel: String, Codable, Sendable {
    case daw       // host screen video + raw stereo DAW audio + control data channel
    case talkback  // mic (AEC/NS/AGC on) + optional webcam, both directions
}

public struct IceServerConfig: Codable, Sendable, Equatable {
    public var urls: [String]
    public var username: String?
    public var credential: String?

    public init(urls: [String], username: String? = nil, credential: String? = nil) {
        self.urls = urls
        self.username = username
        self.credential = credential
    }

    public static let publicStun = IceServerConfig(urls: [
        "stun:stun.l.google.com:19302",
        "stun:stun.cloudflare.com:3478",
    ])
}

// MARK: - Control data channel (WebRTC, binary-safe JSON)

/// Sent over the ordered, reliable "control" data channel on the DAW connection.
public enum ControlMessage: Codable, Sendable, Equatable {
    case requestControl
    case grantControl
    case releaseControl
    case revokeControl(reason: RevokeReason)
    case input(InputEvent)
    case ping(id: UInt32, sentAt: Double)
    case pong(id: UInt32, sentAt: Double)
    case streamInfo(width: Int, height: Int, fps: Int)
}

public enum RevokeReason: String, Codable, Sendable {
    case hostMovedMouse
    case hostDisabledControl
    case permissionMissing
}

/// Input from the Guest. Coordinates are normalized 0...1 relative to the
/// shared content rect, so they're independent of the Guest's window size.
public enum InputEvent: Codable, Sendable, Equatable {
    case mouseMove(x: Double, y: Double)
    case mouseDown(x: Double, y: Double, button: MouseButton, clickCount: Int, modifiers: KeyModifiers)
    case mouseUp(x: Double, y: Double, button: MouseButton, clickCount: Int, modifiers: KeyModifiers)
    case mouseDrag(x: Double, y: Double, button: MouseButton, modifiers: KeyModifiers)
    case scroll(deltaX: Double, deltaY: Double, isContinuous: Bool)
    /// `keyCode` is the macOS virtual key code (kVK_*), which is layout-independent.
    case key(keyCode: UInt16, isDown: Bool, modifiers: KeyModifiers)
    case flagsChanged(modifiers: KeyModifiers)
}

public enum MouseButton: Int, Codable, Sendable {
    case left = 0, right = 1, other = 2
}

public struct KeyModifiers: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let shift    = KeyModifiers(rawValue: 1 << 0)
    public static let control  = KeyModifiers(rawValue: 1 << 1)
    public static let option   = KeyModifiers(rawValue: 1 << 2)
    public static let command  = KeyModifiers(rawValue: 1 << 3)
    public static let capsLock = KeyModifiers(rawValue: 1 << 4)
    public static let function = KeyModifiers(rawValue: 1 << 5)
}

// MARK: - Coding helpers

public enum WireCoder {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try JSONEncoder().encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}
