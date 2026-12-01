import AVFoundation
import CollabProtocol
import Combine
import DAWAudio
import Foundation
import HostCapture
import RemoteInput
import Transport
import WebRTC

/// App-level session state. All UI-facing state is touched on the main thread.
final class SessionViewModel: ObservableObject {
    enum Phase: Equatable {
        case lobby
        case hostPreparing
        case hostWaitingForResponse(invite: String)
        case guestPastingInvite
        case guestPreparing
        case guestWaitingToConnect(response: String)
        case inSession
    }

    @Published var phase: Phase = .lobby
    @Published var role: PeerRole = .host
    @Published var connection: PeerSession.State = .new
    @Published var peerName = ""
    @Published var errorMessage: String?
    @Published var rttMs: Double?

    // Talkback
    @Published var micOn = true { didSet { applyMic() } }
    @Published var pushToTalk = false { didSet { applyMic() } }
    @Published var pttHeld = false { didSet { applyMic() } }
    @Published var voiceVolume: Double = 0.9 { didSet { peer?.setVoiceVolume(voiceVolume) } }

    // DAW stream (guest)
    @Published var dawVolume: Double = 1.0 { didSet { player?.volume = Float(dawVolume) } }
    @Published var dawPeak: (Float, Float) = (0, 0)
    @Published var inputPeak: Float = 0
    @Published var bufferMs: Double = 0

    // Remote control
    @Published var guestHasControl = false
    /// Host: turning this on hands control to the guest right away (and auto-accepts
    /// their later requests); turning it off takes control back.
    @Published var allowGuestControl = false {
        didSet {
            guard allowGuestControl != oldValue else { return }
            if allowGuestControl { if connection == .connected { grantControl() } }
            else { revokeControl(.hostDisabledControl) }
        }
    }

    // Live guest input -> host's Logic
    /// Guest: stream my selected inputs live to the host's Logic.
    @Published var sendLiveInput = false { didSet { applyLiveInput() } }
    /// Host: guest is streaming live input.
    @Published var guestLiveActive = false
    @Published var liveDelayMs: Int?
    @Published var liveDeviceName: String?
    @Published var liveDropped = 0
    @Published var virtualDeviceInstalled = LiveInputReceiver.virtualDeviceInstalled
    @Published var monitorGuestVolume: Double = 0.8 { didSet { liveReceiver?.monitorVolume = Float(monitorGuestVolume) } }

    // Takes
    @Published var takes: [TakeItem] = []
    @Published var isRecordingTake = false
    @Published var mtcActive = false
    @Published var inputDevices: [AudioDevice] = []
    @Published var selectedInputDevice: AudioDeviceID? { didSet { applyInputDevice() } }
    @Published var recordStereo = false {
        didSet {
            recorder?.channelSelection = recordStereo ? [0, 1] : [0]
            if sendLiveInput { applyLiveInput() }
        }
    }

    // Guest viewer
    @Published var remoteVideoTrack: RTCVideoTrack?
    @Published var remoteScreenSize = CGSize(width: 16, height: 10)

    let settings = AppSettings.shared

    private(set) var peer: PeerSession?
    private var host: HostPipeline?
    private var injector: InputInjector?
    private let overrideMonitor = HostOverrideMonitor()
    private let mtc = MTCListener()
    private let inbox = TakeInbox()
    /// Guest: plays DAW audio. Touched from the WebRTC thread too (thread-safe class).
    private(set) var player: DAWAudioPlayer?
    private var recorder: TakeRecorder?
    private var currentTakeID: String?
    private var meterTimer: Timer?
    private(set) var liveReceiver: LiveInputReceiver?
    private var liveSender: DAWAudioSender?

    init() {
        overrideMonitor.onHostActivity = { [weak self] in
            DispatchQueue.main.async { self?.revokeControl(.hostMovedMouse) }
        }
    }

    // MARK: - Lobby: host

    func startHosting() {
        role = .host
        phase = .hostPreparing
        errorMessage = nil
        Task { @MainActor in
            guard await ScreenAudioCapture.hasPermission() else {
                fail("Screen & System Audio Recording permission is needed to share Logic. Grant it in System Settings ▸ Privacy & Security, then quit and reopen Logic Collab.")
                return
            }
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            let peer = PeerSession(role: .host, iceServers: settings.iceServers)
            peer.delegate = self
            self.peer = peer

            let pipeline = HostPipeline(peer: peer, format: settings.dawFormat)
            pipeline.onStopped = { [weak self] error in
                DispatchQueue.main.async { if let error { self?.errorMessage = "Screen capture stopped: \(error.localizedDescription)" } }
            }
            host = pipeline
            peer.addScreenTrack(pipeline.videoSource.track, maxBitrate: Int(settings.videoMbps * 1_000_000))
            peer.addTalkbackMic()
            mtc.start()
            do {
                let invite = try await peer.createInvite(name: settings.displayName)
                phase = .hostWaitingForResponse(invite: invite)
            } catch {
                fail("Couldn't create an invite: \(error.localizedDescription)")
            }
        }
    }

