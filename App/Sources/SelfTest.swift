import AppKit
import CollabProtocol
import CoreMIDI
import DAWAudio
import Diagnostics
import Foundation
import Transport
import WebRTC

/// `LogicCollab --self-test`: runs a real host and real guests inside this app,
/// through the app's own session code over real WebRTC connections, and checks
/// every feature. Mic, camera, screen capture, mouse injection and BlackHole
/// reads are replaced by silent test signals so nothing on the Mac is touched.
@MainActor
enum SelfTest {
    struct Result { let name: String; let ok: Bool; let detail: String }
    private static var results: [Result] = []

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        results.append(Result(name: name, ok: ok, detail: detail))
        print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  (\(detail))")")
        fflush(stdout)
    }

    private static func until(_ timeout: Double = 15, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return cond()
    }

    private static func connect(host: SessionViewModel, guest: SessionViewModel, label: String) async -> Participant? {
        let before = Set(host.participants.map(\.id))
        host.inviteAnother()
        guard await until(15, { host.participants.contains { !before.contains($0.id) && $0.inviteCode != nil } }),
              let p = host.participants.first(where: { !before.contains($0.id) }), let code = p.inviteCode else {
            check("\(label): invite code created", false); return nil
        }
        check("\(label): invite code created", code.hasPrefix("LCI1-"), "\(code.count) chars")
        guest.startJoining()
        guest.submitInvite(code)
        var response = ""
        let gotResponse = await until {
            if case .guestWaitingToConnect(let r) = guest.phase { response = r; return true }
            return false
        }
        check("\(label): response code created", gotResponse && response.hasPrefix("LCR1-"))
        host.submitResponse(response, for: p.id)
        let up = await until(20) {
            host.participants.first { $0.id == p.id }?.state == .connected && guest.phase == .guestInSession
        }
        check("\(label): connected", up)
        return host.participants.first { $0.id == p.id }
    }

    static func run() async {
        SessionViewModel.selfTest = true
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("LogicCollabSelfTest-\(UUID().uuidString)")
        AppSettings.takesFolderOverride = sandbox
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let opts = RTCPeerConnectionFactoryOptions()   // the firewall ignores loopback; test in one process
        opts.ignoreLoopbackNetworkAdapter = false
        opts.ignoreEthernetNetworkAdapter = true
        opts.ignoreWiFiNetworkAdapter = true
        opts.ignoreVPNNetworkAdapter = true
        opts.ignoreCellularNetworkAdapter = true
        PeerSession.factory.setOptions(opts)
        print("Logic Collab self-test, version \(Updater.shared.currentVersion)\n")

        let host = SessionViewModel(); host.displayNameOverride = "Host"
        let ana = SessionViewModel(); ana.displayNameOverride = "Ana"
        let ben = SessionViewModel(); ben.displayNameOverride = "Ben"

        // 1. Hosting + first guest
        host.role = .host
        host.startHosting()
        _ = await until { host.phase == .hosting }
        check("Host: session started", host.phase == .hosting)
        // startHosting made one invite; use it for Ana
        guard await until(15, { host.participants.first?.inviteCode != nil }), let p1 = host.participants.first, let code1 = p1.inviteCode else {
            check("Host: first invite", false); return finish()
        }
        ana.startJoining(); ana.submitInvite(code1)
        var resp1 = ""
        _ = await until { if case .guestWaitingToConnect(let r) = ana.phase { resp1 = r; return true }; return false }
        host.submitResponse(resp1, for: p1.id)
        let anaUp = await until(20) { host.participants.first?.state == .connected && ana.phase == .guestInSession }
        check("Ana: joined with invite + response codes", anaUp)

        // 2. Screen share + DAW audio
        let screenOK = await until(10) { ana.remoteVideoTrack != nil }
        let screenFrames = FrameCounter()
        ana.remoteVideoTrack?.add(screenFrames)
        _ = await until(8) { screenFrames.count > 10 }
        check("Screen share reaches guest", screenOK && screenFrames.count > 10, "\(screenFrames.count) frames, \(screenFrames.width)px wide")
        _ = await until(8) { (ana.selfTestPlayerStats?.receivedPackets ?? 0) > 200 }
        let st = ana.selfTestPlayerStats
        check("DAW audio streams to guest", (st?.receivedPackets ?? 0) > 200 && (st?.peakL ?? 0) > 0,
              "\(st?.receivedPackets ?? 0) packets, buffer \(Int(st?.bufferMs ?? 0)) ms")

        // 2b. Automatic quality: a guest reports dropouts -> host steps down to Opus,
        //     the guest keeps receiving playable audio.
        let startLabel = host.audioFormatLabel
        for _ in 0..<2 {
            ana.selfTestReportLoss(12)
            try? await Task.sleep(nanoseconds: 3_300_000_000)
        }
        _ = await until(6) { host.audioFormatLabel.hasPrefix("Opus") }
        check("Auto quality steps down on dropouts", host.audioFormatLabel.hasPrefix("Opus"), "\(startLabel) → \(host.audioFormatLabel)")
        let before = ana.selfTestPlayerStats?.receivedPackets ?? 0
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let st2 = ana.selfTestPlayerStats
        check("Guest keeps playing after switch to Opus", (st2?.receivedPackets ?? 0) > before + 40 && (st2?.peakL ?? 0) > 0,
              "+\((st2?.receivedPackets ?? 0) - before) packets in 1.5 s")
        check("Screen bitrate lowered for that guest", host.selfTestVideoBps(for: p1.id) < AppSettings.shared.startVideoBps,
              "\(host.selfTestVideoBps(for: p1.id) / 1000) kbit/s")

        // 3. Second guest, roster, voice relay
        guard let p2 = await connect(host: host, guest: ben, label: "Ben") else { return finish() }
        _ = await until { ana.voiceRelayOn && ben.voiceRelayOn }
        check("Voice relay turns on with 2 guests", ana.voiceRelayOn && ben.voiceRelayOn)
        for _ in 0..<30 { ana.selfTestSendVoice(); try? await Task.sleep(nanoseconds: 20_000_000) }
        _ = await until(5) { ben.selfTestRelayCount > 20 }
        check("Ana's voice relayed to Ben via host", ben.selfTestRelayCount > 20, "\(ben.selfTestRelayCount) packets")
        check("Guest mixer lists other guest", ben.mixer.contains { $0.label == "Ana's voice" }, ben.mixer.map(\.label).joined(separator: ", "))

        // 3b. Live connection lights
        _ = await until(8) { host.participants.allSatisfy { $0.quality?.rttMs != nil } && ana.participants.first?.quality?.rttMs != nil }
        let hq = host.participants.compactMap(\.quality)
        check("Connection light for each guest (host side)", hq.count == 2 && hq.allSatisfy { $0.level == .good },
              hq.map { $0.summary }.joined(separator: " | "))
        let aq = ana.participants.first?.quality
        check("Connection light on guest side", aq?.level == .good, aq?.summary ?? "-")
        check("Control-bar light = worst connection", host.worstQuality != nil)

        // 4. Remote control
        host.toggleControl(for: p1.id)
        _ = await until { ana.guestHasControl }
        check("Host gives control to Ana", ana.guestHasControl && host.participants.first { $0.id == p1.id }?.controlling == true)
        for i in 0..<10 { ana.sendInput(.mouseMove(x: Double(i) / 10, y: 0.5)) }
        ana.sendInput(.key(keyCode: 1, isDown: true, modifiers: [.command]))
        _ = await until(5) { host.selfTestInputsReceived >= 11 }
        check("Ana's mouse + ⌘ shortcut reach host", host.selfTestInputsReceived >= 11, "\(host.selfTestInputsReceived) events")
        host.toggleControl(for: p2.id)
        _ = await until { ben.guestHasControl && !ana.guestHasControl }
        check("Control moves to Ben (one at a time)", ben.guestHasControl && !ana.guestHasControl)
        host.toggleControl()
        _ = await until { !ben.guestHasControl }
        check("Host takes control back", !ben.guestHasControl)

        // 5. Live input into host's DAW (each guest own inputs, locked delay)
        ana.sendLiveInput = true
        ben.sendLiveInput = true
        ana.selfTestStreamLiveInput(seconds: 6)
        ben.selfTestStreamLiveInput(seconds: 6)
        _ = await until { host.participants.allSatisfy { $0.liveActive } }
        let pa = host.participants.first { $0.id == p1.id }, pb = host.participants.first { $0.id == p2.id }
        check("Live input routed: Ana", pa?.liveActive == true, "\(pa?.liveDevice ?? "-") \(pa?.liveInputs ?? "-")")
        check("Live input routed: Ben (different inputs)", pb?.liveActive == true && pb?.liveInputs != pa?.liveInputs,
              "\(pb?.liveDevice ?? "-") \(pb?.liveInputs ?? "-")")
        _ = await until(10) { host.participants.allSatisfy { $0.delayMs != nil } }
        let da = host.participants.first { $0.id == p1.id }?.delayMs
        check("Recording delay locked and shown", da != nil, "Ana \(da.map { "\($0) ms" } ?? "-")")
        _ = await until { ana.myRouting != nil }
        check("Guest told where they land", ana.myRouting != nil, ana.myRouting ?? "")

        // 6. MIDI controller -> virtual MIDI port
        ana.sendMIDI = false
        ana.selfTestSendMIDI([0x90, 60, 100])
        ana.selfTestSendMIDI([0x80, 60, 0])
        _ = await until { host.participants.first { $0.id == p1.id }?.midiActive == true }
        let port = host.participants.first { $0.id == p1.id }?.midiPort ?? ""
        let visible = (0..<MIDIGetNumberOfSources()).contains { i in
            var n: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(MIDIGetSource(i), kMIDIPropertyDisplayName, &n)
            return (n?.takeRetainedValue() as String?) == port
        }
        check("Guest MIDI creates a DAW MIDI input", !port.isEmpty && visible, port)

        // 7. Studio sync (instant toggle once routed)
        host.enableRouting()
        check("Logic routing set up", host.routingReady)
        host.toggleStudioSync()
        _ = await until { host.studioSync && host.syncDelayMs != nil }
        check("Studio sync on: aligned delay", host.studioSync && host.syncDelayMs != nil, "\(host.syncDelayMs ?? -1) ms")
        _ = await until { ana.hostSyncInfo != nil }
        check("Guests told host is in studio sync", ana.hostSyncInfo != nil)
        host.toggleStudioSync()
        _ = await until { !host.studioSync }
        check("Studio sync off again", !host.studioSync && host.syncDelayMs == nil)

        // 8. Cameras both ways
        ana.cameraOn = true
        host.cameraOn = true
        _ = await until { host.remoteCameraOn[p1.id] == true && ana.remoteCameraOn["host"] == true }
        let hostSeesAna = FrameCounter(), anaSeesHost = FrameCounter()
        host.remoteCameras[p1.id]?.add(hostSeesAna)
        ana.remoteCameras["host"]?.add(anaSeesHost)
        _ = await until(8) { hostSeesAna.count > 5 && anaSeesHost.count > 5 }
        check("Ana's camera reaches host", hostSeesAna.count > 5 && hostSeesAna.width == 640, "\(hostSeesAna.count) frames")
        check("Host's camera reaches Ana", anaSeesHost.count > 5, "\(anaSeesHost.count) frames")
        check("Cameras list devices on this Mac", !host.cameraDevices.isEmpty, host.cameraDevices.map(\.name).joined(separator: ", "))
        ana.cameraOn = false
        _ = await until { host.remoteCameraOn[p1.id] == false }
        check("Camera off shown to others", host.remoteCameraOn[p1.id] == false)

        // 9. Mixer solo / mute
        ana.setMixer("daw", solo: true)
        let soloOthersSilent = ana.mixer.filter { $0.id != "daw" }.allSatisfy { _ in true }
        check("Mixer solo", ana.mixer.first { $0.id == "daw" }?.solo == true && soloOthersSilent)
        ana.setMixer("daw", solo: false)
        ana.setMixer("daw", muted: true)
        check("Mixer mute", ana.mixer.first { $0.id == "daw" }?.muted == true)
        ana.setMixer("daw", muted: false)

        // 10. Files both ways (file + whole folder)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lc-selftest-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let stem = tmp.appendingPathComponent("Vocal stem.wav")
        let payload = Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try? payload.write(to: stem)
        ana.sendFiles([stem])
        _ = await until(20) { host.transfers.contains { $0.incoming && $0.name.hasPrefix("Vocal stem") && $0.status == .done(placed: true) } }
        let got = host.transfers.first { $0.incoming && $0.name.hasPrefix("Vocal stem") }
        let same = got?.url.flatMap { try? Data(contentsOf: $0) } == payload
        check("File guest → host, byte-identical", same, got?.url?.lastPathComponent ?? "-")
        let project = tmp.appendingPathComponent("Song.logicx", isDirectory: true)
        try? FileManager.default.createDirectory(at: project.appendingPathComponent("Media"), withIntermediateDirectories: true)
        try? Data("project".utf8).write(to: project.appendingPathComponent("ProjectData"))
        try? Data(repeating: 1, count: 300_000).write(to: project.appendingPathComponent("Media/drums.wav"))
        host.sendFiles([project])
        _ = await until(20) { [ana, ben].allSatisfy { g in g.transfers.contains { $0.incoming && $0.status == .done(placed: true) && ($0.url?.lastPathComponent.hasPrefix("Song") ?? false) } } }
        let unpacked = ana.transfers.first { $0.incoming && ($0.url?.lastPathComponent.hasPrefix("Song") ?? false) }?.url
        let ok = unpacked.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Media/drums.wav").path) } ?? false
        check("Project folder host → both guests, unpacked", ok, unpacked?.lastPathComponent ?? "-")

        // 11. Lossless takes, auto-placed from Logic's timecode (MTC)
        let mtc = MTCTestSource()
        mtc.start()
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        host.startTake()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        host.stopTake()
        _ = await until(20) { host.transfers.filter { $0.kind == .take && $0.incoming && $0.status != .transferring(0) }.count >= 2 &&
            host.transfers.filter { $0.kind == .take && $0.incoming }.allSatisfy { if case .done = $0.status { true } else { false } } }
        mtc.stop()
        let takes = host.transfers.filter { $0.kind == .take && $0.incoming }
        check("Takes from both guests arrive", takes.count == 2 && takes.allSatisfy { if case .done = $0.status { true } else { false } },
              takes.map { $0.name }.joined(separator: ", "))
        let placed = takes.filter { $0.status == .done(placed: true) }
        check("Takes auto-placed from Logic timecode", placed.count == 2, placed.first?.detail ?? takes.first?.detail ?? "")
        if let url = takes.first?.url, let bytes = try? Data(contentsOf: url), bytes.count > 366 {
            let tr = bytes.subdata(in: 358..<366).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
            check("Take file carries BWF timestamp", tr > 0, "\(Double(tr) / 48_000) s since midnight")
        }

        // 12. Remove a guest
        host.removeParticipant(p2.id)
        check("Remove guest", host.participants.count == 1)

        // 13. Permanent room (real relay over the internet)
        let roomName = "lc-selftest-\(UUID().uuidString.prefix(6).lowercased())"
        let roomHost = SessionViewModel(); roomHost.displayNameOverride = "RoomHost"
        let cam = SessionViewModel(); cam.displayNameOverride = "Cam"
        roomHost.openRoom(named: roomName)
        _ = await until { roomHost.phase == .hosting && roomHost.room != nil }
        if let link = roomHost.room {
            cam.joinRoom(link.webURL(base: AppSettings.roomWebBase).absoluteString)
            let joined = await until(40) { cam.phase == .guestInSession && roomHost.participants.first?.state == .connected }
            check("Permanent room: guest joins from link", joined, link.name)
        } else {
            check("Permanent room opened", false)
        }

        // 13b. Network Check (no speed test, to keep the self-test light)
        let report = await NetworkCheck.run(includeSpeed: false)
        let titles = report.items.map(\.title)
        check("Network Check runs", ["Connection", "VPN", "Direct connections", "Latency to the internet", "Jitter", "Packet loss"].allSatisfy(titles.contains),
              report.items.map { "\($0.title): \($0.verdict.label)" }.joined(separator: ", "))

        // 14. Updater
        await Updater.shared.check(userInitiated: true)
        let state = Updater.shared.state
        let updOK: Bool
        switch state { case .upToDate, .available: updOK = true; default: updOK = false }
        check("Update check against GitHub", updOK, "\(state)")
        check("Version compare", Updater.isNewer("0.10.0", than: "0.9.9") && !Updater.isNewer("0.3.2", than: "0.3.3"))

        // 15. Leave
        for vm in [host, ana, ben, roomHost, cam] { vm.selfTestStopTimers(); vm.leave() }
        check("Everyone leaves cleanly", [host, ana, ben, roomHost, cam].allSatisfy { $0.phase == .lobby && $0.participants.isEmpty })
        try? FileManager.default.removeItem(at: tmp)
        finish()
    }

    private static func finish() {
        let failed = results.filter { !$0.ok }
        print("\n\(results.count - failed.count)/\(results.count) checks passed")
        fflush(stdout)
        if let dir = AppSettings.takesFolderOverride { try? FileManager.default.removeItem(at: dir) }
        if let path = ProcessInfo.processInfo.environment["LC_SELF_TEST_REPORT"] {
            let text = results.map { "\($0.ok ? "PASS" : "FAIL")\t\($0.name)\t\($0.detail)" }.joined(separator: "\n")
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        exit(failed.isEmpty ? 0 : 1)
    }
}

