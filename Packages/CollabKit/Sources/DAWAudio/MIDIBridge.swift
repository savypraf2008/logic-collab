import CollabProtocol
import CoreMIDI
import Foundation
import os

/// Guest side: captures every connected MIDI controller (keyboards, pads, faders).
public final class MIDIInputCapture: @unchecked Sendable {
    /// Raw MIDI bytes of one packet, plus the guest-clock time it was played.
    public var onMessage: (([UInt8], Double) -> Void)?
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var connected = Set<MIDIEndpointRef>()
    public private(set) var sourceNames: [String] = []

    public init() {}

    public func start() {
        guard client == 0 else { return }
        MIDIClientCreateWithBlock("Logic Collab MIDI In" as CFString, &client) { [weak self] n in
            if n.pointee.messageID == .msgSetupChanged { self?.connectSources() }
        }
        MIDIInputPortCreateWithBlock(client, "In" as CFString, &port) { [weak self] list, _ in
            self?.handle(list)
        }
        connectSources()
    }

    public func stop() {
        if client != 0 { MIDIClientDispose(client) }
        client = 0
        connected.removeAll()
    }

    private func connectSources() {
        var names: [String] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            let name = MIDIEndpointName(src)
            // Skip our own virtual ports and the IAC bus (Logic's MTC/clock lives there).
            if name.hasPrefix("Logic Collab") || name.localizedCaseInsensitiveContains("IAC") { continue }
            names.append(name)
            if !connected.contains(src), MIDIPortConnectSource(port, src, nil) == noErr { connected.insert(src) }
        }
        sourceNames = names
    }

    private func handle(_ list: UnsafePointer<MIDIPacketList>) {
        let dataOffset = MemoryLayout<MIDIPacket>.offset(of: \MIDIPacket.data) ?? 10
        for packet in list.unsafeSequence() {
            let length = Int(packet.pointee.length)
            let bytes = Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(packet).advanced(by: dataOffset), count: length))
            // Drop clock / active sensing / MTC: timing info, not performance.
            let filtered = bytes.filter { $0 != 0xF8 && $0 != 0xFE && $0 != 0xF1 }
            guard !filtered.isEmpty, filtered.contains(where: { $0 >= 0x80 }) else { continue }
            let ts = packet.pointee.timeStamp
            let t = ts == 0 ? HostClock.now : HostClock.seconds(fromMachTime: ts)
            onMessage?(filtered, t)
        }
    }
}

/// Host side: a virtual MIDI input that shows up in Logic as "Logic Collab – <name>".
/// Events are emitted `delay` seconds after the host time the guest heard, the same
/// constant offset as their live audio, so one Region Delay fixes both.
public final class MIDIVirtualSource: @unchecked Sendable {
    public let name: String
    private var client = MIDIClientRef()
    private var source = MIDIEndpointRef()
    private let queue = DispatchQueue(label: "midi.out", qos: .userInteractive)

    public init?(name: String) {
        self.name = name
        guard MIDIClientCreateWithBlock("Logic Collab MIDI Out" as CFString, &client, nil) == noErr,
              MIDISourceCreate(client, name as CFString, &source) == noErr else { return nil }
    }

    deinit {
        if source != 0 { MIDIEndpointDispose(source) }
        if client != 0 { MIDIClientDispose(client) }
    }

    /// Emit at host time `at` (seconds); immediately if nil or already past.
    /// Uses mach_wait_until on a serial queue: dispatch timers coalesce by ~10 ms.
    public func send(_ bytes: [UInt8], at hostTime: Double?) {
        let due = hostTime.map { HostClock.machTime(fromSeconds: $0) }
        queue.async { [weak self] in
            if let due, due > mach_absolute_time() { mach_wait_until(due) }
            self?.emitNow(bytes, timestamp: due ?? 0)
        }
    }

    private func emitNow(_ bytes: [UInt8], timestamp: MIDITimeStamp) {
        var list = MIDIPacketList()
        let packet = MIDIPacketListInit(&list)
        // Stamp with the intended time too, for apps that honor timestamps.
        _ = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, packet, timestamp, bytes.count, bytes)
        MIDIReceived(source, &list)
    }
}

func MIDIEndpointName(_ e: MIDIEndpointRef) -> String {
    var name: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &name)
    return (name?.takeRetainedValue() as String?) ?? "MIDI"
}

/// Freezes a delay after a few seconds of measurements (max observed + headroom,
/// rounded up to 10 ms), so MIDI-only guests also get a constant offset.
public struct DelayLock: Sendable {
    public private(set) var locked: Double?
    private var worst: Double = 0
    private var first: Double?
    public init() {}

    public mutating func observe(lateness: Double, now: Double = HostClock.now) {
        guard locked == nil else { return }
        if first == nil { first = now }
        worst = max(worst, lateness)
        if let first, now - first > 3 { locked = Self.round(worst + 0.04) }
    }

    public mutating func force(_ value: Double) { locked = value }
    public mutating func reset() { locked = nil; worst = 0; first = nil }

    public static func round(_ s: Double) -> Double { ceil(s / 0.01) * 0.01 }
}
