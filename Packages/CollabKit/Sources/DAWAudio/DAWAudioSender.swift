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

    public init() {}

    /// Keep each packet under ~1 KB so it fits in one SCTP chunk: a lost
    /// fragment would otherwise drop the whole message.
    /// Many-channel streams accept a second fragment rather than tiny packets.
    var framesPerPacket: Int { max(48, 960 / (channels * format.bytesPerSample)) }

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
        }
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        emit(pending)
        pending.removeAll()
    }

    private func emit(_ samples: [Float]) {
        let packet = AudioPacket(sequence: sequence, hostSampleTime: pendingStart, sampleRate: sampleRate,
                                 channels: channels, format: format, samples: samples)
        sequence &+= 1
        send?(packet.encoded())
    }
}
