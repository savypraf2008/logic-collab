import AppKit
import AVFoundation
import CollabProtocol
import Combine
import DAWAudio
import Diagnostics
import Foundation
import HostCapture
import os
import RemoteInput
import Transport
import WebRTC

/// One remote person, as shown in the UI.
struct Participant: Identifiable, Equatable {
    let id: String
    var slot: Int                      // host = 0, guests 1...4
    var name: String
    var state: PeerSession.State = .new
    var inviteCode: String?            // host: invite waiting for a response
    var viaRoom = false
    var rttMs: Double?
    var controlling = false
    // live input into the host's Logic
    var liveActive = false
    var liveDevice: String?
    var liveInputs: String?
    var delayMs: Int?
    var dropped = 0
    var midiActive = false
    var midiPort: String?
    /// Live connection light (green / yellow / red).
    var quality: ConnectionQuality?
}

/// A channel in the built-in mixer (local listening levels only).
struct MixerChannel: Identifiable, Equatable {
    let id: String
    var label: String
    var volume: Double
    var muted = false
    var solo = false
    var peak: Float = 0
}

/// Everything that belongs to one connection.
final class PeerLink {
    let id: String
    var slot: Int
    let peer: PeerSession
    var name = ""
    var roomGuestID: String?
    let incoming = IncomingTransfer()
    var outgoing: [Outgoing] = []
    var sending = false
    var live: LiveInputReceiver?
    var midiOut: MIDIVirtualSource?
    var delay = DelayLock()
    /// Audio counters at the last quality update (for per-second loss rates).
    var lastAudio: (received: Int, missed: Int)?
    /// Counters at the last audio-health report we sent/received.
    var lastHealth: (received: Int, missed: Int)?
    var reportedLoss: Double = 0
    /// Screen-share bitrate for this guest (lowered while their audio drops out).
    var videoBps = 0
    var cleanReports = 0

    init(id: String, slot: Int, peer: PeerSession) {
        self.id = id
        self.slot = slot
        self.peer = peer
    }
}

final class SessionViewModel: ObservableObject {
    enum Phase: Equatable {
        case lobby
        case hosting
        case guestPastingInvite
        case guestPreparing
        case guestWaitingToConnect(response: String)
        case guestJoiningRoom(String)
        case guestInSession
    }

    static let maxGuests = 4

    @Published var phase: Phase = .lobby
    @Published var role: PeerRole = .host
    @Published var participants: [Participant] = []
    @Published var errorMessage: String? { didSet { if errorMessage == nil { permissionHelp = nil } } }
    /// Which macOS privacy pane the current error is about (shows Open Settings / Quit & Reopen).
    @Published var permissionHelp: PermissionPane?

    enum PermissionPane: String {
        case screenRecording = "Privacy_ScreenCapture"
        case accessibility = "Privacy_Accessibility"
        case microphone = "Privacy_Microphone"
        case camera = "Privacy_Camera"
    }

