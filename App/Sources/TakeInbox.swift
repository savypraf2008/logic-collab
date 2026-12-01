import CollabProtocol
import DAWAudio
import Foundation

/// One remote take, as shown in the Takes list on either side.
struct TakeItem: Identifiable, Equatable {
    enum Status: Equatable {
        case recording
        case transferring(Double)
        case saved(placed: Bool)
        case failed(String)
    }

    let id: String
    var status: Status
    var url: URL?
    var detail: String = ""
    var startedAt = Date()
}

/// Host: receives a take's bytes over the `files` channel, writes them to
/// ~/Music/Logic Collab/Takes, then stamps the BWF TimeReference from Logic's MTC.
final class TakeInbox {
    private var meta: TakeMetadata?
    private var handle: FileHandle?
    private var received = 0
    private(set) var url: URL?

    var isBusy: Bool { meta != nil }

    func begin(_ m: TakeMetadata) throws -> URL {
        let folder = AppSettings.takesFolder.appendingPathComponent("Takes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let safeName = m.guestName.replacingOccurrences(of: "/", with: "-")
        let url = folder.appendingPathComponent("\(safeName) take \(df.string(from: Date())).wav")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        meta = m
        received = 0
        self.url = url
        return url
    }

    /// Returns progress 0...1, or nil if no transfer is active.
    func append(_ data: Data) -> Double? {
        guard let meta, let handle else { return nil }
        try? handle.write(contentsOf: data)
        received += data.count
        return min(1, Double(received) / Double(max(meta.byteCount, 1)))
    }

    var isComplete: Bool { meta.map { received >= $0.byteCount } ?? false }

    /// Closes the file and places it on Logic's timeline if MTC was available.
    /// Returns (url, placed, human-readable detail).
    func finish(mtc: MTCListener, syncOffsetMs: Double) -> (URL, Bool, String)? {
        guard let meta, let url else { return nil }
        try? handle?.close()
        handle = nil
        self.meta = nil

        guard let heard = meta.hostTimeAtFirstSample else {
            return (url, false, "Guest wasn't receiving DAW audio when recording started — place it by ear.")
        }
        guard let smpte = mtc.smpteSeconds(atHostTime: heard + syncOffsetMs / 1000) else {
            return (url, false, "No MTC from Logic during this take. Enable Transmit MTC (see Help) to auto-place takes.")
        }
        let tr = UInt64(max(0, smpte) * meta.sampleRate)
        try? WAVWriter.setTimeReference(tr, in: url)
        return (url, true, "Starts at \(Self.smpteString(smpte)). In Logic: drag in, then Edit ▸ Move ▸ To Recorded Position.")
    }

    static func smpteString(_ s: Double) -> String {
        let total = max(0, s)
        let h = Int(total / 3600), m = Int(total / 60) % 60, sec = Int(total) % 60
        let ms = Int((total - floor(total)) * 1000)
        return String(format: "%02d:%02d:%02d.%03d", h, m, sec, ms)
    }
}
