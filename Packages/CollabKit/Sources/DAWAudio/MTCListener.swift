import CollabProtocol
import CoreMIDI
import Foundation
import os

/// Host side: listens on every MIDI source (including the IAC bus) for the MTC
/// Logic transmits while playing. Lets the host convert "host time" into
/// "Logic timeline position" when placing guest takes.
public final class MTCListener: @unchecked Sendable {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var decoder = MTCDecoder()
    private let lock = OSAllocatedUnfairLock()
    private var connected = Set<MIDIEndpointRef>()
    public private(set) var lastMessageAt: Double = 0

    public init() {}

    /// True if MTC arrived in the last 2 seconds (i.e. Logic is playing and sending).
    public var isReceiving: Bool { HostClock.now - lock.withLock { lastMessageAt } < 2 }

    public func start() {
        guard client == 0 else { return }
        MIDIClientCreateWithBlock("Logic Collab MTC" as CFString, &client) { [weak self] notification in
            if notification.pointee.messageID == .msgSetupChanged { self?.connectSources() }
        }
        MIDIInputPortCreateWithBlock(client, "MTC In" as CFString, &port) { [weak self] list, _ in
            self?.handle(list)
        }
        connectSources()
    }

    public func smpteSeconds(atHostTime t: Double) -> Double? {
        lock.withLock { decoder.smpteSeconds(atHostTime: t) }
    }

    private func connectSources() {
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            if !connected.contains(src), MIDIPortConnectSource(port, src, nil) == noErr {
                connected.insert(src)
            }
        }
    }

    private func handle(_ list: UnsafePointer<MIDIPacketList>) {
        let dataOffset = MemoryLayout<MIDIPacket>.offset(of: \MIDIPacket.data) ?? 10
        for packet in list.unsafeSequence() {
            let length = Int(packet.pointee.length)
            let ts = packet.pointee.timeStamp
            let time = ts == 0 ? HostClock.now : HostClock.seconds(fromMachTime: ts)
            let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(packet).advanced(by: dataOffset), count: length)
            var i = 0
            while i < length {
                let status = bytes[i]
                if status == 0xF1, i + 1 < length {
                    feed([status, bytes[i + 1]], time)
                    i += 2
                } else if status == 0xF0 {
                    var j = i
                    while j < length, bytes[j] != 0xF7 { j += 1 }
                    feed(Array(bytes[i...min(j, length - 1)]), time)
                    i = j + 1
                } else {
                    i += 1
                }
            }
        }
    }

    private func feed(_ message: [UInt8], _ time: Double) {
        lock.withLock {
            decoder.handle(message, at: time)
            lastMessageAt = HostClock.now
        }
    }
}
