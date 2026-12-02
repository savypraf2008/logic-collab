import AVFoundation
import CollabProtocol
import Foundation
import os

/// Host side: turns ScreenCaptureKit PCM into small timestamped `AudioPacket`s.
///
/// Each packet carries the HOST clock time of its first frame (in samples). The
/// guest plays packets back on that timeline, which is how a guest take can later
/// be mapped onto exactly what the host's DAW was outputting.
public final class DAWAudioSender: @unchecked Sendable {
    public var format: AudioPacket.Format = .pcm24
    public var send: ((Data) -> Void)?
    /// Peak levels (L, R) of the last buffer, 0...1.
    public private(set) var peak: (Float, Float) = (0, 0)

    private var sequence: UInt32 = 0
    private var nextSampleTime: Int64?
    private var pending: [Float] = []   // interleaved
    private var pendingStart: Int64 = 0
    private var channels = 2
    private var sampleRate: UInt32 = 48_000
    /// push() runs on capture threads while reset() can come from the main
    /// thread (leave, studio-sync switch); they must never interleave.
    private let lock = OSAllocatedUnfairLock()
    // Opus state
    private var opus: OpusEncoder?
    private var opusStreamStart: Int64 = 0
    private var opusPackets: Int64 = 0
    private var lastFormat: AudioPacket.Format?

    public init() {}

    /// Keep each packet under ~1 KB so it fits in one SCTP chunk: a lost
    /// fragment would otherwise drop the whole message.
    /// Many-channel streams accept a second fragment rather than tiny packets.
    var framesPerPacket: Int {
        if usesOpus { return OpusEncoder.frames }
        return max(48, 960 / (channels * effectiveFormat.bytesPerSample))
    }
    /// Opus handles mono/stereo; wider streams fall back to 16-bit PCM.
    private var usesOpus: Bool { format == .opus && channels <= 2 }
    private var effectiveFormat: AudioPacket.Format { format == .opus && channels > 2 ? .pcm16 : format }
    /// The format actually being sent right now (after fallbacks).
    public var currentFormat: AudioPacket.Format { lock.withLock { usesOpus ? .opus : effectiveFormat } }

    /// `buffer` is float32 non-interleaved (what SCK delivers). `hostTime` is the
    /// buffer's presentation time on the host clock, in seconds.
    public func push(_ buffer: AVAudioPCMBuffer, hostTime: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let ch = Int(buffer.format.channelCount)
        guard frames > 0, ch > 0 else { return }
        sampleRate = UInt32(buffer.format.sampleRate)
        let rate = buffer.format.sampleRate

        var start = Int64((hostTime * rate).rounded())
        if lastFormat != format {          // quality switched: start a clean stream
            flush()
            nextSampleTime = nil
            lastFormat = format
        }
        if let expected = nextSampleTime, abs(start - expected) <= Int64(rate * 0.002), ch == channels {
            start = expected  // contiguous: ignore timestamp jitter so we never create 1-sample gaps
        } else {
            flush()           // discontinuity (capture restarted, silence gap, format change)
            channels = ch
            pendingStart = start
        }
        nextSampleTime = start + Int64(frames)

        var pl: Float = 0, pr: Float = 0
        pending.reserveCapacity(pending.count + frames * ch)
        for f in 0..<frames {
            for c in 0..<ch {
                let s = data[c][f]
                pending.append(s)
                if c == 0 { pl = max(pl, abs(s)) } else if c == 1 { pr = max(pr, abs(s)) }
            }
        }
        peak = (pl, ch > 1 ? pr : pl)

        let n = framesPerPacket * channels
        while pending.count >= n {
            emit(Array(pending[0..<n]))
            pending.removeFirst(n)
            pendingStart += Int64(framesPerPacket)
        }
    }

    public func reset() {
        lock.withLock {
            pending.removeAll()
            nextSampleTime = nil
            opus?.reset()
            opusPackets = 0
            opusStreamStart = 0
        }
    }

    private func flush() {
        defer {
            // A gap or format switch: the next Opus packets start a fresh encoder stream.
            opus?.reset()
            opusPackets = 0
        }
        guard !pending.isEmpty else { return }
        if usesOpus { pending.removeAll(); return }   // < 20 ms tail: dropped rather than padded
        emit(pending)
        pending.removeAll()
    }

    private func emit(_ samples: [Float]) {
        if usesOpus {
            if opus == nil || opus?.channels != channels { opus = OpusEncoder(channels: channels); opusPackets = 0 }
            guard let enc = opus else { return }
            if opusPackets == 0 { opusStreamStart = pendingStart }
            for payload in enc.encode(samples[...]) {
                // Decoded audio lags input by the codec delay: stamp where it really belongs.
                let t = opusStreamStart + opusPackets * Int64(OpusEncoder.frames) - Int64(enc.leadingFrames)
                let packet = AudioPacket(sequence: sequence, hostSampleTime: t, sampleRate: sampleRate, channels: channels,
                                         opusFrames: OpusEncoder.frames, payload: payload)
                sequence &+= 1
                opusPackets += 1
                send?(packet.encoded())
            }
            return
        }
        let packet = AudioPacket(sequence: sequence, hostSampleTime: pendingStart, sampleRate: sampleRate,
                                 channels: channels, format: effectiveFormat, samples: samples)
        sequence &+= 1
        send?(packet.encoded())
    }
}
