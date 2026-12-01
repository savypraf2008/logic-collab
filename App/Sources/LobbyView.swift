import AppKit
import CollabProtocol
import SwiftUI

struct LobbyView: View {
    @EnvironmentObject var session: SessionViewModel
    @Environment(\.openWindow) private var openWindow
    @State private var pasted = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            if let error = session.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .textSelection(.enabled)
            }
            content
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(minWidth: 520, minHeight: 460)
        .onChange(of: session.phase) { _, phase in
            pasted = ""
            if phase == .inSession { openWindow(id: "control-bar") }
        }
        .onChange(of: session.remoteVideoTrack != nil) { _, has in
            if has { openWindow(id: "viewer") }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Logic Collab").font(.system(size: 26, weight: .bold))
                Text("Free peer-to-peer sessions for Logic Pro").foregroundStyle(.secondary)
            }
            Spacer()
            if session.phase != .lobby {
                Button("Leave", role: .destructive) { session.leave() }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .lobby:
            HStack(spacing: 14) {
                choice("Host", "I have Logic open and want to share it.", "display") { session.startHosting() }
                choice("Join", "Someone sent me an invite code.", "person.2.wave.2") { session.startJoining() }
            }
            Text("Tip: put on headphones. Your mic hears your speakers otherwise.")
                .font(.footnote).foregroundStyle(.secondary)

        case .hostPreparing, .guestPreparing:
            ProgressView("Finding network routes (a few seconds)…")

        case .hostWaitingForResponse(let invite):
            step(1, "Send this invite code to your collaborator (iMessage, WhatsApp, email…)")
            CodeBox(code: invite)
            step(2, "Paste the response code they send back")
            PasteBox(text: $pasted, placeholder: "LCR1-…")
            Button("Connect") { session.submitResponse(pasted) }
                .buttonStyle(.borderedProminent)
                .disabled(!pasted.contains("LCR1-"))

        case .guestPastingInvite:
            step(1, "Paste the invite code the host sent you")
            PasteBox(text: $pasted, placeholder: "LCI1-…")
            Button("Create my response code") { session.submitInvite(pasted) }
                .buttonStyle(.borderedProminent)
                .disabled(!pasted.contains("LCI1-"))

        case .guestWaitingToConnect(let response):
            step(2, "Send this response code back to \(session.peerName.isEmpty ? "the host" : session.peerName)")
            CodeBox(code: response)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for them to paste it… (\(session.connection.rawValue))").foregroundStyle(.secondary)
            }

        case .inSession:
            SessionDashboard()
        }
    }

    private func choice(_ title: String, _ subtitle: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.system(size: 26))
                Text(title).font(.title3.bold())
                Text(subtitle).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 14).fill(.quaternary.opacity(0.6)))
        }
        .buttonStyle(.plain)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.caption.bold()).padding(6).background(Circle().fill(.tint.opacity(0.25)))
            Text(text).font(.headline)
        }
    }
}

struct CodeBox: View {
    let code: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top) {
            ScrollView {
                Text(code)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 70)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                copied = true
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
    }
}

struct PasteBox: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        HStack(alignment: .top) {
            TextEditor(text: $text)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 70)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty { Text(placeholder).foregroundStyle(.tertiary).padding(6).allowsHitTesting(false) }
                }
            Button("Paste") { text = NSPasteboard.general.string(forType: .string) ?? "" }
        }
    }
}

