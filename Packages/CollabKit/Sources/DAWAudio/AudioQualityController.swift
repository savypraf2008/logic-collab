import CollabProtocol
import Foundation

/// Automatic audio quality: steps down (24-bit -> 16-bit -> Opus) as soon as the
/// receiver reports dropouts, and back up after a long clean stretch.
public struct AudioQualityController: Sendable {
    public static let ladder: [AudioPacket.Format] = [.pcm24, .pcm16, .opus]

    public private(set) var current: AudioPacket.Format
    private var cleanSince: Double?
    private var lastChange: Double = -.infinity
    /// Percent of packets lost before stepping down.
    public var downThreshold = 1.5
    /// Clean seconds before trying the next step up.
    public var upAfter: Double = 45

    public init(start: AudioPacket.Format) {
        current = Self.ladder.contains(start) ? start : .pcm16
    }

    /// Initial pick from a measured upload speed (Mbit/s), for when nothing has been reported yet.
    public static func initial(forUploadMbps up: Double?) -> AudioPacket.Format {
        guard let up else { return .pcm16 }
        return up >= 12 ? .pcm24 : up >= 6 ? .pcm16 : .opus
    }

    /// Feed one receiver report. Returns the new format if it changed.
    public mutating func report(lossPercent: Double, now: Double) -> AudioPacket.Format? {
        guard let i = Self.ladder.firstIndex(of: current) else { return nil }
        if lossPercent > downThreshold {
            cleanSince = nil
            // Give a change ~3 s to take effect before stepping again.
            guard i + 1 < Self.ladder.count, now - lastChange > 3 else { return nil }
            current = Self.ladder[i + 1]
            lastChange = now
            return current
        }
        if lossPercent < 0.2 {
            if cleanSince == nil { cleanSince = now }
            if let since = cleanSince, now - since >= upAfter, i > 0 {
                current = Self.ladder[i - 1]
                lastChange = now
                cleanSince = now
                return current
            }
        } else {
            cleanSince = nil
        }
        return nil
    }
}
