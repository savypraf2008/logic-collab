import CollabProtocol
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
    @AppStorage("dawFormat") var dawFormatRaw: Int = Int(AudioPacket.Format.pcm24.rawValue)
    /// Max screen-share bitrate in Mbit/s. Lower it for slow intercontinental links.
    @AppStorage("videoMbps") var videoMbps: Double = 4

    /// Revoke guest control when the host physically touches the mouse/keyboard.
    /// Turn OFF when testing two instances on one Mac (it's the same mouse).
    @AppStorage("hostOverride") var hostOverride: Bool = true

    /// Fine-tunes where takes land in Logic (ms, + moves later).
    @AppStorage("syncOffsetMs") var syncOffsetMs: Double = 0

    var dawFormat: AudioPacket.Format { AudioPacket.Format(rawValue: UInt8(dawFormatRaw)) ?? .pcm24 }

    var iceServers: [IceServerConfig] {
        var servers = [IceServerConfig.publicStun]
        let urls = turnURL.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !urls.isEmpty {
            servers.append(IceServerConfig(urls: urls, username: turnUsername.nilIfEmpty, credential: turnCredential.nilIfEmpty))
        }
        return servers
    }

    static var takesFolder: URL {
        let base = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Logic Collab", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
