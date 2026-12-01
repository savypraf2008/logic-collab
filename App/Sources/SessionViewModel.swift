import CollabProtocol
import Combine
import Foundation
import HostCapture
import RemoteInput
import Transport

/// App-level session state. Owns signaling + both peer connections.
@MainActor
final class SessionViewModel: ObservableObject {
    enum ConnectionState: String { case idle, waitingForPeer, connecting, connected, failed }

    @Published var role: PeerRole = .host
    @Published var roomCode: String = ""
    @Published var state: ConnectionState = .idle
    @Published var latencyMs: Double?

    @Published var micMuted = false
    @Published var cameraOn = false
    @Published var pushToTalk = false
    @Published var alwaysOnTop = true

    /// Guest-side mix: independent gains for DAW stream vs. talkback.
    @Published var dawVolume: Double = 1.0
    @Published var voiceVolume: Double = 0.8

    /// Who currently drives the Host's mouse/keyboard.
    @Published var guestHasControl = false
    @Published var accessibilityGranted = AccessibilityPermission.isGranted

    /// Signaling server URL. Override with the LOGICCOLLAB_SIGNALING env var.
    let signalingURL = URL(string: ProcessInfo.processInfo.environment["LOGICCOLLAB_SIGNALING"]
                           ?? "ws://localhost:8787")!

    private var signaling: SignalingClient?
    private var dawSession: PeerSession?
    private var talkbackSession: PeerSession?
    private let capture = ScreenAudioCapture()
    private let overrideMonitor = HostOverrideMonitor()

    func host() {
        join(room: RoomCode.generate(), as: .host)
    }

    func join(room: String, as role: PeerRole) {
        self.role = role
        self.roomCode = room
        self.state = .waitingForPeer

        let client = SignalingClient(serverURL: signalingURL)
        client.onMessage = { [weak self] msg in
            Task { @MainActor in self?.handleSignal(msg) }
        }
        client.onDisconnect = { [weak self] _ in
            Task { @MainActor in self?.state = .failed }
        }
        client.connect(room: room, role: role)
        signaling = client

        if role == .host {
            overrideMonitor.onHostActivity = { [weak self] in
                Task { @MainActor in self?.revokeControl(.hostMovedMouse) }
            }
        }
    }

    func leave() {
        dawSession?.close(); dawSession = nil
        talkbackSession?.close(); talkbackSession = nil
        signaling?.disconnect(); signaling = nil
        overrideMonitor.stop()
        Task { await capture.stop() }
        state = .idle
        guestHasControl = false
    }

    // MARK: Control handoff

    func toggleControl() {
        switch role {
        case .guest:
            dawSession?.sendControl(guestHasControl ? .releaseControl : .requestControl)
        case .host:
            guestHasControl ? revokeControl(.hostDisabledControl) : grantControl()
        }
    }

    func grantControl() {
        guard AccessibilityPermission.isGranted else {
            AccessibilityPermission.request()
            return
        }
        guestHasControl = overrideMonitor.start()
        if guestHasControl { dawSession?.sendControl(.grantControl) }
    }

    func revokeControl(_ reason: RevokeReason) {
        guard guestHasControl else { return }
        guestHasControl = false
        overrideMonitor.stop()
        dawSession?.sendControl(.revokeControl(reason: reason))
    }

    // MARK: Signaling

    private func handleSignal(_ msg: SignalMessage) {
        switch msg {
        case .peerJoined:
            state = .connecting
            // Phase 1 wiring: create PeerSessions, start ScreenAudioCapture,
            // attach ScreenVideoSource + DAW audio, then host calls makeOffer().
            // See docs/ROADMAP.md, milestone M2.
        case .peerLeft:
            state = .waitingForPeer
            guestHasControl = false
        case .error:
            state = .failed
        default:
            dawSession?.handle(msg)
            talkbackSession?.handle(msg)
        }
    }
}
