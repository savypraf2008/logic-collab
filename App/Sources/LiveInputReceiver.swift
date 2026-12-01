import CollabProtocol
import CoreAudio
import DAWAudio
import Foundation

/// Host: plays the guest's live input into a virtual audio device (BlackHole) so
/// Logic can record it on a normal audio track, and into the host's headphones.
///
/// Timing: each guest packet is stamped with the host time of the DAW audio the
/// guest was hearing. The Logic feed plays every packet exactly `lockedDelay`
/// after that time. So a take recorded in Logic is late by one constant amount,
/// shown in the app, which a negative region Delay in Logic cancels.
final class LiveInputReceiver: @unchecked Sendable {
    private(set) var logicFeed: DAWAudioPlayer?
    private(set) var monitor: DAWAudioPlayer?
    private(set) var lockedDelay: Double?
    private var firstPacketAt: Double?
    let deviceName: String

    init?(deviceNameContains match: String = "BlackHole") {
        let candidates = AudioDevices.outputs.filter { $0.name.localizedCaseInsensitiveContains(match) }
        // Prefer the 2-channel BlackHole: guest audio lands on Logic inputs 1-2.
        guard let device = candidates.first(where: { $0.name.contains("2ch") }) ?? candidates.first else {
            return nil
        }
        deviceName = device.name
        let feed = DAWAudioPlayer()
        feed.initialLatency = 0.06
        do {
            try feed.start()
            try feed.setOutputDevice(device.id)
        } catch {
            return nil
        }
        logicFeed = feed

        let mon = DAWAudioPlayer()
        mon.initialLatency = 0.08
        try? mon.start()
        monitor = mon
    }

    static var virtualDeviceInstalled: Bool {
        AudioDevices.outputs.contains { $0.name.localizedCaseInsensitiveContains("BlackHole") }
    }

    /// WebRTC thread.
    func receive(_ data: Data) {
        if firstPacketAt == nil { firstPacketAt = HostClock.now }
        logicFeed?.receive(data)
        monitor?.receive(data)
    }

    var monitorVolume: Float {
        get { monitor?.volume ?? 0 }
        set { monitor?.volume = newValue }
    }

    var isReceiving: Bool { firstPacketAt != nil }

    /// After ~3 s of audio, freeze the Logic feed's delay at the measured value
    /// plus headroom, rounded up to 10 ms so it's easy to type into Logic.
    /// Returns true when it just locked.
    func lockIfReady() -> Bool {
        guard lockedDelay == nil, let first = firstPacketAt, HostClock.now - first > 3,
              let feed = logicFeed, let current = feed.currentDelay else { return false }
        let target = (ceil((current + 0.04) / 0.01)) * 0.01
        feed.setFixedDelay(target)
        lockedDelay = target
        return true
    }

    /// Re-measure (e.g. after the network got worse and audio started dropping).
    func relock() {
        logicFeed?.setFixedDelay(nil)
        lockedDelay = nil
        firstPacketAt = HostClock.now
    }

    var droppedPackets: Int { logicFeed?.stats.latePackets ?? 0 }

    func stop() {
        logicFeed?.stop()
        monitor?.stop()
    }
}
