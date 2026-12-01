import Foundation

/// SDP rewrites for the DAW stream. libwebrtc negotiates Opus as mono ~32 kbps
/// with DTX by default — fine for voice, destructive for a mix. We force:
///   stereo=1; sprop-stereo=1     -> true stereo (no downmix)
///   maxaveragebitrate=510000     -> Opus max, transparent for music
///   maxplaybackrate=48000        -> fullband
///   useinbandfec=1               -> loss concealment without retransmit latency
///   usedtx=0                     -> never gate quiet passages / reverb tails
///   cbr=1                        -> stable bitrate, predictable jitter buffer
///   ptime / minptime 10          -> 10 ms frames: lower latency than the 20 ms default
public enum SDPMunger {
    public static let musicOpusParams: [String: String] = [
        "stereo": "1",
        "sprop-stereo": "1",
        "maxaveragebitrate": "510000",
        "maxplaybackrate": "48000",
        "useinbandfec": "1",
        "usedtx": "0",
        "cbr": "1",
        "minptime": "10",
        "ptime": "10",
    ]

    public static func enableHighQualityStereoOpus(_ sdp: String, params: [String: String] = musicOpusParams) -> String {
        let eol = sdp.contains("\r\n") ? "\r\n" : "\n"
        var lines = sdp.components(separatedBy: eol)

        // Find Opus payload types: a=rtpmap:111 opus/48000/2
        let opusPTs: [String] = lines.compactMap { line in
            guard line.hasPrefix("a=rtpmap:"), line.lowercased().contains("opus/48000") else { return nil }
            return line.dropFirst("a=rtpmap:".count).split(separator: " ").first.map(String.init)
        }

        for pt in opusPTs {
            let prefix = "a=fmtp:\(pt) "
            if let idx = lines.firstIndex(where: { $0.hasPrefix(prefix) }) {
                var existing = parseFmtp(String(lines[idx].dropFirst(prefix.count)))
                for (k, v) in params { existing[k] = v }
                lines[idx] = prefix + serializeFmtp(existing)
            } else if let rtpmapIdx = lines.firstIndex(where: { $0.hasPrefix("a=rtpmap:\(pt) ") }) {
                lines.insert(prefix + serializeFmtp(params), at: rtpmapIdx + 1)
            }
        }
        return lines.joined(separator: eol)
    }

    static func parseFmtp(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in s.split(separator: ";") {
            let kv = pair.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            out[String(kv[0])] = String(kv[1])
        }
        return out
    }

    static func serializeFmtp(_ d: [String: String]) -> String {
        d.keys.sorted().map { "\($0)=\(d[$0]!)" }.joined(separator: ";")
    }
}
