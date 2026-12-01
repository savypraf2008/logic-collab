import Foundation

/// Decodes MIDI Time Code (quarter-frame + full-frame SysEx) that Logic Pro
/// transmits while playing, and maps host-clock times to Logic's SMPTE position.
///
/// Logic setup: File ▸ Project Settings ▸ Synchronization ▸ MIDI ▸ "Transmit MTC"
/// to the IAC Driver bus (enable IAC in Audio MIDI Setup ▸ MIDI Studio).
public struct MTCDecoder: Sendable {
    public struct Anchor: Sendable, Equatable {
        /// Host clock time, seconds.
        public var hostTime: Double
        /// SMPTE position (seconds since 00:00:00:00) at `hostTime`.
        public var smpteSeconds: Double
    }

    private var pieces = [UInt8](repeating: 0, count: 8)
    private var piecesSeen: UInt8 = 0
    private var firstPieceTime: Double?
    private var lastQuarterFrameTime: Double = 0
    /// Recent anchors while transport runs; used to interpolate.
    public private(set) var anchors: [Anchor] = []
    public var maxAnchorAge: Double = 30 * 60

    public init() {}

    static func fps(forRateCode code: UInt8) -> Double {
        switch code & 0x3 {
        case 0: 24
        case 1: 25
        case 2: 29.97
        default: 30
        }
    }

    static func seconds(hours: UInt8, minutes: UInt8, seconds: UInt8, frames: UInt8, rateCode: UInt8) -> Double {
        let fps = fps(forRateCode: rateCode)
        // Drop-frame nuance ignored: < 0.1% error is far below a quarter frame here.
        let nominal = fps == 29.97 ? 30.0 : fps
        return Double(hours) * 3600 + Double(minutes) * 60 + Double(seconds) + Double(frames) / nominal
    }

    /// Feed one MIDI message (status byte first) with its host-clock arrival time.
    public mutating func handle(_ bytes: [UInt8], at hostTime: Double) {
        guard let status = bytes.first else { return }

        if status == 0xF1, bytes.count >= 2 {
            let piece = Int((bytes[1] >> 4) & 0x7)
            pieces[piece] = bytes[1] & 0x0F
            if piece == 0 {
                firstPieceTime = hostTime
                piecesSeen = 1
            } else {
                piecesSeen |= 1 << piece
            }
            lastQuarterFrameTime = hostTime
            if piece == 7, piecesSeen == 0xFF, let t0 = firstPieceTime {
                let frames = pieces[0] | (pieces[1] << 4)
                let secs = pieces[2] | (pieces[3] << 4)
                let mins = pieces[4] | (pieces[5] << 4)
                let hrs = pieces[6] | ((pieces[7] & 0x1) << 4)
                let rate = (pieces[7] >> 1) & 0x3
                // The encoded time is the frame that was current when piece 0 arrived.
                let s = Self.seconds(hours: hrs, minutes: mins, seconds: secs, frames: frames, rateCode: rate)
                addAnchor(Anchor(hostTime: t0, smpteSeconds: s))
            }
        } else if status == 0xF0, bytes.count >= 10, bytes[1] == 0x7F, bytes[3] == 0x01, bytes[4] == 0x01 {
            // Full frame: F0 7F <dev> 01 01 hr mn sc fr F7 (sent on locate)
            let hr = bytes[5]
            let s = Self.seconds(hours: hr & 0x1F, minutes: bytes[6], seconds: bytes[7], frames: bytes[8], rateCode: hr >> 5)
            addAnchor(Anchor(hostTime: hostTime, smpteSeconds: s))
        }
    }

    private mutating func addAnchor(_ a: Anchor) {
        // A jump (locate/stop/start) breaks continuity; keep anchors so old takes still resolve.
        anchors.append(a)
        let cutoff = a.hostTime - maxAnchorAge
        if let first = anchors.firstIndex(where: { $0.hostTime >= cutoff }), first > 0 {
            anchors.removeFirst(first)
        }
    }

    /// Logic's SMPTE position at host time `t`, treating the transport as if it
    /// had been rolling at 1:1 speed through `t`:
    ///  - `t` inside a run of continuous anchors  -> interpolate
    ///  - `t` before a run started (guest hit record, then host pressed play)
    ///                                             -> extrapolate back from that run
    ///  - `t` after the last anchor                -> extrapolate forward up to 0.5 s
    public func smpteSeconds(atHostTime t: Double) -> Double? {
        guard let last = anchors.last else { return nil }
        guard let j = anchors.firstIndex(where: { $0.hostTime >= t }) else {
            return t - last.hostTime <= 0.5 ? last.smpteSeconds + (t - last.hostTime) : nil
        }
        if j > 0, !Self.isDiscontinuity(anchors[j - 1], anchors[j]) {
            let a = anchors[j - 1]
            return a.smpteSeconds + (t - a.hostTime)
        }
        let b = anchors[j]
        return b.smpteSeconds - (b.hostTime - t)
    }

    static func isDiscontinuity(_ a: Anchor, _ b: Anchor) -> Bool {
        abs((b.smpteSeconds - a.smpteSeconds) - (b.hostTime - a.hostTime)) > 0.1
    }

    public var isRunning: Bool { !anchors.isEmpty }
}
