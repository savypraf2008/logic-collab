import AVFoundation

/// macOS's built-in Opus encoder (AudioToolbox), 48 kHz, 20 ms packets.
final class OpusEncoder {
    static let frames = 960
    let channels: Int
    private let converter: AVAudioConverter
    private let pcmFormat: AVAudioFormat
    private let opusFormat: AVAudioFormat
    /// Encoder lookahead as reported by AudioToolbox.
    let leadingFrames: Int
    /// Packet k of a stream decodes to input frames starting at k*960 - leadingFrames.
    /// (The decoder also trims the start of a stream's first packet; the player
    /// places such a shortened packet at the end of its slot.) See OpusTests.

    init?(channels: Int, bitrate: Int? = nil) {
        guard (1...2).contains(channels),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                      channels: AVAudioChannelCount(channels), interleaved: true) else { return nil }
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
                                               mBytesPerPacket: 0, mFramesPerPacket: UInt32(Self.frames), mBytesPerFrame: 0,
                                               mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &asbd), let conv = AVAudioConverter(from: pcm, to: opus) else { return nil }
        conv.bitRate = bitrate ?? (channels == 2 ? 256_000 : 128_000)
        self.channels = channels
        converter = conv
        pcmFormat = pcm
        opusFormat = opus
        leadingFrames = Int(conv.primeInfo.leadingFrames)
    }

    /// Encodes exactly `frames` interleaved frames; returns 0 or more packets.
    func encode(_ interleaved: ArraySlice<Float>) -> [Data] {
        guard let input = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(Self.frames)) else { return [] }
        input.frameLength = AVAudioFrameCount(Self.frames)
        let dst = input.floatChannelData![0]
        var i = 0
        for v in interleaved { dst[i] = v; i += 1 }
        let out = AVAudioCompressedBuffer(format: opusFormat, packetCapacity: 4,
                                          maximumPacketSize: max(converter.maximumOutputPacketSize, 1500))
        var given = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return input
        }
        guard err == nil, let descs = out.packetDescriptions else { return [] }
        return (0..<Int(out.packetCount)).map { k in
            let d = descs[k]
            return Data(bytes: out.data.advanced(by: Int(d.mStartOffset)), count: Int(d.mDataByteSize))
        }
    }

    func reset() { converter.reset() }
}

/// Matching decoder: one Opus packet -> interleaved float frames.
final class OpusDecoder {
    let channels: Int
    private let converter: AVAudioConverter
    private let pcmFormat: AVAudioFormat
    private let opusFormat: AVAudioFormat

    init?(channels: Int) {
        guard (1...2).contains(channels),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                      channels: AVAudioChannelCount(channels), interleaved: true) else { return nil }
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
                                               mBytesPerPacket: 0, mFramesPerPacket: UInt32(OpusEncoder.frames), mBytesPerFrame: 0,
                                               mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &asbd), let conv = AVAudioConverter(from: opus, to: pcm) else { return nil }
        self.channels = channels
        converter = conv
        pcmFormat = pcm
        opusFormat = opus
    }

    func decode(_ packet: Data, frames: Int) -> [Float]? {
        let input = AVAudioCompressedBuffer(format: opusFormat, packetCapacity: 1, maximumPacketSize: max(packet.count, 1))
        packet.withUnsafeBytes { input.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
        input.byteLength = UInt32(packet.count)
        input.packetCount = 1
        input.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                                         mDataByteSize: UInt32(packet.count))
        guard let out = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(max(frames, OpusEncoder.frames) * 2)) else { return nil }
        var given = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return input
        }
        guard err == nil, out.frameLength > 0 else { return nil }
        let n = Int(out.frameLength) * channels
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: n))
    }

    func reset() { converter.reset() }
}