    func submitResponse(_ text: String) {
        guard let peer else { return }
        Task { @MainActor in
            do {
                peerName = try await peer.acceptResponse(text)
                phase = .inSession
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Lobby: guest

    func startJoining() {
        role = .guest
        errorMessage = nil
        phase = .guestPastingInvite
    }

    func submitInvite(_ text: String) {
        phase = .guestPreparing
        errorMessage = nil
        Task { @MainActor in
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            let peer = PeerSession(role: .guest, iceServers: settings.iceServers)
            peer.delegate = self
            self.peer = peer
            peer.addVideoReceiver()
            peer.addTalkbackMic()
            do {
                let (response, hostName) = try await peer.acceptInvite(text, name: settings.displayName)
                peerName = hostName
                phase = .guestWaitingToConnect(response: response)
                startGuestAudio()
            } catch {
                peer.close()
                self.peer = nil
                phase = .guestPastingInvite
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startGuestAudio() {
        let player = DAWAudioPlayer()
        player.volume = Float(dawVolume)
        do { try player.start() } catch { errorMessage = "Audio output failed: \(error.localizedDescription)" }
        self.player = player
        let recorder = TakeRecorder(player: player)
        recorder.channelSelection = recordStereo ? [0, 1] : [0]
        try? recorder.startMonitoring()
        self.recorder = recorder
        inputDevices = AudioDevices.inputs
        selectedInputDevice = AudioDevices.defaultDevice(input: true)
    }

    // MARK: - Session

    func leave() {
        if isRecordingTake { stopTake() }
        revokeControl(.hostDisabledControl)
        peer?.close()
        peer = nil
        meterTimer?.invalidate()
        if let host { Task { await host.stop() } }
        host = nil
        player?.stop(); player = nil
        liveReceiver?.stop(); liveReceiver = nil
        guestLiveActive = false
        liveDelayMs = nil
        if sendLiveInput { sendLiveInput = false }
        recorder?.stopMonitoring(); recorder = nil
        remoteVideoTrack = nil
        phase = .lobby
        connection = .new
        rttMs = nil
        guestHasControl = false
    }

    private func fail(_ message: String) {
        errorMessage = message
        peer?.close()
        peer = nil
        phase = .lobby
    }

    private func applyMic() {
        peer?.micEnabled = micOn && (!pushToTalk || pttHeld)
    }

    private func applyInputDevice() {
        guard let id = selectedInputDevice, let recorder else { return }
        do { try recorder.setInputDevice(id) } catch { errorMessage = "Couldn't switch input: \(error.localizedDescription)" }
    }

    private func onConnected() {
        phase = .inSession
        applyMic()
        peer?.setVoiceVolume(voiceVolume)
        if role == .host, let host {
            let display = CGMainDisplayID()
            injector = InputInjector(targetRect: CGDisplayBounds(display))
            Task { @MainActor in
                do {
                    try await host.start(display: display)
                    let b = CGDisplayBounds(display)
                    peer?.sendControl(.streamInfo(width: Int(b.width), height: Int(b.height)))
                } catch {
                    errorMessage = "Couldn't start screen capture: \(error.localizedDescription)"
                }
            }
        }
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in self?.updateMeters() }
    }

    private func updateMeters() {
        if role == .host, let host {
            dawPeak = host.audioSender.peak
            mtcActive = mtc.isReceiving
            if let live = liveReceiver {
                if live.lockIfReady(), let d = live.lockedDelay { liveDelayMs = Int((d * 1000).rounded()) }
                liveDropped = live.droppedPackets
            }
        } else if let player {
            let s = player.stats
            dawPeak = (s.peakL, s.peakR)
            bufferMs = s.bufferMs
            inputPeak = recorder?.peak ?? 0
        }
    }

    // MARK: - Live input

    private func applyLiveInput() {
        guard role == .guest else { return }
        if sendLiveInput, let peer {
            let sender = DAWAudioSender()
            sender.format = .pcm24
            sender.send = { [weak peer] data in peer?.sendGuestAudio(data) }
            liveSender = sender
            recorder?.liveSender = sender
        } else {
            recorder?.liveSender = nil
            liveSender = nil
        }
        peer?.sendControl(.liveInput(enabled: sendLiveInput, channels: recordStereo ? 2 : 1))
    }

    private func startLiveReceiver() {
        guard liveReceiver == nil else { return }
        virtualDeviceInstalled = LiveInputReceiver.virtualDeviceInstalled
        guard let r = LiveInputReceiver() else {
            errorMessage = "\(peerName.isEmpty ? "Your guest" : peerName) is sending live audio, but no BlackHole virtual device was found. Install it with: brew install --cask blackhole-2ch"
            return
        }
        r.monitorVolume = Float(monitorGuestVolume)
        liveReceiver = r
        liveDeviceName = r.deviceName
        guestLiveActive = true
        liveDelayMs = nil
    }

    func relockLiveDelay() {
        liveReceiver?.relock()
        liveDelayMs = nil
    }

    // MARK: - Remote control

    /// Guest: ask for / give back control. Host: grant / revoke.
    func toggleControl() {
        switch role {
        case .guest:
            peer?.sendControl(guestHasControl ? .releaseControl : .requestControl)
            if guestHasControl { guestHasControl = false }
        case .host:
            if guestHasControl { revokeControl(.hostDisabledControl) } else { grantControl() }
        }
    }

    func sendInput(_ event: InputEvent) {
        guard role == .guest, guestHasControl else { return }
        peer?.sendControl(.input(event))
    }

    private func grantControl() {
        guard AccessibilityPermission.isGranted else {
            AccessibilityPermission.request()
            errorMessage = "Allow Logic Collab in System Settings ▸ Privacy & Security ▸ Accessibility, then try again."
            return
        }
        if settings.hostOverride { _ = overrideMonitor.start() }
        guestHasControl = true
        peer?.sendControl(.grantControl)
    }

    private func revokeControl(_ reason: RevokeReason) {
        guard role == .host, guestHasControl else { return }
        guestHasControl = false
        overrideMonitor.stop()
        injector?.handle(.flagsChanged(modifiers: []))  // never leave Cmd/Shift stuck down
        peer?.sendControl(.revokeControl(reason: reason))
    }

    // MARK: - Takes

    func toggleTake() {
        isRecordingTake ? stopTake() : startTake()
    }

    func startTake() {
        let id = UUID().uuidString.prefix(8).lowercased()
        peer?.sendControl(.takeStart(id: String(id)))
        beginTake(id: String(id))
    }

    func stopTake() {
        guard let id = currentTakeID else { return }
        peer?.sendControl(.takeStop(id: id))
        endTake(id: id)
    }

    private func beginTake(id: String) {
        guard !isRecordingTake else { return }
        currentTakeID = id
        isRecordingTake = true
        takes.insert(TakeItem(id: id, status: .recording), at: 0)
        guard role == .guest, let recorder else { return }
        let folder = AppSettings.takesFolder.appendingPathComponent("My Takes", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("take-\(id).wav")
        do {
            try recorder.start(to: url)
        } catch {
            update(id) { $0.status = .failed("Couldn't record: \(error.localizedDescription)") }
            peer?.sendControl(.takeFailed(id: id, reason: error.localizedDescription))
        }
    }

    private func endTake(id: String) {
        guard isRecordingTake, currentTakeID == id else { return }
        isRecordingTake = false
        currentTakeID = nil
        guard role == .guest, let recorder, let peer else {
            update(id) { $0.status = .transferring(0); $0.detail = "Waiting for the guest's file…" }
            return
        }
        do {
            guard let result = try recorder.stop() else { return }
            let bytes = (try? FileManager.default.attributesOfItem(atPath: result.url.path)[.size] as? Int) ?? 0
            let meta = TakeMetadata(id: id, byteCount: bytes, sampleRate: result.sampleRate, channels: result.channels,
                                    frameCount: result.frameCount, hostTimeAtFirstSample: result.hostTimeAtFirstSample,
                                    guestName: settings.displayName)
            update(id) { $0.url = result.url; $0.status = .transferring(0); $0.detail = "Sending lossless WAV to host…" }
            peer.sendControl(.takeOffer(meta))
            Task { @MainActor in
                do {
                    try await peer.sendFile(result.url) { p in
                        DispatchQueue.main.async { self.update(id) { $0.status = .transferring(p) } }
                    }
                } catch {
                    update(id) { $0.status = .failed("Transfer failed — the file is still in Music ▸ Logic Collab ▸ My Takes") }
                }
            }
        } catch {
            update(id) { $0.status = .failed(error.localizedDescription) }
        }
    }

    private func update(_ id: String, _ change: (inout TakeItem) -> Void) {
        guard let i = takes.firstIndex(where: { $0.id == id }) else { return }
        change(&takes[i])
    }

    // MARK: - Incoming control

    private func handleControl(_ msg: ControlMessage) {
        switch msg {
        case .requestControl where role == .host:
            if allowGuestControl { grantControl() }
            else { errorMessage = "\(peerName.isEmpty ? "Guest" : peerName) asked for control. Turn on “Allow guest control” to let them." }
        case .releaseControl where role == .host:
            revokeControl(.hostDisabledControl)
        case .grantControl where role == .guest:
            guestHasControl = true
        case .revokeControl where role == .guest:
            guestHasControl = false
        case .input(let event) where role == .host && guestHasControl:
            injector?.handle(event)
        case let .streamInfo(w, h):
            remoteScreenSize = CGSize(width: w, height: h)
        case .liveInput(let enabled, _) where role == .host:
            if enabled { startLiveReceiver() } else {
                liveReceiver?.stop(); liveReceiver = nil
                guestLiveActive = false
                liveDelayMs = nil
            }
        case .takeStart(let id):
            beginTake(id: id)
        case .takeStop(let id):
            endTake(id: id)
        case .takeOffer(let meta) where role == .host:
            if takes.firstIndex(where: { $0.id == meta.id }) == nil { takes.insert(TakeItem(id: meta.id, status: .transferring(0)), at: 0) }
            do {
                let url = try inbox.begin(meta)
                update(meta.id) { $0.url = url; $0.status = .transferring(0); $0.detail = "Receiving…" }
                if meta.byteCount == 0 { finishIncomingTake(meta.id) }
            } catch {
                update(meta.id) { $0.status = .failed(error.localizedDescription) }
            }
        case let .takeReceived(id, savedAs):
            update(id) { $0.status = .saved(placed: true); $0.detail = "Host saved it as “\(savedAs)”" }
        case let .takeFailed(id, reason):
            update(id) { $0.status = .failed(reason) }
        default:
            break
        }
    }

    private var incomingTakeID: String? { takes.first { if case .transferring = $0.status { return true } else { return false } }?.id }

    private func handleFileChunk(_ data: Data) {
        guard let p = inbox.append(data), let id = incomingTakeID else { return }
        update(id) { $0.status = .transferring(p) }
        if inbox.isComplete { finishIncomingTake(id) }
    }

    private func finishIncomingTake(_ id: String) {
        guard let (url, placed, detail) = inbox.finish(mtc: mtc, syncOffsetMs: settings.syncOffsetMs) else { return }
        update(id) { $0.url = url; $0.status = .saved(placed: placed); $0.detail = detail }
        peer?.sendControl(.takeReceived(id: id, savedAs: url.lastPathComponent))
    }
}

// MARK: - PeerSessionDelegate

extension SessionViewModel: PeerSessionDelegate {
    func peerSession(_ session: PeerSession, didChangeState state: PeerSession.State) {
        connection = state
        if state == .connected { onConnected() }
        if state == .failed {
            errorMessage = "Connection failed. If you're on campus/office Wi-Fi or a mobile hotspot, add a TURN server in Settings and make new codes."
        }
        if state == .disconnected, role == .host { revokeControl(.hostDisabledControl) }
    }

    func peerSession(_ session: PeerSession, didReceiveRemoteVideo track: RTCVideoTrack) {
        if role == .guest { remoteVideoTrack = track }
    }

    func peerSession(_ session: PeerSession, didReceiveRemoteAudio track: RTCAudioTrack) {
        session.setVoiceVolume(voiceVolume)
    }

    func peerSession(_ session: PeerSession, didReceiveControl message: ControlMessage) {
        handleControl(message)
    }

    func peerSession(_ session: PeerSession, didReceiveDAWAudio data: Data) {
        player?.receive(data)  // WebRTC thread; DAWAudioPlayer is thread-safe
    }

    func peerSession(_ session: PeerSession, didReceiveGuestAudio data: Data) {
        liveReceiver?.receive(data)  // WebRTC thread; players are thread-safe
    }

    func peerSession(_ session: PeerSession, didReceiveFileChunk data: Data) {
        handleFileChunk(data)
    }

    func peerSession(_ session: PeerSession, didUpdateRTT ms: Double) {
        rttMs = ms
    }
}
