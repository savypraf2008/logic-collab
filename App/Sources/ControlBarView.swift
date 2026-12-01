import AppKit
import SwiftUI

/// Minimal floating bar: status, ping, meters, mic/cam, control lock, volumes.
struct ControlBarView: View {
    @EnvironmentObject var session: SessionViewModel

    var body: some View {
        HStack(spacing: 14) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(session.roomCode.isEmpty ? "—" : session.roomCode)
                .font(.system(.caption, design: .monospaced).bold())

            if let ms = session.latencyMs {
                Text("\(Int(ms)) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }

            Divider().frame(height: 18)

            toggle(session.micMuted ? "mic.slash.fill" : "mic.fill", on: !session.micMuted) {
                session.micMuted.toggle()
            }
            toggle(session.cameraOn ? "video.fill" : "video.slash.fill", on: session.cameraOn) {
                session.cameraOn.toggle()
            }
            toggle(session.guestHasControl ? "cursorarrow.motionlines" : "lock.fill",
                   on: session.guestHasControl) {
                session.toggleControl()
            }
            .help(session.role == .host ? "Give/revoke guest control" : "Take/release control")

            if session.role == .guest {
                Divider().frame(height: 18)
                volume("DAW", value: $session.dawVolume)
                volume("Voice", value: $session.voiceVolume)
            }

            Divider().frame(height: 18)
            toggle("pin.fill", on: session.alwaysOnTop) { session.alwaysOnTop.toggle() }
                .help("Always on top")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
        .background(FloatingWindowConfigurator(alwaysOnTop: session.alwaysOnTop))
    }

    private var statusColor: Color {
        switch session.state {
        case .connected: .green
        case .connecting, .waitingForPeer: .yellow
        case .failed: .red
        case .idle: .gray
        }
    }

    private func toggle(_ symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 18)
                .foregroundStyle(on ? Color.accentColor : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func volume(_ label: String, value: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Slider(value: value, in: 0...1).frame(width: 70).controlSize(.mini)
        }
    }
}

/// Sets the hosting NSWindow's level so the bar floats above Logic Pro.
private struct FloatingWindowConfigurator: NSViewRepresentable {
    let alwaysOnTop: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.level = alwaysOnTop ? .floating : .normal
            window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
            window.isMovableByWindowBackground = true
            window.backgroundColor = .clear
            window.hasShadow = true
        }
    }
}
