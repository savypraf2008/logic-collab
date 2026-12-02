import Foundation

/// Binary DAW-audio packet sent on the unreliable `daw-audio` data channel.
///
/// Layout (little endian):
///   0  u32  magic 'LCAP'
///   4  u32  sequence
///   8  i64  hostSampleTime  — host clock time of the first frame, in samples at
///                             `sampleRate` (i.e. hostSeconds * sampleRate, rounded)
///  16  u32  sampleRate
///  20  u16  frameCount
///  22  u8   channels
///  23  u8   format (1 = PCM16, 2 = PCM24, 3 = Float32, 4 = Opus)
///  24  ...  interleaved PCM payload, or one Opus packet (frameCount = decoded frames)
///
/// PCM is lossless relative to the 24-bit audio Logic outputs. 48 kHz stereo:
/// PCM24 ≈ 2.3 Mbit/s, PCM16 ≈ 1.5 Mbit/s.
public struct AudioPacket: Equatable, Sendable {
    public enum Format: UInt8, Sendable, Codable, CaseIterable {
        case pcm16 = 1
        case pcm24 = 2
        /// 32-bit float: bit-exact copy of what Logic's mixer outputs (incl. > 0 dBFS).
        case float32 = 3
        /// Opus, ~256 kbit/s stereo: ~10x smaller than PCM24, near-transparent,
        /// for slow uploads. 20 ms (960-frame) packets.
        case opus = 4

        public var bytesPerSample: Int {
            switch self { case .pcm16: 2; case .pcm24: 3; case .float32: 4; case .opus: 0 }
        }

        public var label: String {
            switch self { case .pcm16: "16-bit"; case .pcm24: "24-bit"; case .float32: "32-bit float"; case .opus: "Opus 256k" }
        }
    }

    public static let magic: UInt32 = 0x5041_434C  // "LCAP" little-endian
    public static let headerSize = 24

    public var sequence: UInt32
    public var hostSampleTime: Int64
    public var sampleRate: UInt32
    public var channels: Int
    public var format: Format
    /// Interleaved float samples, `frameCount * channels` long (PCM formats).
    public var samples: [Float]
    /// Compressed bytes (Opus).
    public var payload = Data()
    private var codedFrames = 0

    public var frameCount: Int { format == .opus ? codedFrames : samples.count / max(channels, 1) }

    /// An Opus packet that decodes to `frames` frames.
    public init(sequence: UInt32, hostSampleTime: Int64, sampleRate: UInt32, channels: Int, opusFrames frames: Int, payload: Data) {
        self.init(sequence: sequence, hostSampleTime: hostSampleTime, sampleRate: sampleRate, channels: channels,
                  format: .opus, samples: [])
        self.payload = payload
        self.codedFrames = frames
    }

    public init(sequence: UInt32, hostSampleTime: Int64, sampleRate: UInt32, channels: Int, format: Format, samples: [Float]) {
        self.sequence = sequence
        self.hostSampleTime = hostSampleTime
        self.sampleRate = sampleRate
        self.channels = channels
        self.format = format
        self.samples = samples
    }

    public func encoded() -> Data {
        var data = Data(capacity: Self.headerSize + samples.count * format.bytesPerSample)
        data.appendLE(Self.magic)
        data.appendLE(sequence)
        data.appendLE(hostSampleTime)
        data.appendLE(sampleRate)
        data.appendLE(UInt16(frameCount))
        data.append(UInt8(channels))
        data.append(format.rawValue)

        switch format {
        case .opus:
            data.append(payload)
        case .pcm16:
            for s in samples {
                data.appendLE(Int16(clamping: Int((Self.clip(s) * 32767).rounded())))
            }
        case .pcm24:
            for s in samples {
                let v = Int32(Self.clip(s) * 8_388_607)
                data.append(UInt8(truncatingIfNeeded: v))
                data.append(UInt8(truncatingIfNeeded: v >> 8))
                data.append(UInt8(truncatingIfNeeded: v >> 16))
            }
        case .float32:
            for s in samples { data.appendLE(s.bitPattern) }
        }
        return data
    }

    public static func decode(_ data: Data) -> AudioPacket? {
        guard data.count >= headerSize else { return nil }
        return data.withUnsafeBytes { raw -> AudioPacket? in
            func u32(_ o: Int) -> UInt32 { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self)) }
            guard u32(0) == magic else { return nil }
            let seq = u32(4)
            let time = Int64(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: Int64.self))
            let rate = u32(16)
            let frames = Int(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: 20, as: UInt16.self)))
            let channels = Int(raw[22])
            guard let format = Format(rawValue: raw[23]), channels > 0 else { return nil }
            if format == .opus {
                return AudioPacket(sequence: seq, hostSampleTime: time, sampleRate: rate, channels: channels,
                                   opusFrames: frames, payload: Data(raw[headerSize...]))
            }
            let count = frames * channels
            guard raw.count >= headerSize + count * format.bytesPerSample else { return nil }

            var samples = [Float](repeating: 0, count: count)
            var o = headerSize
            switch format {
            case .opus:
                break
            case .pcm16:
                for i in 0..<count {
                    samples[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: Int16.self))) / 32767
                    o += 2
                }
            case .pcm24:
                for i in 0..<count {
                    var v = Int32(raw[o]) | (Int32(raw[o + 1]) << 8) | (Int32(raw[o + 2]) << 16)
                    if v & 0x80_0000 != 0 { v |= ~0xFF_FFFF }  // sign-extend
                    samples[i] = Float(v) / 8_388_607
                    o += 3
                }
            case .float32:
                for i in 0..<count {
                    samples[i] = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self)))
                    o += 4
                }
            }
            return AudioPacket(sequence: seq, hostSampleTime: time, sampleRate: rate,
                               channels: channels, format: format, samples: samples)
        }
    }

    @inline(__always) static func clip(_ s: Float) -> Float { min(max(s, -1), 1) }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
