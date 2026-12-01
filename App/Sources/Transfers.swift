import CollabProtocol
import DAWAudio
import Foundation

/// A take or file moving between Macs, as shown in the lists.
struct TransferItem: Identifiable, Equatable {
    enum Kind: Equatable { case take, file }
    enum Status: Equatable {
        case recording
        case transferring(Double)
        case done(placed: Bool)
        case failed(String)
    }

    let id: String
    var kind: Kind
    var name: String
    var incoming: Bool
    var peerName: String
    var status: Status
    var url: URL?
    var detail = ""
}

/// One outgoing item in a peer's send queue (files go one at a time per peer).
enum Outgoing {
    case take(TakeMetadata, URL)
    case file(FileOffer, URL)
}

/// Receives the bytes of one take or file at a time from one peer.
final class IncomingTransfer {
    enum Meta { case take(TakeMetadata), file(FileOffer) }

    private(set) var meta: Meta?
    private var handle: FileHandle?
    private var received = 0
    private(set) var url: URL?

    var id: String? {
        switch meta { case .take(let m): m.id; case .file(let f): f.id; case nil: nil }
    }
    private var expected: Int {
        switch meta { case .take(let m): m.byteCount; case .file(let f): f.byteCount; case nil: 0 }
    }

    static var takesFolder: URL { folder("Takes") }
    static var receivedFolder: URL { folder("Received") }

    static func folder(_ name: String) -> URL {
        let url = AppSettings.takesFolder.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func begin(_ m: Meta) throws -> URL {
        let url: URL
        switch m {
        case .take(let t):
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH.mm.ss"
            url = Self.takesFolder.appendingPathComponent("\(Self.safe(t.guestName)) take \(df.string(from: Date())).wav")
        case .file(let f):
            url = Self.unique(Self.receivedFolder.appendingPathComponent(Self.safe(f.name) + (f.isZippedFolder ? ".zip" : "")))
        }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        meta = m
        received = 0
        self.url = url
        return url
    }

    /// Returns progress 0...1, or nil if nothing is incoming.
    func append(_ data: Data) -> Double? {
        guard meta != nil, let handle else { return nil }
        try? handle.write(contentsOf: data)
        received += data.count
        return min(1, Double(received) / Double(max(expected, 1)))
    }

    var isComplete: Bool { meta != nil && received >= expected }

    struct Finished {
        var id: String
        var kind: TransferItem.Kind
        var url: URL
        var placed: Bool
        var detail: String
    }

    /// Closes the file. Takes get their Logic timeline stamp from MTC; zipped
    /// folders are unpacked.
    func finish(mtc: MTCListener?, syncOffsetMs: Double) -> Finished? {
        guard let meta, let url else { return nil }
        try? handle?.close()
        handle = nil
        self.meta = nil
        switch meta {
        case .file(let f):
            guard f.isZippedFolder else {
                return Finished(id: f.id, kind: .file, url: url, placed: true, detail: "Saved to Music ▸ Logic Collab ▸ Received")
            }
            // Unpack into a fresh folder first, so a second copy of the same project
            // never merges into the first; then move it to a unique name.
            let fm = FileManager.default
            let staging = Self.receivedFolder.appendingPathComponent(".unpacking-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", url.path, staging.path]
            try? p.run(); p.waitUntilExit()
            let items = ((try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent != "__MACOSX" && !$0.lastPathComponent.hasPrefix(".") }
            guard p.terminationStatus == 0, let top = items.first else {
                return Finished(id: f.id, kind: .file, url: url, placed: false, detail: "Couldn't unpack. The .zip is in Music ▸ Logic Collab ▸ Received")
            }
            let source = items.count == 1 ? top : staging
            let dest = Self.unique(Self.receivedFolder.appendingPathComponent(Self.safe(f.name)))
            do {
                try fm.moveItem(at: source, to: dest)
                try? fm.removeItem(at: url)
            } catch {
                return Finished(id: f.id, kind: .file, url: url, placed: false, detail: "Couldn't unpack: \(error.localizedDescription)")
            }
            return Finished(id: f.id, kind: .file, url: dest, placed: true, detail: "Unpacked to Music ▸ Logic Collab ▸ Received")
        case .take(let t):
            guard let heard = t.hostTimeAtFirstSample else {
                return Finished(id: t.id, kind: .take, url: url, placed: false,
                                detail: "They weren't hearing your DAW yet when recording started, so place it by ear.")
            }
            guard let smpte = mtc?.smpteSeconds(atHostTime: heard + syncOffsetMs / 1000) else {
                return Finished(id: t.id, kind: .take, url: url, placed: false,
                                detail: "No MTC from Logic during this take. Turn on Transmit MTC to auto-place takes (Help ▸ Placing takes).")
            }
            try? WAVWriter.setTimeReference(UInt64(max(0, smpte) * t.sampleRate), in: url)
            return Finished(id: t.id, kind: .take, url: url, placed: true,
                            detail: "Starts at \(Self.smpteString(smpte)). In Logic: drag in, then Edit ▸ Move ▸ To Recorded Position.")
        }
    }

    static func safe(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    static func unique(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let base = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            candidate = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    static func smpteString(_ s: Double) -> String {
        let total = max(0, s)
        let h = Int(total / 3600), m = Int(total / 60) % 60, sec = Int(total) % 60
        let ms = Int((total - floor(total)) * 1000)
        return String(format: "%02d:%02d:%02d.%03d", h, m, sec, ms)
    }
}

/// Zips a folder (e.g. a Logic .logicx project) for sending. Returns a temp URL.
func zipFolderForSending(_ folder: URL) throws -> URL {
    var result: Result<URL, Error> = .failure(CocoaError(.fileReadUnknown))
    var coordError: NSError?
    NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading], error: &coordError) { zipURL in
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(folder.lastPathComponent).zip")
        do {
            try FileManager.default.copyItem(at: zipURL, to: dest)
            result = .success(dest)
        } catch { result = .failure(error) }
    }
    if let coordError { throw coordError }
    return try result.get()
}
