import CollabProtocol
import DAWAudio
import Foundation
import SwiftUI

/// User preferences (persisted in UserDefaults).
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @AppStorage("displayName") var displayName: String = Host.current().localizedName ?? "Me"

    // Optional TURN relay for strict networks (campus/corporate Wi-Fi, some mobile carriers).
    @AppStorage("turnURL") var turnURL: String = ""
    @AppStorage("turnUsername") var turnUsername: String = ""
    @AppStorage("turnCredential") var turnCredential: String = ""

    /// DAW stream format: PCM24 (≈2.3 Mbit/s) or PCM16 (≈1.5 Mbit/s).
    /// 0 = Automatic (default): picks and adapts 24-bit / 16-bit / Opus to the connection.
    @AppStorage("dawFormatV2") var dawFormatRaw: Int = 0
    /// Last measured upload (Network Check), used to pick a starting quality.
    @AppStorage("lastUploadMbps") var lastUploadMbps: Double = 0
    /// Max screen-share bitrate in Mbit/s. Lower it for slow intercontinental links.
    @AppStorage("videoMbps") var videoMbps: Double = 4

    /// Revoke guest control when the host physically touches the mouse/keyboard.
    /// Turn OFF when testing two instances on one Mac (it's the same mouse).
    @AppStorage("hostOverride") var hostOverride: Bool = true

    /// Logic's Output Device is set to BlackHole 2ch and the app plays it to the
    /// host's headphones (makes studio sync a one-click switch).
    @AppStorage("routeLogicThroughApp") var routeLogicThroughApp: Bool = false
    /// Where to play Logic while routed (empty = the Mac's sound output).
    @AppStorage("logicOutputName") var logicOutputName: String = ""

    /// The webcam to use (AVCaptureDevice.uniqueID); empty = system default.
    @AppStorage("cameraID") var cameraID: String = ""

    /// Look for new versions on launch and every 6 hours.
    @AppStorage("autoUpdateCheck") var autoUpdateCheck: Bool = true

    /// Guest takes as 32-bit float WAV (default 24-bit).
    @AppStorage("takeFloat32") var takeFloat32: Bool = false

    /// Rooms I host: name -> secret key (so the link stays the same forever).
    @AppStorage("roomKeys") var roomKeysJSON: String = "{}"
    @AppStorage("lastRoomName") var lastRoomName: String = ""

    func roomLink(named name: String) -> RoomLink {
        var keys = (try? JSONDecoder().decode([String: String].self, from: Data(roomKeysJSON.utf8))) ?? [:]
        let clean = RoomLink.sanitize(name)
        if keys[clean] == nil {
            keys[clean] = RoomLink.newKey()
            roomKeysJSON = String(data: (try? JSONEncoder().encode(keys)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
        }
        lastRoomName = clean
        return RoomLink(name: clean, key: keys[clean]!)
    }

    /// Public page that turns a room link into "open the app" (GitHub Pages).
    static let roomWebBase = "https://savypraf2008.github.io/logic-collab/room.html"

    /// Fine-tunes where takes land in Logic (ms, + moves later).
    @AppStorage("syncOffsetMs") var syncOffsetMs: Double = 0

    var isAutoQuality: Bool { dawFormatRaw == 0 }
    /// Fixed format, or the automatic starting point.
    var dawFormat: AudioPacket.Format {
        if isAutoQuality { return AudioQualityController.initial(forUploadMbps: lastUploadMbps > 0 ? lastUploadMbps : nil) }
        return AudioPacket.Format(rawValue: UInt8(dawFormatRaw)) ?? .pcm24
    }
    /// Starting screen bitrate (bps): the setting, capped to ~40% of a slow upload.
    var startVideoBps: Int {
        let set = videoMbps * 1_000_000
        guard lastUploadMbps > 0 else { return Int(set) }
        return Int(max(600_000, min(set, lastUploadMbps * 0.4 * 1_000_000)))
    }

    var iceServers: [IceServerConfig] {
        var servers = [IceServerConfig.publicStun]
        let urls = turnURL.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !urls.isEmpty {
            servers.append(IceServerConfig(urls: urls, username: turnUsername.nilIfEmpty, credential: turnCredential.nilIfEmpty))
        }
        return servers
    }

    /// Self-test points this at a temp folder so it never touches ~/Music.
    static var takesFolderOverride: URL?

    static var takesFolder: URL {
        let base = takesFolderOverride ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Logic Collab", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