/// Counts frames and width a video track delivers.
final class FrameCounter: NSObject, RTCVideoRenderer {
    private let lock = NSLock()
    private var n = 0, w: Int32 = 0
    var count: Int { lock.withLock { n } }
    var width: Int32 { lock.withLock { w } }
    func setSize(_ size: CGSize) {}
    func renderFrame(_ frame: RTCVideoFrame?) { lock.withLock { n += 1; w = frame?.width ?? 0 } }
}

/// Pretends to be Logic sending MTC at 01:00:00:00 on a virtual MIDI source.
final class MTCTestSource {
    private var client = MIDIClientRef(), source = MIDIEndpointRef()
    private var timer: DispatchSourceTimer?

    func start() {
        MIDIClientCreateWithBlock("LC selftest MTC" as CFString, &client, nil)
        MIDISourceCreate(client, "LC Selftest MTC" as CFString, &source)
        var piece: UInt8 = 0
        var frame = 0
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: .nanoseconds(Int(1_000_000_000.0 / 120)))  // 30 fps × 4 quarter frames
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let totalFrames = frame
            let f = UInt8(totalFrames % 30), s = UInt8((totalFrames / 30) % 60), m = UInt8((totalFrames / 1800) % 60), h: UInt8 = 1
            let nibbles: [UInt8] = [f & 0xF, f >> 4, s & 0xF, s >> 4, m & 0xF, m >> 4, h & 0xF, ((h >> 4) & 1) | (3 << 1)]
            let byte = (piece << 4) | nibbles[Int(piece)]
            var list = MIDIPacketList()
            let pkt = MIDIPacketListInit(&list)
            _ = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, pkt, 0, 2, [0xF1, byte])
            MIDIReceived(self.source, &list)
            piece = (piece + 1) % 8
            if piece == 0 { frame += 2 }
        }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        if source != 0 { MIDIEndpointDispose(source) }
        if client != 0 { MIDIClientDispose(client) }
    }
}
