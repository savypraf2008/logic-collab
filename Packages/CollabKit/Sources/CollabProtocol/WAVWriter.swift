import Foundation

/// Streams 24-bit PCM or 32-bit float to a Broadcast WAV (BWF) file.
///
/// The `bext` chunk's TimeReference tells Logic where the file belongs on the
/// timeline: select the region, then Edit ▸ Move ▸ To Recorded Position.
/// TimeReference = samples since SMPTE midnight (Logic projects start at
/// 01:00:00:00 by default, so bar 1 = 3600 s * sampleRate).
public final class WAVWriter {
    public let url: URL
    public let sampleRate: Double
    public let channels: Int
    public let isFloat: Bool
    public private(set) var framesWritten: Int64 = 0

    private let handle: FileHandle
    private var dataChunkSizeOffset: UInt64 = 0
    private var riffSizeOffset: UInt64 = 4
    private var timeReferenceOffset: UInt64 = 0

    public init(url: URL, sampleRate: Double, channels: Int, float32: Bool = false,
                timeReference: UInt64 = 0, description: String = "") throws {
        self.url = url
        self.sampleRate = sampleRate
        self.channels = channels
        self.isFloat = float32
        let bytes = float32 ? 4 : 3
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)

        var h = Data()
        h.append(contentsOf: Array("RIFF".utf8)); h.appendLE(UInt32(0))
        h.append(contentsOf: Array("WAVE".utf8))

        // bext chunk (EBU Tech 3285 v1): 602 bytes + coding history (none)
        h.append(contentsOf: Array("bext".utf8)); h.appendLE(UInt32(602))
        h.append(Self.fixed(description, 256))
        h.append(Self.fixed("Logic Collab", 32))           // Originator
        h.append(Self.fixed("", 32))                       // OriginatorReference
        let now = Date()
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"; h.append(Self.fixed(df.string(from: now), 10))
        df.dateFormat = "HH:mm:ss"; h.append(Self.fixed(df.string(from: now), 8))
        timeReferenceOffset = UInt64(h.count)
        h.appendLE(UInt32(truncatingIfNeeded: timeReference))       // TimeReferenceLow
        h.appendLE(UInt32(truncatingIfNeeded: timeReference >> 32)) // TimeReferenceHigh
        h.appendLE(UInt16(1))                                       // Version
        h.append(Data(count: 64 + 190))                             // UMID + loudness/reserved

        // fmt chunk: PCM 24-bit (tag 1) or IEEE float 32-bit (tag 3)
        h.append(contentsOf: Array("fmt ".utf8)); h.appendLE(UInt32(16))
        h.appendLE(UInt16(float32 ? 3 : 1)); h.appendLE(UInt16(channels))
        h.appendLE(UInt32(sampleRate)); h.appendLE(UInt32(Int(sampleRate) * channels * bytes))
        h.appendLE(UInt16(channels * bytes)); h.appendLE(UInt16(bytes * 8))

        h.append(contentsOf: Array("data".utf8))
        dataChunkSizeOffset = UInt64(h.count)
        h.appendLE(UInt32(0))
        try handle.write(contentsOf: h)
    }

    /// `samples` are interleaved floats, `channels` per frame.
    public func write(interleaved samples: UnsafeBufferPointer<Float>) throws {
        if isFloat {
            var out = Data(capacity: samples.count * 4)
            for s in samples { out.appendLE(s.bitPattern) }
            try handle.write(contentsOf: out)
            framesWritten += Int64(samples.count / channels)
            return
        }
        var out = Data(capacity: samples.count * 3)
        for s in samples {
            let v = Int32(min(max(s, -1), 1) * 8_388_607)
            out.append(UInt8(truncatingIfNeeded: v))
            out.append(UInt8(truncatingIfNeeded: v >> 8))
            out.append(UInt8(truncatingIfNeeded: v >> 16))
        }
        try handle.write(contentsOf: out)
        framesWritten += Int64(samples.count / channels)
    }

    public func write(interleaved samples: [Float]) throws {
        try samples.withUnsafeBufferPointer { try write(interleaved: $0) }
    }

    /// Rewrites the bext TimeReference after the fact (used once the host knows
    /// where the take belongs).
    public static func setTimeReference(_ timeReference: UInt64, in url: URL) throws {
        let h = try FileHandle(forUpdating: url)
        defer { try? h.close() }
        // RIFF(12) + "bext"+size(8) + desc 256 + orig 32 + ref 32 + date 10 + time 8
        try h.seek(toOffset: 12 + 8 + 256 + 32 + 32 + 10 + 8)
        var d = Data()
        d.appendLE(UInt32(truncatingIfNeeded: timeReference))
        d.appendLE(UInt32(truncatingIfNeeded: timeReference >> 32))
        try h.write(contentsOf: d)
    }

    public func finish() throws {
        let dataBytes = UInt32(clamping: framesWritten * Int64(channels) * (isFloat ? 4 : 3))
        try handle.seek(toOffset: dataChunkSizeOffset)
        var d = Data(); d.appendLE(dataBytes)
        try handle.write(contentsOf: d)
        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: riffSizeOffset)
        var r = Data(); r.appendLE(UInt32(clamping: fileSize - 8))
        try handle.write(contentsOf: r)
        try handle.close()
    }

    static func fixed(_ s: String, _ n: Int) -> Data {
        var d = Data(s.utf8.prefix(n))
        d.append(Data(count: n - d.count))
        return d
    }
}
