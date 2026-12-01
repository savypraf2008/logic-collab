import CollabProtocol
import CoreAudio
import DAWAudio
import Foundation

/// Host: plays one guest's live input into a virtual audio device (BlackHole) on
/// that guest's own inputs, so Logic records it on a normal track; plus a
/// monitor copy to the host's headphones.
///
/// Timing: each guest packet is stamped with the host time of the DAW audio the
/// guest was hearing. The Logic feed plays every packet exactly `lockedDelay`
/// after that time, so recordings are late by one constant, displayed amount.
final class LiveInputReceiver: @unchecked Sendable {
    let logicFeed: DAWAudioPlayer
    let monitor: DAWAudioPlayer
    let deviceName: String
    /// 0-based first device channel (Logic shows it as input firstChannel+1).
    let firstChannel: Int
    let channels: Int
    private(set) var lockedDelay: Double?
    private var firstPacketAt: Double?

    /// Virtual devices in order of preference. 16ch gives each of 4 guests 4 inputs.
    static func pickDevice(channels: Int, slot: Int, allowTwoChannel: Bool = true) -> (AudioDevice, Int)? {
        let outs = AudioDevices.outputs.filter { $0.name.localizedCaseInsensitiveContains("BlackHole") }
        let stride = 4
        if let big = outs.filter({ $0.outputChannels >= slot * stride && $0.outputChannels > 2 })
            .min(by: { $0.outputChannels < $1.outputChannels }) {
            return (big, (slot - 1) * stride)
        }
        if allowTwoChannel, slot == 1, channels <= 2, let two = outs.first(where: { $0.outputChannels >= 2 }) { return (two, 0) }
        return nil
    }

    static var virtualDeviceInstalled: Bool {
        AudioDevices.outputs.contains { $0.name.localizedCaseInsensitiveContains("BlackHole") }
    }

    /// - allowTwoChannel: false in studio sync, where BlackHole 2ch carries Logic's output.
    init?(slot: Int, channels requested: Int, allowTwoChannel: Bool = true) {
        let channels = max(1, min(requested, 4))
        guard let (device, first) = Self.pickDevice(channels: channels, slot: slot, allowTwoChannel: allowTwoChannel) else { return nil }
        deviceName = device.name
        firstChannel = first
        self.channels = channels

        logicFeed = DAWAudioPlayer(channels: channels, direct: true)
        logicFeed.initialLatency = 0.06
        var map = [Int](repeating: -1, count: device.outputChannels)
        for c in 0..<channels where first + c < map.count { map[first + c] = c }
        do {
            try logicFeed.start()
            try logicFeed.setOutputDevice(device.id, channelMap: map)
        } catch {
            return nil
        }
        monitor = DAWAudioPlayer(channels: 2)
        monitor.initialLatency = 0.08
        try? monitor.start()
    }

    /// WebRTC thread.
    func receive(_ data: Data) {
        if firstPacketAt == nil { firstPacketAt = HostClock.now }
        logicFeed.receive(data)
        monitor.receive(data)
    }

    var inputLabel: String {
        channels == 1 ? "input \(firstChannel + 1)" : "inputs \(firstChannel + 1)–\(firstChannel + channels)"
    }

    /// After ~3 s of audio, freeze the Logic feed's delay at the measured value
    /// plus headroom (never below `minDelay`), rounded up to 10 ms.
    func lockIfReady(minDelay: Double?) -> Double? {
        guard lockedDelay == nil, let first = firstPacketAt, HostClock.now - first > 3,
              let current = logicFeed.currentDelay else { return nil }
        let target = max(DelayLock.round(current + 0.04), minDelay ?? 0)
        logicFeed.setFixedDelay(target)
        lockedDelay = target
        return target
    }

    func relock() {
        logicFeed.setFixedDelay(nil)
        lockedDelay = nil
        firstPacketAt = HostClock.now
    }

    var droppedPackets: Int { logicFeed.stats.latePackets }

    func stop() {
        logicFeed.stop()
        monitor.stop()
    }
}
