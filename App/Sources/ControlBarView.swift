import AppKit
import SwiftUI

/// Minimal floating bar: status, ping, meters, mic/PTT, control, record, volumes.
struct ControlBarView: View {
    @EnvironmentObject var session: SessionViewModel
    @AppStorage("alwaysOnTop") private var alwaysOnTop = true

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(statusColor).frame(width: 8, height: 8)
            if let ms = session.rttMs {
                Text("\(Int(ms)) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Meter(left: session.dawPeak.0, right: session.dawPeak.1).help("DAW audio level")

            divider

            micButton
            iconButton(session.guestHasControl ? "cursorarrow.motionlines" : "cursorarrow.slash",
                       on: session.guestHasControl,
                       help: session.role == .host ? "Give / take back control" : "Request / release control") {
                session.toggleControl()
            }
            iconButton(session.isRecordingTake ? "stop.circle.fill" : "record.circle",
                       on: session.isRecordingTake, tint: .red, help: "Record guest take") {
                session.toggleTake()
            }

            divider

            if session.role == .guest { volume("DAW", value: $session.dawVolume) }
            volume("Voice", value: $session.voiceVolume)

            iconButton("pin.fill", on: alwaysOnTop, help: "Always on top") { alwaysOnTop.toggle() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
        .padding(6)
        .background(FloatingWindowConfigurator(alwaysOnTop: alwaysOnTop))
    }

    private var divider: some View { Divider().frame(height: 18) }

    private var statusColor: Color {
        switch session.connection {
        case .connected: .green
        case .connecting, .waitingForResponse, .new: .yellow
        case .failed, .disconnected: .red
        }
    }

    /// Click = mute toggle. With push-to-talk on (right-click menu), hold to talk.
    private var micButton: some View {
        let live = session.micOn && (!session.pushToTalk || session.pttHeld)
        return Image(systemName: live ? "mic.fill" : "mic.slash.fill")
            .frame(width: 18)
            .foregroundStyle(live ? Color.accentColor : .secondary)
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

    private func iconButton(_ symbol: String, on: Bool, tint: Color = .accentColor, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(on ? tint : .secondary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func volume(_ label: String, value: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Slider(value: value, in: 0...1).frame(width: 64).controlSize(.mini)
        }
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
                Capsule().fill(.quaternary)
                Capsule().fill(v > 0.98 ? Color.red : v > 0.7 ? .yellow : .green)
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