    func openPrivacySettings(_ pane: PermissionPane) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// macOS only applies a new Screen Recording grant to a fresh launch.
    func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? p.run()
        Updater.isInstalling = true   // relaunching: skip the quit warning
        NSApp.terminate(nil)
    }

    // Talkback
    @Published var micOn = true { didSet { applyMic() } }
    @Published var pushToTalk = false { didSet { applyMic() } }
    @Published var pttHeld = false { didSet { applyMic() } }

    // Mixer
    @Published var mixer: [MixerChannel] = []
    @Published var dawPeak: (Float, Float) = (0, 0)
    @Published var bufferMs: Double = 0

    // Remote control
    @Published var guestHasControl = false            // guest side
    @Published var autoAcceptControl = true           // host: accept guests' requests

    // Guest: what I send
    @Published var inputDevices: [AudioDevice] = []
    @Published var selectedInputDevice: AudioDeviceID? { didSet { applyInputDevice() } }
    @Published var inputChannelCount = 2
    @Published var selectedChannels: Set<Int> = [0] { didSet { applyChannels() } }
    @Published var sendLiveInput = false { didSet { applyLiveInput() } }
    @Published var sendMIDI = false { didSet { applyMIDI() } }
    @Published var midiSources: [String] = []
    @Published var myRouting: String?
    @Published var inputPeak: Float = 0

    // Takes & files
    @Published var transfers: [TransferItem] = []
    @Published var isRecordingTake = false
    @Published var mtcActive = false

    // Rooms
    @Published var room: RoomLink?
    @Published var virtualDeviceInstalled = LiveInputReceiver.virtualDeviceInstalled

    // Camera
    @Published var cameraOn = false { didSet { if cameraOn != oldValue { applyCamera() } } }
    @Published var localCameraTrack: RTCVideoTrack?
    @Published var cameraDevices: [CameraChoice] = []
    @Published var selectedCameraID: String = AppSettings.shared.cameraID
    private var cameraObservers: [NSObjectProtocol] = []

    struct CameraChoice: Identifiable, Hashable {
        let id: String      // AVCaptureDevice.uniqueID
        let name: String
    }
    @Published var remoteCameras: [String: RTCVideoTrack] = [:]
    @Published var remoteCameraOn: [String: Bool] = [:]

    // Studio sync (host hears the DAW and guests lined up; guests hear themselves instantly)
    @Published var studioSync = false { didSet { if studioSync != oldValue { applyStudioSync() } } }
    @Published var syncDelayMs: Int?
    @Published var hostSyncInfo: String?          // guest side
    @Published var showSyncSetup = false
    @Published var routingReady = false
    @Published var routingMeter: Float = 0
    @Published var syncFlash: Date?               // drives the on/off HUD
    /// What's being sent right now: host = Logic to guests, guest = my live input.
    @Published var audioFormatLabel = ""
    private var dawQuality: AudioQualityController?
    private var liveQuality: AudioQualityController?
    private var tickCount = 0

    // Guest viewer
    @Published var remoteVideoTrack: RTCVideoTrack?
    @Published var remoteScreenSize = CGSize(width: 16, height: 10)

    let settings = AppSettings.shared

    // MARK: Self-test seams (LogicCollab --self-test)
    /// Real session code end to end; only the device edges (mic, camera, screen
    /// capture, mouse injection, BlackHole reads) are replaced by silent test signals.
    static var selfTest = false
    var displayNameOverride: String?
    var myName: String { displayNameOverride ?? settings.displayName }
    @Published var voiceRelayOn = false
    private(set) var selfTestInputsReceived = 0
    private var testCamera: ScreenVideoSource?
    private var testTimers: [DispatchSourceTimer] = []
    private var takeStartedAt: Double?

    private var links: [PeerLink] = []
    private let broadcastLock = OSAllocatedUnfairLock()
    private var broadcastPeers: [PeerSession] = []      // capture thread reads this
    /// For WebRTC-thread lookups (never block on the main thread from there).
    private var liveBySession: [ObjectIdentifier: LiveInputReceiver] = [:]
    private var slotBySession: [ObjectIdentifier: Int] = [:]
    private var host: HostPipeline?
    private var captureStarted = false
    private var injector: InputInjector?
    private var controllingID: String?
    private let overrideMonitor = HostOverrideMonitor()
    private let mtc = MTCListener()
    private var roomSignaling: RoomSignaling?
    private var myRoomID = UUID().uuidString
    private var helloTimer: Timer?

    // Guest-side audio
    private(set) var player: DAWAudioPlayer?
    private var recorder: TakeRecorder?
    private var liveSender: DAWAudioSender?
    private var midiCapture: MIDIInputCapture?
    private var voiceCapture: VoiceCapture?
    private let relayLock = OSAllocatedUnfairLock()
    private var relayPlayers: [Int: DAWAudioPlayer] = [:]
    private var roster: [RosterEntry] = []
    private var currentTakeID: String?
    private var meterTimer: Timer?
    private lazy var camera = CameraCapture()
    private var deviceCapture: DeviceAudioCapture?
    /// Encodes Logic's audio from BlackHole 2ch (to guests and your headphones).
    private var logicSender: DAWAudioSender?
    private var dawMonitor: DAWAudioPlayer?        // read on the capture thread via broadcastLock
    private var monitorDelay: Double?
    private var syncHotKey: GlobalHotKey?

    init() {
        overrideMonitor.onHostActivity = { [weak self] in
            DispatchQueue.main.async { self?.revokeControl(reason: .hostMovedMouse) }
        }
        refreshCameras()
        // Logic plays through this app when routed: start passing it through at launch.
        if settings.routeLogicThroughApp && !CommandLine.arguments.contains("--self-test") {
            DispatchQueue.main.async { [weak self] in self?.startRouting() }
        }
        // Plugging in / unplugging a camera (or an iPhone for Continuity Camera) updates the list.
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            cameraObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshCameras()
            })
        }
    }

    var hostLink: PeerLink? { role == .guest ? links.first : nil }
    var connectedGuests: [PeerLink] { links.filter { $0.peer.state == .connected } }
    var peerName: String { role == .guest ? (links.first?.name ?? "") : "" }
    var canInviteMore: Bool { links.count < Self.maxGuests }

    // MARK: - Host

    func startHosting() {
        role = .host
        errorMessage = nil
        Task { @MainActor in
            guard await prepareHost() else { return }
            phase = .hosting
            inviteAnother()
        }
    }

    /// Permissions + capture pipeline. Safe to call twice.
    @MainActor private func prepareHost() async -> Bool {
        if host != nil { return true }
        var screenOK = Self.selfTest || CGPreflightScreenCaptureAccess()
        if !screenOK { screenOK = await ScreenAudioCapture.hasPermission() }
        guard screenOK else {
            CGRequestScreenCaptureAccess()   // adds Logic Collab to the list in System Settings
            errorMessage = "Turn on Logic Collab under Screen & System Audio Recording, then click Quit & Reopen (macOS only applies it after a restart). If it's already on, turn it off and on again."
            permissionHelp = .screenRecording
            return false
        }
        if !Self.selfTest { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        let pipeline = HostPipeline(format: settings.dawFormat) { [weak self] data in self?.broadcast(data) }
        dawQuality = settings.isAutoQuality ? AudioQualityController(start: settings.dawFormat) : nil
        updateFormatLabel(settings.dawFormat)
        pipeline.onStopped = { [weak self] error in
            DispatchQueue.main.async { if let error { self?.errorMessage = "Screen capture stopped: \(error.localizedDescription)" } }
        }
        host = pipeline
        mtc.start()
        startMeters()
        if settings.routeLogicThroughApp {
            if deviceCapture == nil { startRouting() } else { pipeline.useSCKAudio = false }
        }
        if !Self.selfTest { syncHotKey = GlobalHotKey.studioSync { [weak self] in self?.toggleStudioSync() } }
        return true
    }

    /// Creates a new guest slot with its own invite code (max 4 guests).
    @discardableResult
    func inviteAnother(roomGuestID: String? = nil, roomGuestName: String? = nil) -> PeerLink? {
        guard role == .host, let host, canInviteMore else { return nil }
        let used = Set(links.map(\.slot))
        let slot = (1...Self.maxGuests).first { !used.contains($0) } ?? links.count + 1
        let peer = PeerSession(role: .host, iceServers: settings.iceServers)
        peer.delegate = self
        peer.addScreenTrack(host.videoSource.track, maxBitrate: settings.startVideoBps)
        peer.addCameraSlot(track: cameraOn ? camera.track : nil)
        if !Self.selfTest { peer.addTalkbackMic() }
        let link = PeerLink(id: UUID().uuidString, slot: slot, peer: peer)
        link.roomGuestID = roomGuestID
        link.name = roomGuestName ?? ""
        links.append(link)
        refreshBroadcast()
        participants.append(Participant(id: link.id, slot: slot, name: link.name.isEmpty ? "Guest \(slot)" : link.name,
                                        viaRoom: roomGuestID != nil))
        rebuildMixer()
        Task { @MainActor in
            do {
                let code = try await peer.createInvite(name: myName)
                if let roomGuestID {
                    try await roomSignaling?.publish(.invite(to: roomGuestID, code: code))
                } else {
                    updateParticipant(link.id) { $0.inviteCode = code; $0.state = .waitingForResponse }
                }
            } catch {
                errorMessage = "Couldn't create an invite: \(error.localizedDescription)"
            }
        }
        return link
    }

    func submitResponse(_ text: String, for id: String) {
        guard let link = links.first(where: { $0.id == id }) else { return }
        Task { @MainActor in
            do {
                let name = try await link.peer.acceptResponse(text)
                link.name = name
                updateParticipant(id) { $0.name = name; $0.inviteCode = nil }
                rebuildMixer()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func removeParticipant(_ id: String) {
        guard let i = links.firstIndex(where: { $0.id == id }) else { return }
        let link = links.remove(at: i)
        if controllingID == id { revokeControl(reason: .hostDisabledControl) }
        link.live?.stop()
        link.peer.close()
        participants.removeAll { $0.id == id }
        remoteCameras[id] = nil
        remoteCameraOn[id] = nil
        refreshBroadcast()
        updateVoiceRelay()
        sendRoster()
        rebuildMixer()
    }

    private func broadcast(_ data: Data) {
        let (peers, monitor) = broadcastLock.withLock { (broadcastPeers, dawMonitor) }
        for p in peers { p.sendDAWAudio(data) }
        monitor?.receive(data)
    }

    /// Publishes the main-thread link state to the WebRTC/capture threads.
    private func refreshBroadcast() {
        let peers = connectedGuests.map(\.peer)
        var lives: [ObjectIdentifier: LiveInputReceiver] = [:]
        var slots: [ObjectIdentifier: Int] = [:]
        for l in links {
            slots[ObjectIdentifier(l.peer)] = l.slot
            if let live = l.live { lives[ObjectIdentifier(l.peer)] = live }
        }
        broadcastLock.withLock { broadcastPeers = peers; liveBySession = lives; slotBySession = slots }
    }

    // MARK: - Rooms

    func openRoom(named name: String) {
        let link = settings.roomLink(named: name)
        room = link
        let signaling = RoomSignaling(link: link)
        signaling.onMessage = { [weak self] msg in DispatchQueue.main.async { self?.handleRoom(msg) } }
        signaling.start()
        roomSignaling = signaling
        role = .host
        Task { @MainActor in
            guard await prepareHost() else { closeRoom(); return }
            phase = .hosting
        }
    }

    func closeRoom() {
        roomSignaling?.stop()
        roomSignaling = nil
        room = nil
    }

    func joinRoom(_ text: String) {
        guard let link = RoomLink.parse(text) else {
            errorMessage = "That isn't a room link. It looks like logiccollab://room/name?k=…"
            return
        }
        role = .guest
        errorMessage = nil
        room = link
        phase = .guestJoiningRoom(link.name)
        let signaling = RoomSignaling(link: link)
        signaling.onMessage = { [weak self] msg in DispatchQueue.main.async { self?.handleRoom(msg) } }
        signaling.start()
        roomSignaling = signaling
        myRoomID = UUID().uuidString
        // Knock until the host answers (they may open the room a bit later).
        helloTimer?.invalidate()
        helloTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.knock() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.knock() }
    }

    private func knock() {
        guard case .guestJoiningRoom = phase, let signaling = roomSignaling else { helloTimer?.invalidate(); return }
        let me = myRoomID, name = myName
        Task { try? await signaling.publish(.hello(from: me, name: name)) }
    }

    private func handleRoom(_ msg: RoomSignaling.Message) {
        switch msg {
        case let .hello(from, name) where role == .host:
            guard !links.contains(where: { $0.roomGuestID == from }) else { return }
            if inviteAnother(roomGuestID: from, roomGuestName: name) == nil {
                Task { try? await roomSignaling?.publish(.full(to: from)) }
            }
        case let .response(from, code) where role == .host:
            guard let link = links.first(where: { $0.roomGuestID == from }), link.peer.state == .waitingForResponse else { return }
            submitResponse(code, for: link.id)
        case let .invite(to, code) where role == .guest && to == myRoomID:
            guard case .guestJoiningRoom = phase else { return }
            helloTimer?.invalidate()
            submitInvite(code, viaRoom: true)
        case let .full(to) where role == .guest && to == myRoomID:
            helloTimer?.invalidate()
            errorMessage = "That room is full (\(Self.maxGuests) guests)."
            leave()
        default:
            break
        }
    }

    // MARK: - Guest

    func startJoining() {
        role = .guest
        errorMessage = nil
        phase = .guestPastingInvite
    }

    func submitInvite(_ text: String, viaRoom: Bool = false) {
        if !viaRoom { phase = .guestPreparing }
        errorMessage = nil
        Task { @MainActor in
            if !Self.selfTest { _ = await AVCaptureDevice.requestAccess(for: .audio) }
            let peer = PeerSession(role: .guest, iceServers: settings.iceServers)
            peer.delegate = self
            peer.addVideoReceiver()
            if !Self.selfTest { peer.addTalkbackMic() }
            let link = PeerLink(id: "host", slot: 0, peer: peer)
            links = [link]
            do {
                let (response, hostName) = try await peer.acceptInvite(text, name: myName)
                if cameraOn { peer.setCameraTrack(camera.track) }
                link.name = hostName
                participants = [Participant(id: "host", slot: 0, name: hostName)]
                if viaRoom {
                    try await roomSignaling?.publish(.response(from: myRoomID, code: response))
                } else {
                    phase = .guestWaitingToConnect(response: response)
                }
                startGuestAudio()
            } catch {
                peer.close()
                links = []
                phase = viaRoom ? .lobby : .guestPastingInvite
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startGuestAudio() {
        let player = DAWAudioPlayer()
        do { try player.start() } catch { errorMessage = "Audio output failed: \(error.localizedDescription)" }
        self.player = player
        let recorder = TakeRecorder(player: player)
        recorder.float32 = settings.takeFloat32
        if !Self.selfTest { try? recorder.startMonitoring() }
        self.recorder = recorder
        inputDevices = AudioDevices.inputs
        selectedInputDevice = AudioDevices.defaultDevice(input: true)
        inputChannelCount = max(1, recorder.inputChannelCount)
        applyChannels()
        rebuildMixer()
        startMeters()
    }

    // MARK: - Leave

    func leave() {
        if isRecordingTake { stopTake() }
        revokeControl(reason: .hostDisabledControl)
        helloTimer?.invalidate()
        closeRoom()
        for l in links { l.live?.stop(); l.peer.close() }
        links = []
        refreshBroadcast()
        participants = []
        meterTimer?.invalidate()
        if let host { Task { await host.stop() } }
        host = nil
        captureStarted = false
        player?.stop(); player = nil
        recorder?.stopMonitoring(); recorder = nil
        midiCapture?.stop(); midiCapture = nil
        voiceCapture?.stop(); voiceCapture = nil
        relayLock.withLock { relayPlayers.values.forEach { $0.stop() }; relayPlayers = [:] }
        remoteVideoTrack = nil
        remoteCameras = [:]
        remoteCameraOn = [:]
        if studioSync { studioSync = false }
        // Routing stays on: Logic keeps playing through the app after a session.
        syncHotKey = nil
        hostSyncInfo = nil
        if sendLiveInput { sendLiveInput = false }
        if sendMIDI { sendMIDI = false }
        myRouting = nil
        mixer = []
        phase = .lobby
        guestHasControl = false
        if routingActive { startMeters() }
    }

    private func updateParticipant(_ id: String, _ change: (inout Participant) -> Void) {
        guard let i = participants.firstIndex(where: { $0.id == id }) else { return }
        change(&participants[i])
    }

    private func link(for session: PeerSession) -> PeerLink? { links.first { $0.peer === session } }

    private func applyMic() {
        for l in links { l.peer.micEnabled = micOn && (!pushToTalk || pttHeld) }
    }

    private func applyInputDevice() {
        guard let id = selectedInputDevice, let recorder else { return }
        do {
            try recorder.setInputDevice(id)
            inputChannelCount = max(1, recorder.inputChannelCount)
            selectedChannels = selectedChannels.filter { $0 < inputChannelCount }
            if selectedChannels.isEmpty { selectedChannels = [0] }
        } catch { errorMessage = "Couldn't switch input: \(error.localizedDescription)" }
    }

    private func applyChannels() {
        recorder?.channelSelection = selectedChannels.sorted()
        if sendLiveInput { applyLiveInput() }
    }

    private func onConnected(_ link: PeerLink) {
        applyMic()
        link.peer.sendControl(.camera(on: cameraOn))
        if role == .host, studioSync {
            link.peer.sendControl(.syncMonitor(enabled: true, delayMs: syncDelayMs))
        }
        if role == .host {
            refreshBroadcast()
            updateParticipant(link.id) { $0.inviteCode = nil }
            sendRoster()
            updateVoiceRelay()
            rebuildMixer()
            if !captureStarted, let host {
                captureStarted = true
                let display = CGMainDisplayID()
                if !Self.selfTest { injector = InputInjector(targetRect: CGDisplayBounds(display)) }
                Task { @MainActor in
                    do {
                        if Self.selfTest { host.startSynthetic() } else { try await host.start(display: display) }
                    } catch {
                        captureStarted = false
                        errorMessage = "Couldn't start screen capture: \(error.localizedDescription)"
                    }
                }
            }
            let b = CGDisplayBounds(CGMainDisplayID())
            link.peer.sendControl(.streamInfo(width: Int(b.width), height: Int(b.height)))
        } else {
            phase = .guestInSession
        }
    }

    // MARK: - Meters & mixer

    private func startMeters() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        tickCount += 1
        if tickCount % 30 == 0 { sendAudioHealth() }   // every 2 s
        if routingActive { routingMeter = routingSignal }
        if role == .host {
            if let sender = logicSender { dawPeak = sender.peak } else if let host { dawPeak = host.audioSender.peak }
            mtcActive = mtc.isReceiving
            if studioSync { updateMonitorDelay() }
            if routingActive { routingMeter = routingSignal }
            if let m = dawMonitor { setPeak("daw-sync", max(m.stats.peakL, m.stats.peakR)) }
            for l in links {
                guard let live = l.live else { continue }
                if let d = live.lockIfReady(minDelay: l.delay.locked) {
                    l.delay.force(d)
                    updateParticipant(l.id) { $0.delayMs = Int((d * 1000).rounded()) }
                    sendRouting(l)
                }
                let dropped = live.droppedPackets
                updateParticipant(l.id) { if $0.dropped != dropped { $0.dropped = dropped } }
                setPeak("live-\(l.id)", live.monitor.stats.peakL)
            }
        } else if let player {
            let s = player.stats
            dawPeak = (s.peakL, s.peakR)
            bufferMs = s.bufferMs
            inputPeak = recorder?.peak ?? 0
            setPeak("daw", max(s.peakL, s.peakR))
            setPeak("self", inputPeak)
            let relays = relayLock.withLock { relayPlayers }
            for (slot, p) in relays { setPeak("relay-\(slot)", p.stats.peakL) }
        }
    }

    private func setPeak(_ id: String, _ v: Float) {
        guard let i = mixer.firstIndex(where: { $0.id == id }), abs(mixer[i].peak - v) > 0.01 else { return }
        mixer[i].peak = v
    }

    private func rebuildMixer() {
        var chans: [MixerChannel] = []
        func keep(_ id: String, _ label: String, _ vol: Double) {
            var c = mixer.first(where: { $0.id == id }) ?? MixerChannel(id: id, label: label, volume: vol)
            c.label = label
            chans.append(c)
        }
        if role == .guest {
            let hostName = links.first?.name.nilIfEmpty ?? "Host"
            keep("daw", "\(hostName)'s DAW", 1)
            keep("voice-host", "\(hostName)'s voice", 0.9)
            for r in roster where r.slot != 0 && r.name != myName {
                keep("relay-\(r.slot)", "\(r.name)'s voice", 0.9)
            }
            keep("self", "Me (instant)", 0.8)
        } else {
            if routingActive { keep("daw-sync", studioSync ? "Logic (in sync with guests)" : "Logic", 0.9) }
            for l in links {
                let n = l.name.nilIfEmpty ?? "Guest \(l.slot)"
                keep("voice-\(l.id)", "\(n)'s voice", 0.9)
                keep("live-\(l.id)", "\(n)'s instrument (live)", 0.8)
            }
        }
        mixer = chans
        applyMixer()
    }

    func setMixer(_ id: String, volume: Double? = nil, muted: Bool? = nil, solo: Bool? = nil) {
        guard let i = mixer.firstIndex(where: { $0.id == id }) else { return }
        if let volume { mixer[i].volume = volume }
        if let muted { mixer[i].muted = muted }
        if let solo { mixer[i].solo = solo }
        applyMixer()
    }

    /// Solo/mute logic like a console: any solo mutes every non-soloed channel.
    private func applyMixer() {
        let anySolo = mixer.contains { $0.solo }
        for c in mixer {
            let gain = (c.muted || (anySolo && !c.solo)) ? 0 : c.volume
            if c.id == "daw" { player?.volume = Float(gain) }
            else if c.id == "daw-sync" { dawMonitor?.volume = Float(gain) }
            else if c.id == "self" { recorder?.monitorVolume = Float(gain) }
            else if c.id == "voice-host" { links.first?.peer.setVoiceVolume(gain) }
            else if c.id.hasPrefix("voice-") { links.first { "voice-\($0.id)" == c.id }?.peer.setVoiceVolume(gain) }
            else if c.id.hasPrefix("live-") { links.first { "live-\($0.id)" == c.id }?.live?.monitor.volume = Float(gain) }
            else if c.id.hasPrefix("relay-"), let slot = Int(c.id.dropFirst(6)) {
                relayLock.withLock { relayPlayers[slot]?.volume = Float(gain) }
            }
        }
    }

    private func mixerGain(_ id: String) -> Float {
        guard let c = mixer.first(where: { $0.id == id }) else { return 0.9 }
        let anySolo = mixer.contains { $0.solo }
        return Float((c.muted || (anySolo && !c.solo)) ? 0 : c.volume)
    }

    // MARK: - Remote control

    /// Guest: request / release. Host: give to a guest / take back.
    func toggleControl(for id: String? = nil) {
        switch role {
        case .guest:
            links.first?.peer.sendControl(guestHasControl ? .releaseControl : .requestControl)
            if guestHasControl { guestHasControl = false }
        case .host:
            if let id, controllingID != id { grantControl(to: id) }
            else { revokeControl(reason: .hostDisabledControl) }
        }
    }

    func sendInput(_ event: InputEvent) {
        guard role == .guest, guestHasControl else { return }
        links.first?.peer.sendControl(.input(event))
    }

    private func grantControl(to id: String) {
        guard let link = links.first(where: { $0.id == id }) else { return }
        guard Self.selfTest || AccessibilityPermission.isGranted else {
            AccessibilityPermission.request()
            errorMessage = "Turn on Logic Collab under Accessibility so your guest can control this Mac, then try again. If it's already on, turn it off and on again."
            permissionHelp = .accessibility
            return
        }
        if controllingID != nil { revokeControl(reason: .hostDisabledControl) }
        if settings.hostOverride && !Self.selfTest { _ = overrideMonitor.start() }
        controllingID = id
        for i in participants.indices { participants[i].controlling = participants[i].id == id }
        link.peer.sendControl(.grantControl)
    }

    private func revokeControl(reason: RevokeReason) {
        guard role == .host, let id = controllingID else { return }
        controllingID = nil
        overrideMonitor.stop()
        injector?.handle(.flagsChanged(modifiers: []))  // never leave Cmd/Shift stuck down
        for i in participants.indices { participants[i].controlling = false }
        links.first { $0.id == id }?.peer.sendControl(.revokeControl(reason: reason))
    }

    // MARK: - Automatic quality (audio first)

    /// Receivers tell senders how much audio went missing, every 2 s.
    private func sendAudioHealth() {
        func loss(_ stats: DAWAudioPlayer.Stats, _ link: PeerLink) -> Double? {
            let missed = stats.lostPackets + stats.latePackets
            defer { link.lastHealth = (stats.receivedPackets, missed) }
            guard let prev = link.lastHealth else { return nil }
            let dm = max(0, missed - prev.missed), dr = max(0, stats.receivedPackets - prev.received)
            return dm + dr > 0 ? Double(dm) / Double(dm + dr) * 100 : nil
        }
        if role == .guest, let link = links.first, link.peer.state == .connected, let player {
            if let l = loss(player.stats, link) { link.peer.sendControl(.audioHealth(stream: "daw", lossPercent: l)) }
        } else if role == .host {
            for l in connectedGuests {
                guard let live = l.live, let v = loss(live.logicFeed.stats, l) else { continue }
                l.peer.sendControl(.audioHealth(stream: "live", lossPercent: v))
            }
        }
    }

    private func receiveAudioHealth(stream: String, loss: Double, from link: PeerLink) {
        let now = HostClock.now
        if role == .host && stream == "daw" {
            link.reportedLoss = loss
            // Audio first: squeeze this guest's screen share while their audio drops out.
            let maxBps = Int(settings.videoMbps * 1_000_000)
            if link.videoBps == 0 { link.videoBps = settings.startVideoBps }
            if loss > 1.0 {
                link.videoBps = max(500_000, Int(Double(link.videoBps) * 0.6))
                link.peer.setVideoMaxBitrate(link.videoBps)
                link.cleanReports = 0
            } else if loss < 0.2 {
                link.cleanReports += 1
                if link.cleanReports >= 5, link.videoBps < maxBps {   // 10 s clean: give video some back
                    link.videoBps = min(maxBps, Int(Double(link.videoBps) * 1.25))
                    link.peer.setVideoMaxBitrate(link.videoBps)
                    link.cleanReports = 0
                }
            }
            // One Logic stream goes to everyone: follow the worst guest.
            let worst = connectedGuests.map(\.reportedLoss).max() ?? loss
            if var q = dawQuality {
                let change = q.report(lossPercent: worst, now: now)
                dawQuality = q   // keep the clean-time count even when nothing changes
                if let f = change {
                    (logicSender ?? host?.audioSender)?.format = f
                    updateFormatLabel(f)
                }
            }
        } else if role == .guest && stream == "live" {
            if var q = liveQuality {
                let change = q.report(lossPercent: loss, now: now)
                liveQuality = q
                if let f = change {
                    liveSender?.format = f
                    updateFormatLabel(f)
                }
            }
        }
    }

    private func updateFormatLabel(_ f: AudioPacket.Format) {
        audioFormatLabel = f.label + (settings.isAutoQuality ? " (auto)" : "")
    }

    // MARK: - Camera

    private func applyCamera() {
        if cameraOn {
            Task { @MainActor in
                if Self.selfTest {
                    let cam = testCamera ?? ScreenVideoSource(factory: PeerSession.factory, trackID: "camera")
                    testCamera = cam
                    startTestFrames(cam, width: 640, height: 480)
                    localCameraTrack = cam.track
                    for l in links { l.peer.setCameraTrack(cam.track); l.peer.sendControl(.camera(on: true)) }
                    return
                }
                guard await AVCaptureDevice.requestAccess(for: .video) else {
                    errorMessage = "Turn on Logic Collab under Camera in Privacy & Security."
                    permissionHelp = .camera
                    cameraOn = false
                    return
                }
                do {
                    try await camera.start(device: chosenCamera)
                    localCameraTrack = camera.track
                    for l in links { l.peer.setCameraTrack(camera.track); l.peer.sendControl(.camera(on: true)) }
                } catch {
                    errorMessage = "Couldn't start the camera: \(error.localizedDescription)"
                    cameraOn = false
                }
            }
        } else {
            if !Self.selfTest { camera.stop() }
            localCameraTrack = nil
            for l in links { l.peer.setCameraTrack(nil); l.peer.sendControl(.camera(on: false)) }
        }
    }

    func refreshCameras() {
        cameraDevices = CameraCapture.devices.map { CameraChoice(id: $0.uniqueID, name: $0.localizedName) }
        if !cameraDevices.contains(where: { $0.id == selectedCameraID }) {
            selectedCameraID = AVCaptureDevice.default(for: .video)?.uniqueID ?? cameraDevices.first?.id ?? ""
        }
    }

    private var chosenCamera: AVCaptureDevice? {
        CameraCapture.devices.first { $0.uniqueID == selectedCameraID }
    }

    /// Pick a camera; if it's on, switch live (no reconnect for anyone).
    func selectCamera(_ id: String) {
        guard id != selectedCameraID || !camera.isRunning else { return }
        selectedCameraID = id
        settings.cameraID = id
        guard cameraOn, let device = chosenCamera else { return }
        Task { @MainActor in
            do { try await camera.switchTo(device) } catch {
                errorMessage = "Couldn't switch to \(device.localizedName): \(error.localizedDescription)"
            }
        }
    }

    var selectedCameraName: String { cameraDevices.first { $0.id == selectedCameraID }?.name ?? "Camera" }

    /// Name shown under a remote camera tile.
    func cameraName(for id: String) -> String {
        links.first { $0.id == id }?.name.nilIfEmpty ?? (role == .guest ? "Host" : "Guest")
    }

    // MARK: - Studio sync

    /// Near-live monitoring delay when studio sync is off (adapts upward if needed).
    static let liveMonitorDelay = 0.03

    /// Is Logic's output coming through the app (Logic ▸ Output Device = BlackHole 2ch)?
    var routingActive: Bool { deviceCapture != nil }

    /// One-time setup: Logic plays into BlackHole 2ch; the app streams it to guests
    /// and plays it in your headphones, near-live (sync off) or delayed to match the
    /// guests (sync on). After this, studio sync is an instant switch.
    func enableRouting() {
        settings.routeLogicThroughApp = true
        startRouting()
        showSyncSetup = false
    }

    func disableRouting() {
        if studioSync { studioSync = false }
        settings.routeLogicThroughApp = false
        stopRouting()
    }

    /// Logic -> BlackHole 2ch -> this app. Runs whenever routing is on (in a
    /// session or not), so Logic is never silent while the app is open; when
    /// hosting, the same audio also streams to guests.
    func startRouting() {
        guard deviceCapture == nil else { return }
        if Self.selfTest {
            guard role == .host else { return }
            deviceCapture = DeviceAudioCapture()   // not started: no BlackHole read in self-test
            let monitor = DAWAudioPlayer()
            monitor.initialLatency = Self.liveMonitorDelay
            try? monitor.start()
            monitor.volume = 0
            broadcastLock.withLock { dawMonitor = monitor }
            routingReady = true
            rebuildMixer()
            return
        }
        guard AudioDevices.inputs.contains(where: { $0.name.contains("BlackHole 2ch") }) else {
            errorMessage = "Routing needs BlackHole 2ch (free): brew install --cask blackhole-2ch"
            return
        }
        let sender = DAWAudioSender()
        sender.format = settings.dawFormat
        sender.send = { [weak self] data in self?.broadcast(data) }
        let cap = DeviceAudioCapture()
        cap.onBuffer = { [weak sender] buf, t in sender?.push(buf, hostTime: t) }
        do { try cap.start(deviceNameContains: "BlackHole 2ch") } catch {
            errorMessage = "Couldn't read BlackHole 2ch: \(error.localizedDescription)"
            return
        }
        logicSender = sender
        host?.useSCKAudio = false
        host?.audioSender.reset()
        deviceCapture = cap
        let monitor = DAWAudioPlayer()
        monitor.initialLatency = Self.liveMonitorDelay
        try? monitor.start()
        applyLogicOutput(to: monitor)
        monitor.volume = mixerGain("daw-sync")
        broadcastLock.withLock { dawMonitor = monitor }
        routingReady = true
        // Guests live on BlackHole 2ch must move to 16ch (2ch now carries Logic).
        for l in links where l.live?.deviceName.contains("2ch") == true { startLive(for: l, channels: l.live?.channels ?? 2) }
        rebuildMixer()
        if meterTimer == nil { startMeters() }
    }

    private func stopRouting() {
        deviceCapture?.stop()
        deviceCapture = nil
        logicSender = nil
        host?.useSCKAudio = true
        host?.audioSender.reset()
        let m = broadcastLock.withLock { () -> DAWAudioPlayer? in let m = dawMonitor; dawMonitor = nil; return m }
        m?.stop()
        routingReady = false
        rebuildMixer()
    }

    /// Where you hear Logic while it's routed through the app.
    var logicOutputChoices: [String] { AudioDevices.outputs.map(\.name).filter { !$0.localizedCaseInsensitiveContains("BlackHole") } }

    func setLogicOutput(_ name: String) {
        settings.logicOutputName = name
        if let m = broadcastLock.withLock({ dawMonitor }) { applyLogicOutput(to: m) }
    }

    private func applyLogicOutput(to monitor: DAWAudioPlayer) {
        let name = settings.logicOutputName
        let id = name.isEmpty ? AudioDevices.defaultDevice(input: false)
                              : AudioDevices.outputs.first { $0.name == name }?.id
        if let id { try? monitor.setOutputDevice(id) }
    }

    var logicOutputLabel: String {
        settings.logicOutputName.isEmpty ? "your Mac's sound output" : settings.logicOutputName
    }

    /// The switch. Instant once routing is set up; otherwise opens the setup sheet.
    func toggleStudioSync() {
        guard role == .host, phase == .hosting else { return }
        if !routingActive {
            showSyncSetup = true
            return
        }
        studioSync.toggle()
    }

    private func applyStudioSync() {
        guard role == .host else { return }
        if studioSync && !routingActive {
            studioSync = false
            showSyncSetup = true
            return
        }
        if studioSync {
            monitorDelay = nil
            updateMonitorDelay()
        } else {
            // Back to near-live in one jump.
            dawMonitor?.setDelay(Self.liveMonitorDelay, fixed: false)
            for l in links { l.live?.monitor.setDelay(0.08, fixed: false) }
            monitorDelay = nil
            syncDelayMs = nil
        }
        syncFlash = Date()
        // Audible confirmation: the host is usually looking at Logic, not at us.
        NSSound(named: studioSync ? "Tink" : "Pop")?.play()
        for l in connectedGuests { l.peer.sendControl(.syncMonitor(enabled: studioSync, delayMs: syncDelayMs)) }
    }

    /// Everyone in the host's ears plays at one delay: the slowest guest's.
    private func updateMonitorDelay() {
        let locked = links.compactMap { $0.live?.lockedDelay }
        let target = DelayLock.round(max(locked.max() ?? 0.35, 0.15))
        guard target != monitorDelay else { return }
        monitorDelay = target
        dawMonitor?.setFixedDelay(target)
        for l in links { l.live?.monitor.setFixedDelay(target) }
        syncDelayMs = Int((target * 1000).rounded())
        for l in connectedGuests { l.peer.sendControl(.syncMonitor(enabled: true, delayMs: syncDelayMs)) }
    }

    /// Setup sheet meter: is Logic playing into BlackHole 2ch right now?
    var routingSignal: Float { deviceCapture?.peak ?? 0 }
    var routingHasSignalRecently: Bool {
        guard let c = deviceCapture else { return false }
        return HostClock.now - c.lastSignalAt < 3
    }

    // MARK: - Live input (guest -> host's DAW)

    private func applyLiveInput() {
        guard role == .guest, let peer = links.first?.peer else { return }
        if sendLiveInput {
            let sender = DAWAudioSender()
            if settings.isAutoQuality {
                if liveQuality == nil { liveQuality = AudioQualityController(start: settings.dawFormat) }
                sender.format = liveQuality!.current
            } else {
                sender.format = settings.dawFormat
            }
            updateFormatLabel(sender.format)
            sender.send = { [weak peer] data in peer?.sendGuestAudio(data) }
            liveSender = sender
            recorder?.liveSender = sender
        } else {
            recorder?.liveSender = nil
            liveSender = nil
            myRouting = nil
        }
        peer.sendControl(.liveInput(enabled: sendLiveInput, channels: min(selectedChannels.count, 4)))
    }

    private func startLive(for link: PeerLink, channels: Int) {
        link.live?.stop()
        virtualDeviceInstalled = LiveInputReceiver.virtualDeviceInstalled
        guard let r = LiveInputReceiver(slot: link.slot, channels: channels, allowTwoChannel: !routingActive) else {
            errorMessage = "\(link.name) is sending live audio, but no suitable BlackHole device was found. Install BlackHole 16ch (free): brew install --cask blackhole-16ch"
            return
        }
        r.monitor.volume = mixerGain("live-\(link.id)")
        if studioSync, let d = monitorDelay { r.monitor.setFixedDelay(d) }
        link.live = r
        refreshBroadcast()
        updateParticipant(link.id) {
            $0.liveActive = true; $0.liveDevice = r.deviceName; $0.liveInputs = r.inputLabel; $0.delayMs = nil
        }
        sendRouting(link)
    }

    private func stopLive(for link: PeerLink) {
        link.live?.stop()
        link.live = nil
        refreshBroadcast()
        updateParticipant(link.id) { $0.liveActive = false; $0.delayMs = nil }
    }

    func relockDelay(for id: String) {
        guard let link = links.first(where: { $0.id == id }) else { return }
        link.delay.reset()
        link.live?.relock()
        updateParticipant(id) { $0.delayMs = nil }
    }

    private func sendRouting(_ link: PeerLink) {
        guard let live = link.live else { return }
        link.peer.sendControl(.liveRouting(device: live.deviceName, firstInput: live.firstChannel + 1,
                                           channels: live.channels, delayMs: link.delay.locked.map { Int($0 * 1000) }))
    }

    // MARK: - MIDI

    private func applyMIDI() {
        guard role == .guest else { return }
        if sendMIDI {
            let cap = MIDIInputCapture()
            cap.onMessage = { [weak self] bytes, t in
                guard let self else { return }
                let heard = self.player?.hostTime(forGuestTime: t)
                DispatchQueue.main.async { self.links.first?.peer.sendControl(.midi(bytes: bytes, hostTime: heard)) }
            }
            cap.start()
            midiCapture = cap
            midiSources = cap.sourceNames
        } else {
            midiCapture?.stop()
            midiCapture = nil
        }
    }

    private func handleMIDI(_ bytes: [UInt8], hostTime: Double?, from link: PeerLink) {
        if link.midiOut == nil {
            let name = "Logic Collab – \(link.name.nilIfEmpty ?? "Guest \(link.slot)")"
            link.midiOut = MIDIVirtualSource(name: name)
            updateParticipant(link.id) { $0.midiActive = true; $0.midiPort = name }
        }
        var at: Double? = nil
        if let hostTime {
            if link.delay.locked == nil {
                link.delay.observe(lateness: HostClock.now - hostTime)
                if let d = link.delay.locked {
                    updateParticipant(link.id) { $0.delayMs = Int((d * 1000).rounded()) }
                }
            }
            if let d = link.delay.locked { at = hostTime + d }
        }
        link.midiOut?.send(bytes, at: at)
    }

    // MARK: - Voice relay (3+ people)

    private func updateVoiceRelay() {
        guard role == .host else { return }
        let relay = connectedGuests.count >= 2
        for l in connectedGuests { l.peer.sendControl(.voiceRelay(enabled: relay)) }
    }

    private func sendRoster() {
        guard role == .host else { return }
        var entries = [RosterEntry(slot: 0, name: myName)]
        entries += connectedGuests.map { RosterEntry(slot: $0.slot, name: $0.name.nilIfEmpty ?? "Guest \($0.slot)") }
        for l in connectedGuests { l.peer.sendControl(.roster(entries)) }
    }

    private func setVoiceRelay(_ on: Bool) {
        voiceRelayOn = on
        if Self.selfTest { return }
        if on, voiceCapture == nil, let peer = links.first?.peer {
            let cap = VoiceCapture { [weak peer] data in peer?.sendVoice(data) }
            try? cap.start()
            voiceCapture = cap
        } else if !on {
            voiceCapture?.stop()
            voiceCapture = nil
        }
    }

    /// WebRTC thread.
    private func receiveVoice(_ data: Data, from session: PeerSession) {
        if role == .host {
            // Forward to every other guest, tagged with the speaker's slot.
            let (all, slot) = broadcastLock.withLock { (broadcastPeers, slotBySession[ObjectIdentifier(session)]) }
            guard let slot else { return }
            var tagged = Data([UInt8(slot)])
            tagged.append(data)
            for p in all where p !== session { p.sendVoice(tagged) }
        } else {
            guard let slot = data.first else { return }
            let packet = data.dropFirst()
            let p: DAWAudioPlayer = relayLock.withLock {
                if let existing = relayPlayers[Int(slot)] { return existing }
                let np = DAWAudioPlayer()
                np.initialLatency = 0.08
                try? np.start()
                relayPlayers[Int(slot)] = np
                return np
            }
            p.receive(Data(packet))
            DispatchQueue.main.async { p.volume = self.mixerGain("relay-\(slot)") }
        }
    }

    // MARK: - Takes

    func toggleTake() { isRecordingTake ? stopTake() : startTake() }

    func startTake() {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        for l in links where l.peer.state == .connected { l.peer.sendControl(.takeStart(id: id)) }
        beginTake(id: id)
    }

    func stopTake() {
        guard let id = currentTakeID else { return }
        for l in links where l.peer.state == .connected { l.peer.sendControl(.takeStop(id: id)) }
        endTake(id: id)
    }

    private func beginTake(id: String) {
        guard !isRecordingTake else { return }
        currentTakeID = id
        isRecordingTake = true
        guard role == .guest, recorder != nil || Self.selfTest else { return }
        transfers.insert(TransferItem(id: id, kind: .take, name: "Take \(id)", incoming: false,
                                      peerName: peerName, status: .recording), at: 0)
        let folder = IncomingTransfer.folder("My Takes")
        if Self.selfTest { takeStartedAt = HostClock.now; return }
        guard let recorder else { return }
        recorder.float32 = settings.takeFloat32
        do {
            try recorder.start(to: folder.appendingPathComponent("take-\(id).wav"))
        } catch {
            updateTransfer(id) { $0.status = .failed("Couldn't record: \(error.localizedDescription)") }
        }
    }

    private func endTake(id: String) {
        guard isRecordingTake, currentTakeID == id else { return }
        isRecordingTake = false
        currentTakeID = nil
        guard role == .guest, let link = links.first else { return }
        do {
            let r: TakeRecorder.Result
            if Self.selfTest { r = try selfTestTakeFile(id: id) } else {
                guard let recorder, let rr = try recorder.stop() else { return }
                r = rr
            }
            let bytes = (try? FileManager.default.attributesOfItem(atPath: r.url.path)[.size] as? Int) ?? 0
            let meta = TakeMetadata(id: id, byteCount: bytes, sampleRate: r.sampleRate, channels: r.channels,
                                    frameCount: r.frameCount, hostTimeAtFirstSample: r.hostTimeAtFirstSample,
                                    guestName: myName)
            updateTransfer(id) { $0.url = r.url; $0.name = r.url.lastPathComponent; $0.status = .transferring(0) }
            enqueue(.take(meta, r.url), to: link)
        } catch {
            updateTransfer(id) { $0.status = .failed(error.localizedDescription) }
        }
    }

    // MARK: - Files (drag & drop)

    /// Sends files/folders: host -> every connected guest, guest -> host.
    func sendFiles(_ urls: [URL]) {
        let targets = role == .host ? connectedGuests : links.filter { $0.peer.state == .connected }
        guard !targets.isEmpty else { errorMessage = "Connect to someone first."; return }
        for url in urls {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            let source: URL
            do { source = isDir.boolValue ? try zipFolderForSending(url) : url } catch {
                errorMessage = "Couldn't package \(url.lastPathComponent): \(error.localizedDescription)"
                continue
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int) ?? 0
            for t in targets {
                let offer = FileOffer(id: String(UUID().uuidString.prefix(8)), name: url.lastPathComponent, byteCount: size,
                                      isZippedFolder: isDir.boolValue, from: myName)
                transfers.insert(TransferItem(id: offer.id, kind: .file, name: url.lastPathComponent, incoming: false,
                                              peerName: t.name, status: .transferring(0), url: url), at: 0)
                enqueue(.file(offer, source), to: t)
            }
        }
    }

    private func enqueue(_ item: Outgoing, to link: PeerLink) {
        link.outgoing.append(item)
        pump(link)
    }

    private func pump(_ link: PeerLink) {
        guard !link.sending, !link.outgoing.isEmpty else { return }
        link.sending = true
        let item = link.outgoing.removeFirst()
        let (id, url): (String, URL)
        switch item {
        case let .take(meta, u): id = meta.id; url = u; link.peer.sendControl(.takeOffer(meta))
        case let .file(offer, u): id = offer.id; url = u; link.peer.sendControl(.fileOffer(offer))
        }
        Task { @MainActor in
            do {
                try await link.peer.sendFile(url) { p in
                    DispatchQueue.main.async { self.updateTransfer(id) { $0.status = .transferring(p) } }
                }
                updateTransfer(id) { if case .transferring = $0.status { $0.status = .transferring(1); $0.detail = "Sent, waiting for confirmation…" } }
            } catch {
                updateTransfer(id) { $0.status = .failed("Transfer failed: \(error.localizedDescription)") }
            }
            link.sending = false
            pump(link)
        }
    }

    private func beginIncoming(_ meta: IncomingTransfer.Meta, from link: PeerLink) {
        let (id, name, kind): (String, String, TransferItem.Kind)
        switch meta {
        case .take(let t): (id, name, kind) = (t.id, "Take from \(t.guestName)", .take)
        case .file(let f): (id, name, kind) = (f.id, f.name, .file)
        }
        // Incoming items are keyed per sender: every guest's take shares the take id.
        let key = incomingKey(id, link)
        do {
            let url = try link.incoming.begin(meta)
            transfers.removeAll { $0.id == key }
            transfers.insert(TransferItem(id: key, kind: kind, name: name, incoming: true, peerName: link.name,
                                          status: .transferring(0), url: url), at: 0)
            if link.incoming.isComplete { finishIncoming(link) }
        } catch {
            errorMessage = "Couldn't save \(name): \(error.localizedDescription)"
        }
    }

    private func receiveChunk(_ data: Data, from link: PeerLink) {
        guard let p = link.incoming.append(data), let id = link.incoming.id else { return }
        updateTransfer(incomingKey(id, link), incoming: true) { $0.status = .transferring(p) }
        if link.incoming.isComplete { finishIncoming(link) }
    }

    private func finishIncoming(_ link: PeerLink) {
        guard let f = link.incoming.finish(mtc: role == .host ? mtc : nil, syncOffsetMs: settings.syncOffsetMs) else { return }
        updateTransfer(incomingKey(f.id, link), incoming: true) {
            $0.url = f.url; $0.name = f.url.lastPathComponent; $0.status = .done(placed: f.placed); $0.detail = f.detail
        }
        link.peer.sendControl(f.kind == .take ? .takeReceived(id: f.id, savedAs: f.url.lastPathComponent) : .fileReceived(id: f.id))
    }

    private func incomingKey(_ id: String, _ link: PeerLink) -> String { "\(link.id)|\(id)" }

    private func updateTransfer(_ id: String, incoming: Bool? = nil, _ change: (inout TransferItem) -> Void) {
        guard let i = transfers.firstIndex(where: { $0.id == id && (incoming == nil || $0.incoming == incoming) }) else { return }
        change(&transfers[i])
    }

    // MARK: - Incoming control

    private func handleControl(_ msg: ControlMessage, from link: PeerLink) {
        let isHost = role == .host
        switch msg {
        // control handoff
        case .requestControl where isHost:
            if autoAcceptControl { grantControl(to: link.id) }
            else { errorMessage = "\(link.name) asked for control. Use “Give control” next to their name." }
        case .releaseControl where isHost:
            if controllingID == link.id { revokeControl(reason: .hostDisabledControl) }
        case .grantControl where !isHost:
            guestHasControl = true
        case .revokeControl where !isHost:
            guestHasControl = false
        case .input(let event) where isHost && controllingID == link.id:
            selfTestInputsReceived += 1
            injector?.handle(event)
        case let .streamInfo(w, h):
            remoteScreenSize = CGSize(width: w, height: h)

        // live input / MIDI
        case let .liveInput(enabled, channels) where isHost:
            enabled ? startLive(for: link, channels: max(1, channels)) : stopLive(for: link)
        case let .liveRouting(device, first, channels, delayMs) where !isHost:
            let inputs = channels == 1 ? "input \(first)" : "inputs \(first)–\(first + channels - 1)"
            myRouting = "You arrive on \(device) \(inputs) in \(peerName)'s DAW" + (delayMs.map { ", \($0) ms behind (they correct it)" } ?? "")
        case let .midi(bytes, hostTime) where isHost:
            handleMIDI(bytes, hostTime: hostTime, from: link)

        // people
        case .roster(let entries) where !isHost:
            roster = entries
            rebuildMixer()
        case .voiceRelay(let on) where !isHost:
            setVoiceRelay(on)
        case let .audioHealth(stream, loss):
            receiveAudioHealth(stream: stream, loss: loss, from: link)
        case .camera(let on):
            remoteCameraOn[link.id] = on
        case let .syncMonitor(enabled, delayMs) where !isHost:
            hostSyncInfo = enabled
                ? "\(peerName) is in studio sync: they hear you and the music together, \(delayMs.map { "\($0) ms" } ?? "a moment") after you play. Play to what you hear."
                : nil

        // takes
        case .takeStart(let id):
            if isHost {
                // A guest started a take: tell the other guests too.
                for l in connectedGuests where l !== link { l.peer.sendControl(.takeStart(id: id)) }
                currentTakeID = id; isRecordingTake = true
            } else { beginTake(id: id) }
        case .takeStop(let id):
            if isHost {
                for l in connectedGuests where l !== link { l.peer.sendControl(.takeStop(id: id)) }
                if currentTakeID == id { isRecordingTake = false; currentTakeID = nil }
            } else { endTake(id: id) }
        case .takeOffer(let meta) where isHost:
            beginIncoming(.take(meta), from: link)
        case let .takeReceived(id, savedAs):
            updateTransfer(id, incoming: false) { $0.status = .done(placed: true); $0.detail = "\(link.name) saved it as “\(savedAs)”" }
        case let .takeFailed(id, reason):
            updateTransfer(id) { $0.status = .failed(reason) }

        // files
        case .fileOffer(let offer):
            beginIncoming(.file(offer), from: link)
        case .fileReceived(let id):
            updateTransfer(id, incoming: false) { $0.status = .done(placed: true); $0.detail = "Delivered to \(link.name)" }

        default:
            break
        }
    }
}

// MARK: - PeerSessionDelegate

extension SessionViewModel: PeerSessionDelegate {
    func peerSession(_ session: PeerSession, didChangeState state: PeerSession.State) {
        guard let link = link(for: session) else { return }
        updateParticipant(link.id) { $0.state = state }
        switch state {
        case .connected:
            onConnected(link)
        case .failed:
            errorMessage = "Connection to \(link.name.nilIfEmpty ?? "your collaborator") failed. On campus/office Wi-Fi, a VPN or a phone hotspot? Add a TURN server in Settings and try again."
            fallthrough
        case .disconnected:
            if role == .host {
                if controllingID == link.id { revokeControl(reason: .hostDisabledControl) }
                stopLive(for: link)
                refreshBroadcast()
                updateVoiceRelay()
                sendRoster()
            }
        default:
            break
        }
    }

    func peerSession(_ session: PeerSession, didReceiveRemoteVideo track: RTCVideoTrack) {
        if role == .guest { remoteVideoTrack = track }
    }

    func peerSession(_ session: PeerSession, didReceiveRemoteCamera track: RTCVideoTrack) {
        guard let link = link(for: session) else { return }
        remoteCameras[link.id] = track
    }

    func peerSession(_ session: PeerSession, didReceiveRemoteAudio track: RTCAudioTrack) {
        applyMixer()
    }

    func peerSession(_ session: PeerSession, didReceiveControl message: ControlMessage) {
        guard let link = link(for: session) else { return }
        handleControl(message, from: link)
    }

    func peerSession(_ session: PeerSession, didReceiveDAWAudio data: Data) {
        player?.receive(data)  // WebRTC thread; thread-safe
    }

    func peerSession(_ session: PeerSession, didReceiveGuestAudio data: Data) {
        // WebRTC thread.
        let live = broadcastLock.withLock { liveBySession[ObjectIdentifier(session)] }
        live?.receive(data)
    }

    func peerSession(_ session: PeerSession, didReceiveVoice data: Data) {
        receiveVoice(data, from: session)
    }

    func peerSession(_ session: PeerSession, didReceiveFileChunk data: Data) {
        guard let link = link(for: session) else { return }
        receiveChunk(data, from: link)
    }

    func peerSession(_ session: PeerSession, didUpdateLinkStats stats: PeerSession.LinkStats) {
        guard let link = link(for: session) else { return }
        // Audio we receive from this person: guest side = host's DAW stream,
        // host side = that guest's live input (if they're sending it).
        var audioLoss = 0.0
        let counters: DAWAudioPlayer.Stats? = role == .guest ? player?.stats : link.live?.logicFeed.stats
        if let c = counters {
            let missed = c.lostPackets + c.latePackets
            if let prev = link.lastAudio {
                let dm = max(0, missed - prev.missed), dr = max(0, c.receivedPackets - prev.received)
                if dm + dr > 0 { audioLoss = Double(dm) / Double(dm + dr) * 100 }
            }
            link.lastAudio = (c.receivedPackets, missed)
        }
        let q = ConnectionQuality(rttMs: stats.rttMs, videoLossPercent: stats.videoLossPercent,
                                  audioLossPercent: audioLoss, relayed: stats.relayed)
        updateParticipant(link.id) { $0.quality = q }
    }

    /// Worst connection right now (for the control-bar light).
    var worstQuality: ConnectionQuality? {
        participants.filter { $0.state == .connected }.compactMap(\.quality).max { $0.level < $1.level }
    }

    func peerSession(_ session: PeerSession, didUpdateRTT ms: Double) {
        guard let link = link(for: session) else { return }
        updateParticipant(link.id) { $0.rttMs = ms }
    }
}

// MARK: - Self-test helpers

extension SessionViewModel {
    /// Pushes moving test frames into a video source (stands in for a camera).
    fileprivate func startTestFrames(_ source: ScreenVideoSource, width: Int, height: Int) {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let buffer = pb else { return }
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        var i: Int64 = 0
        t.schedule(deadline: .now(), repeating: .milliseconds(33))
        t.setEventHandler { source.push(buffer, timestamp: CMTime(value: i, timescale: 30)); i += 1 }
        t.resume()
        testTimers.append(t)
    }

    /// A 1-second, -40 dBFS test take written where a real take would go.
    fileprivate func selfTestTakeFile(id: String) throws -> TakeRecorder.Result {
        let url = IncomingTransfer.folder("My Takes").appendingPathComponent("take-\(id).wav")
        let w = try WAVWriter(url: url, sampleRate: 48_000, channels: 1, float32: settings.takeFloat32)
        try w.write(interleaved: (0..<48_000).map { Float(sin(Double($0) * 0.0577)) * 0.01 })
        try w.finish()
        let heard = takeStartedAt.flatMap { player?.hostTime(forGuestTime: $0) }
        return TakeRecorder.Result(url: url, sampleRate: 48_000, channels: 1, frameCount: 48_000, hostTimeAtFirstSample: heard)
    }

    /// Guest: stream a quiet test tone as "live input" for `seconds`.
    func selfTestStreamLiveInput(seconds: Double) {
        guard let sender = liveSender else { return }
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        let end = HostClock.now + seconds
        var phase = 0.0
        t.schedule(deadline: .now(), repeating: .milliseconds(10))
        t.setEventHandler { [weak self] in
            guard let self, HostClock.now < end, let heard = self.player?.hostTime(forGuestTime: HostClock.now) else { return }
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 480)!
            buf.frameLength = 480
            for f in 0..<480 {
                let v = Float(sin(phase)) * 0.01; phase += 0.0577
                buf.floatChannelData![0][f] = v; buf.floatChannelData![1][f] = v
            }
            sender.push(buf, hostTime: heard)
        }
        t.resume()
        testTimers.append(t)
    }

    /// Guest: send MIDI as if played on a controller now.
    func selfTestSendMIDI(_ bytes: [UInt8]) {
        let heard = player?.hostTime(forGuestTime: HostClock.now)
        links.first?.peer.sendControl(.midi(bytes: bytes, hostTime: heard))
    }

    /// Guest: send a talkback voice packet for relay.
    func selfTestSendVoice() {
        let p = AudioPacket(sequence: 0, hostSampleTime: Int64(HostClock.now * 48_000), sampleRate: 48_000, channels: 1,
                            format: .pcm16, samples: [Float](repeating: 0.01, count: 480))
        links.first?.peer.sendVoice(p.encoded())
    }

    func selfTestReportLoss(_ percent: Double) {
        links.first?.peer.sendControl(.audioHealth(stream: "daw", lossPercent: percent))
    }

    func selfTestVideoBps(for id: String) -> Int { links.first { $0.id == id }?.videoBps ?? 0 }

    var selfTestRelayCount: Int { relayLock.withLock { relayPlayers.values.reduce(0) { $0 + $1.stats.receivedPackets } } }
    var selfTestPlayerStats: DAWAudioPlayer.Stats? { player?.stats }
    var selfTestLinkCount: Int { links.count }
    func selfTestStopTimers() { testTimers.forEach { $0.cancel() }; testTimers = [] }
}
