import Foundation

/// Which side of the session this app instance is.
public enum PeerRole: String, Codable, Sendable {
    case host   // runs the DAW, shares screen + DAW audio, receives input, collects takes
    case guest  // views, listens, talks, optionally controls, records takes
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

// MARK: - Data channels

/// Labels of the data channels on the single peer connection.
public enum DataChannelLabel: String, Sendable {
    /// Reliable + ordered: control handoff, input events, take commands.
    case control
    /// Unreliable + unordered: DAW audio packets (`AudioPacket`). Late audio is useless audio.
    case dawAudio = "daw-audio"
    /// Reliable + ordered: take file transfer.
    case files
    /// Unreliable: talkback voices relayed between guests (host forwards them,
    /// first byte = source participant slot).
    case voice
    /// Unreliable + unordered: the guest's live instrument/mic (`AudioPacket`),
    /// stamped with the HOST time of the DAW audio the guest was hearing.
    case guestAudio = "guest-audio"
}

/// Sent over the `control` data channel.
public enum ControlMessage: Codable, Sendable, Equatable {
    case hello(role: PeerRole, appVersion: String)

    // Remote control handoff
    case requestControl
    case grantControl
    case releaseControl
    case revokeControl(reason: RevokeReason)
    case input(InputEvent)

    // Stream info (host -> guest)
    case streamInfo(width: Int, height: Int)

    // Remote takes. Either side may start/stop; the guest records.
    case takeStart(id: String)
    case takeStop(id: String)
    /// Guest -> host, before the file bytes go over the `files` channel.
    case takeOffer(TakeMetadata)
    case takeReceived(id: String, savedAs: String)
    case takeFailed(id: String, reason: String)

    /// Guest -> host: live input streaming on/off.
    case liveInput(enabled: Bool, channels: Int)
    /// Host -> guest: where their live input lands in the host's DAW.
    case liveRouting(device: String, firstInput: Int, channels: Int, delayMs: Int?)

    /// Guest -> host: MIDI from the guest's controller. `hostTime` = the host-clock
    /// time of the DAW audio the guest heard when they played it.
    case midi(bytes: [UInt8], hostTime: Double?)

    /// Drag-and-drop stems / project files (either direction).
    case fileOffer(FileOffer)
    case fileReceived(id: String)

    /// Host -> guests: who's in the session (slot 0 = host).
    case roster([RosterEntry])
    /// Receiver -> sender every ~2 s: % of that audio stream lost or too late.
    /// stream "daw" = host's music to a guest, "live" = a guest's live input to the host.
    case audioHealth(stream: String, lossPercent: Double)

    /// Webcam on/off (so the other side can show a placeholder).
    case camera(on: Bool)
    /// Host -> guests: the host's "studio sync" monitor delay, so a guest's
    /// display can explain what the host hears.
    case syncMonitor(enabled: Bool, delayMs: Int?)

    /// Host -> guest: start/stop sending your voice for relay to other guests.
    case voiceRelay(enabled: Bool)

    case ping(id: UInt32, sentAt: Double)
    case pong(id: UInt32, sentAt: Double)
}

/// Everything the host needs to place a guest take on the Logic timeline.
public struct TakeMetadata: Codable, Sendable, Equatable {
    public var id: String
    public var byteCount: Int
    public var sampleRate: Double
    public var channels: Int
    public var frameCount: Int64
    /// The moment the guest's first recorded sample was played, expressed in the
    /// HOST's clock (seconds of host uptime) via the DAW audio stream timestamps.
    /// In other words: "what part of the host's DAW output the guest was hearing".
    /// Nil if the guest wasn't receiving DAW audio when recording started.
    public var hostTimeAtFirstSample: Double?
    public var guestName: String

    public init(id: String, byteCount: Int, sampleRate: Double, channels: Int, frameCount: Int64,
                hostTimeAtFirstSample: Double?, guestName: String) {
        self.id = id
        self.byteCount = byteCount
        self.sampleRate = sampleRate
        self.channels = channels
        self.frameCount = frameCount
        self.hostTimeAtFirstSample = hostTimeAtFirstSample
        self.guestName = guestName
    }
}

public struct FileOffer: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var byteCount: Int
    /// Folders (e.g. a .logicx project) travel as zip and are unpacked on arrival.
    public var isZippedFolder: Bool
    public var from: String

    public init(id: String, name: String, byteCount: Int, isZippedFolder: Bool, from: String) {
        self.id = id; self.name = name; self.byteCount = byteCount
        self.isZippedFolder = isZippedFolder; self.from = from
    }
}

public struct RosterEntry: Codable, Sendable, Equatable {
    public var slot: Int
    public var name: String
    public init(slot: Int, name: String) { self.slot = slot; self.name = name }
}

public enum RevokeReason: String, Codable, Sendable {
    case hostMovedMouse
    case hostDisabledControl
    case permissionMissing
}

/// Input from the Guest. Coordinates are normalized 0...1 relative to the
/// shared display, so they're independent of the Guest's window size.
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
