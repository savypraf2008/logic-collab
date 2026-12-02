import AppKit
import SwiftUI

/// Minimal floating bar: status, ping, meters, mic/PTT, control, record, volumes.
struct ControlBarView: View {
    @EnvironmentObject var session: SessionViewModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("alwaysOnTop") private var alwaysOnTop = true

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(statusColor).frame(width: 9, height: 9)
                .shadow(color: statusColor.opacity(0.8), radius: 4)
                .help(session.worstQuality.map { "Connection: \($0.summary)" + ($0.advice.map { "\n\($0)" } ?? "") + (session.audioFormatLabel.isEmpty ? "" : "\nAudio: \(session.audioFormatLabel)") } ?? "Not connected yet")
            if let ms = session.participants.compactMap(\.rttMs).max() {
                Text("\(Int(ms)) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Meter(left: session.dawPeak.0, right: session.dawPeak.1).help("DAW audio level")

            divider

            micButton
            if session.role == .guest {
                iconButton(session.guestHasControl ? "cursorarrow.motionlines" : "cursorarrow.slash",
                           on: session.guestHasControl, help: "Request / release control of the host's Mac") {
                    session.toggleControl()
                }
            } else if session.participants.contains(where: \.controlling) {
                iconButton("cursorarrow.motionlines", on: true, help: "Take control back") { session.toggleControl() }
            }
            iconButton(session.isRecordingTake ? "stop.circle.fill" : "record.circle",
                       on: session.isRecordingTake, tint: .red, help: "Record guest take") {
                session.toggleTake()
            }

            divider

            iconButton(session.cameraOn ? "video.fill" : "video.slash.fill", on: session.cameraOn,
                       help: "Camera on/off (\(session.selectedCameraName)); right-click to switch camera") {
                session.cameraOn.toggle()
                if session.cameraOn { openWindow(id: "cameras") }
            }
            .contextMenu {
                ForEach(session.cameraDevices) { cam in
                    Button {
                        session.selectCamera(cam.id)
                    } label: {
                        if cam.id == session.selectedCameraID { Label(cam.name, systemImage: "checkmark") } else { Text(cam.name) }
                    }
                }
            }
            iconButton("person.2.crop.square.stack", on: false, help: "Cameras") { openWindow(id: "cameras") }
            iconButton("slider.vertical.3", on: false, help: "Mixer") { openWindow(id: "mixer") }
            if session.role == .host {
                SyncPill()
            }

            iconButton("pin.fill", on: alwaysOnTop, help: "Always on top") { alwaysOnTop.toggle() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(Theme.surface))
        .overlay(Capsule().strokeBorder(Theme.purple.opacity(0.55), lineWidth: 1))
        .shadow(color: Theme.purple.opacity(0.35), radius: 8)
        .tint(Theme.purple)
        .preferredColorScheme(.dark)
        .padding(6)
        .background(FloatingWindowConfigurator(alwaysOnTop: alwaysOnTop))
    }

    private var divider: some View { Divider().frame(height: 18) }

    private var statusColor: Color {
        let states = session.participants.map(\.state)
        if states.contains(.connected) { return session.worstQuality.map { color($0) } ?? .green }
        if states.contains(.failed) { return .red }
        return .yellow
    }

    /// Click = mute toggle. With push-to-talk on (right-click menu), hold to talk.
    private var micButton: some View {
        let live = session.micOn && (!session.pushToTalk || session.pttHeld)
        return Image(systemName: live ? "mic.fill" : "mic.slash.fill")
            .frame(width: 18)
            .foregroundStyle(live ? Theme.purpleBright : .secondary)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in if session.pushToTalk && !session.pttHeld { session.pttHeld = true } }
                    .onEnded { _ in
                        if session.pushToTalk { session.pttHeld = false } else { session.micOn.toggle() }
                    }
            )
            .contextMenu {
                Toggle("Push to talk (hold mic button)", isOn: $session.pushToTalk)
            }
            .help(session.pushToTalk ? "Hold to talk (right-click to change)" : "Mute / unmute (right-click for push-to-talk)")
    }

    private func iconButton(_ symbol: String, on: Bool, tint: Color = Theme.purpleBright, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(on ? tint : .secondary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

}

struct Meter: View {
    let left: Float
    let right: Float

    var body: some View {
        VStack(spacing: 2) {
            bar(left)
            bar(right)
        }
        .frame(width: 44)
    }

    private func bar(_ v: Float) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.surfaceRaised)
                Capsule().fill(v > 0.98 ? Color.red : v > 0.7 ? Theme.purpleBright : Theme.purple)
                    .frame(width: g.size.width * CGFloat(min(1, sqrt(v))))
            }
        }
        .frame(height: 3)
    }
}

/// Sets the hosting NSWindow's level so the bar floats above Logic Pro.
struct FloatingWindowConfigurator: NSViewRepresentable {
    let alwaysOnTop: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.level = alwaysOnTop ? .floating : .normal
            window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
            window.isMovableByWindowBackground = true
            window.backgroundColor = .clear
            window.isOpaque = false
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.standardWindowButton(.closeButton)?.isHidden = false
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
        }
    }
}

/// Big, obvious studio-sync switch for the floating bar.
struct SyncPill: View {
    @EnvironmentObject var session: SessionViewModel
    @State private var flash = false

    var body: some View {
        Button { session.toggleStudioSync() } label: {
            HStack(spacing: 5) {
                Image(systemName: "metronome.fill")
                Text(session.studioSync ? "SYNC ON" : "SYNC OFF").font(.caption.weight(.heavy))
                if let ms = session.syncDelayMs, session.studioSync {
                    Text("\(ms)ms").font(.caption2.monospacedDigit()).opacity(0.8)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(session.studioSync ? Color.white : Theme.textSecondary)
            .background(Capsule().fill(session.studioSync ? Theme.purple : Theme.surfaceRaised))
            .overlay(Capsule().strokeBorder(Theme.purpleBright.opacity(session.studioSync ? 0.9 : 0.3)))
            .shadow(color: Theme.purple.opacity(session.studioSync ? 0.8 : 0), radius: flash ? 14 : 6)
            .scaleEffect(flash ? 1.12 : 1)
        }
        .buttonStyle(.plain)
        .help("Studio sync on/off (\(GlobalHotKey.studioSyncLabel), works from inside Logic)")
        .onChange(of: session.syncFlash) { _, _ in
            withAnimation(.spring(duration: 0.25)) { flash = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { withAnimation { flash = false } }
        }
    }
}