/// Shown in the main window once connected.
struct SessionDashboard: View {
    @EnvironmentObject var session: SessionViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Circle().fill(session.connection == .connected ? .green : .orange).frame(width: 9, height: 9)
                Text("\(session.role == .host ? "Hosting" : "Joined") — \(session.peerName.isEmpty ? "peer" : session.peerName)")
                    .font(.headline)
                if let rtt = session.rttMs { Text("\(Int(rtt)) ms round trip").foregroundStyle(.secondary) }
                Spacer()
                if session.role == .guest { Button("Show screen") { openWindow(id: "viewer") } }
                Button("Control bar") { openWindow(id: "control-bar") }
            }

            if session.role == .host {
                Toggle("Let \(session.peerName.isEmpty ? "guest" : session.peerName) control my Mac (edit my Logic)", isOn: $session.allowGuestControl)
                if session.guestHasControl {
                    Text("They're in control now. Move your mouse to take it back.").font(.caption).foregroundStyle(.secondary)
                }
                LiveInputPanel()
                HStack(spacing: 6) {
                    Image(systemName: session.mtcActive ? "checkmark.circle.fill" : "clock.badge.questionmark")
                        .foregroundStyle(session.mtcActive ? .green : .secondary)
                    Text(session.mtcActive ? "Receiving Logic's timecode: takes will be auto-placed"
                                           : "Logic timecode not detected (needed to auto-place takes; see Help ▸ Placing takes)")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    Picker("Record from", selection: $session.selectedInputDevice) {
                        ForEach(session.inputDevices) { d in Text(d.name).tag(Optional(d.id)) }
                    }
                    .frame(maxWidth: 320)
                    Toggle("Stereo (inputs 1+2)", isOn: $session.recordStereo)
                }
                Toggle("Send my input live into \(session.peerName.isEmpty ? "the host" : session.peerName)'s Logic", isOn: $session.sendLiveInput)
                Text("They record you directly on a Logic track. Monitor yourself through your interface (direct monitoring), not through them.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Jitter buffer: \(Int(session.bufferMs)) ms").font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Button {
                    session.toggleTake()
                } label: {
                    Label(session.isRecordingTake ? "Stop take" : "Record guest take",
                          systemImage: session.isRecordingTake ? "stop.circle.fill" : "record.circle")
                }
                .tint(.red)
                .buttonStyle(.borderedProminent)
                Text(session.role == .host
                     ? "Start the take, then press Play in Logic. The guest records losslessly on their Mac and the WAV comes to you."
                     : "Records your interface in 24-bit lossless and sends it to the host when you stop.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Text("Takes").font(.headline)
            if session.takes.isEmpty {
                Text("No takes yet.").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(session.takes) { TakeRow(take: $0) }
                }
            }
        }
    }
}

struct TakeRow: View {
    let take: TakeItem

    var body: some View {
        HStack(alignment: .top) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(take.url?.lastPathComponent ?? "Take \(take.id)").font(.callout.bold())
                if !take.detail.isEmpty { Text(take.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                if case .transferring(let p) = take.status { ProgressView(value: p).frame(maxWidth: 240) }
                if case .failed(let reason) = take.status { Text(reason).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if let url = take.url, case .saved = take.status {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.4)))
    }

    @ViewBuilder private var icon: some View {
        switch take.status {
        case .recording: Image(systemName: "record.circle.fill").foregroundStyle(.red)
        case .transferring: Image(systemName: "arrow.down.circle").foregroundStyle(.blue)
        case .saved(let placed): Image(systemName: placed ? "checkmark.seal.fill" : "checkmark.circle").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.orange)
        }
    }
}

/// Host: status + instructions for recording the guest live in Logic.
struct LiveInputPanel: View {
    @EnvironmentObject var session: SessionViewModel

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if !session.virtualDeviceInstalled {
                    Label("To record your guest live in Logic, install the free BlackHole virtual audio device:", systemImage: "info.circle")
                    CodeBox(code: "brew install --cask blackhole-2ch")
                } else if !session.guestLiveActive {
                    Text("When \(guest) turns on “Send my input live”, their audio arrives on Logic's **\(session.liveDeviceName ?? "BlackHole 2ch")** input.")
                        .foregroundStyle(.secondary)
                } else {
                    HStack {
                        Image(systemName: "waveform").foregroundStyle(.green)
                        Text("\(guest) is live on **\(session.liveDeviceName ?? "BlackHole")** inputs 1–2").font(.callout)
                        Spacer()
                        Text("Hear them").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $session.monitorGuestVolume, in: 0...1).frame(width: 90).controlSize(.small)
                    }
                    if let ms = session.liveDelayMs {
                        let fix = -(ms + Int(session.settings.syncOffsetMs))
                        Text("Recordings arrive exactly **\(ms) ms** late. After recording, select the region and set **Region ▸ Delay** to **\(fix) ms** in Logic's inspector.")
                            .font(.callout)
                            .textSelection(.enabled)
                        HStack {
                            if session.liveDropped > 0 {
                                Text("\(session.liveDropped) late packets dropped").font(.caption).foregroundStyle(.orange)
                            }
                            Button("Re-measure delay") { session.relockLiveDelay() }.controlSize(.small)
                        }
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Measuring the delay (3 s)…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Logic setup: Settings ▸ Audio ▸ Input Device = \(session.liveDeviceName ?? "BlackHole 2ch") (or an Aggregate Device that includes it), new audio track with input 1 (or 1–2), record-enable it, and turn **off** its Input Monitoring so your guest doesn't hear themselves echo back.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Record guest live in Logic").font(.headline)
        }
    }

    private var guest: String { session.peerName.isEmpty ? "Your guest" : session.peerName }
}
