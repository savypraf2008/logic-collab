import AppKit
import CollabProtocol
import SwiftUI
import UniformTypeIdentifiers

struct LobbyView: View {
    @EnvironmentObject var session: SessionViewModel
    @Environment(\.openWindow) private var openWindow
    @State private var pasted = ""
    @State private var roomName = AppSettings.shared.lastRoomName

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                UpdateBanner()
                header
                if session.routingReady { LogicRoutingCard() }
                if let error = session.errorMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top) {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange).font(.callout).textSelection(.enabled)
                            Spacer()
                            Button { session.errorMessage = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                        }
                        if let pane = session.permissionHelp {
                            HStack {
                                Button("Open Settings") { session.openPrivacySettings(pane) }
                                    .buttonStyle(.borderedProminent)
                                if pane == .screenRecording {
                                    Button("Quit & Reopen") { session.relaunch() }
                                }
                            }
                        }
                    }
                    .padding(12)
                    .card()
                }
                content
            }
            .padding(28)
        }
        .frame(minWidth: 620, minHeight: 520)
        .themedWindow()
        .task {
            if AppSettings.shared.autoUpdateCheck { Updater.shared.startAutomaticChecks() }
            // First launch: show the guide once.
            if !UserDefaults.standard.bool(forKey: "hasSeenGuide") {
                UserDefaults.standard.set(true, forKey: "hasSeenGuide")
                GuideState.shared.page = .hostQuick
                openWindow(id: "guide")
            }
        }
        .onChange(of: session.phase) { _, phase in
            pasted = ""
            if phase == .guestInSession || phase == .hosting { openWindow(id: "control-bar") }
        }
        .onChange(of: session.remoteVideoTrack != nil) { _, has in
            if has { openWindow(id: "viewer") }
        }
        .onChange(of: session.remoteCameraOn.values.contains(true)) { _, on in
            if on { openWindow(id: "cameras") }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Logic Collab").font(.system(size: 26, weight: .heavy))
                    .foregroundStyle(LinearGradient(colors: [.white, Theme.purpleBright], startPoint: .leading, endPoint: .trailing))
                Text("Free peer-to-peer sessions for Logic Pro").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Network Check") { openWindow(id: "network") }
            Button("Cameras") { openWindow(id: "cameras") }
            if session.phase != .lobby {
                Button("Mixer") { openWindow(id: "mixer") }
                Button("Leave", role: .destructive) { session.leave() }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .lobby:
            HStack(spacing: 14) {
                choice("Host", "I have Logic open. Invite up to 4 people.", "display") { session.startHosting() }
                choice("Join", "Someone sent me a code or room link.", "person.2.wave.2") { session.startJoining() }
            }
            GroupBox("Permanent room") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Same link every session: no codes to swap. Guests open it while you have the room open.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        TextField("Room name, e.g. praful-studio", text: $roomName).frame(maxWidth: 260)
                        Button("Open my room") { session.openRoom(named: roomName) }
                            .disabled(RoomLink.sanitize(roomName).isEmpty)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("Wear headphones. Your mic hears your speakers otherwise.")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button {
                    GuideState.shared.page = .hostQuick
                    openWindow(id: "guide")
                } label: { Label("New here? How to use Logic Collab", systemImage: "questionmark.circle") }
                    .buttonStyle(.link)
            }

        case .hosting:
            HostDashboard()

        case .guestPreparing:
            ProgressView("Finding network routes (a few seconds)…")

        case .guestPastingInvite:
            step(1, "Paste the invite code or room link you were sent")
            PasteBox(text: $pasted, placeholder: "LCI1-…  or  logiccollab://room/…")
            Button(pasted.contains("room") || pasted.contains("#") ? "Join room" : "Create my response code") {
                if pasted.contains("LCI1-") { session.submitInvite(pasted) } else { session.joinRoom(pasted) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!pasted.contains("LCI1-") && RoomLink.parse(pasted) == nil)

        case .guestWaitingToConnect(let response):
            step(2, "Send this response code back to \(session.peerName.nilIfEmpty ?? "the host")")
            CodeBox(code: response)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for them to paste it…").foregroundStyle(.secondary)
            }

        case .guestJoiningRoom(let name):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Knocking on room “\(name)”… The host needs to have it open.").foregroundStyle(.secondary)
            }

        case .guestInSession:
            GuestDashboard()
        }
    }

    private func choice(_ title: String, _ subtitle: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.system(size: 26)).foregroundStyle(Theme.purpleBright)
                Text(title).font(.title3.bold())
                Text(subtitle).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
            .padding(16)
            .card(radius: 14)
        }
        .buttonStyle(.plain)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.caption.bold()).padding(6).background(Circle().fill(Theme.purple))
            Text(text).font(.headline)
        }
    }
}

// MARK: - Host

struct HostDashboard: View {
    @EnvironmentObject var session: SessionViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let room = session.room {
                GroupBox("Room “\(room.name)” is open") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Send this link (works every session). Guests join automatically, up to \(SessionViewModel.maxGuests).")
                            .font(.callout).foregroundStyle(.secondary)
                        CodeBox(code: room.webURL(base: AppSettings.roomWebBase).absoluteString)
                        Text("App link (if they already have the app): \(room.appURL.absoluteString)")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            HStack {
                Text("People").font(.headline)
                Spacer()
                Toggle("Accept control requests", isOn: $session.autoAcceptControl).toggleStyle(.switch).controlSize(.small)
                Button("Invite someone") { session.inviteAnother() }.disabled(!session.canInviteMore)
            }
            if session.participants.isEmpty {
                Text(session.room == nil ? "Click “Invite someone” to make a code." : "Waiting for someone to open your room link…")
                    .foregroundStyle(.secondary)
            }
            ForEach(session.participants) { ParticipantCard(p: $0) }

            StudioSyncPanel()
            mtcStatus
            if !session.virtualDeviceInstalled {
                GroupBox {
                    VStack(alignment: .leading) {
                        Text("To record guests live in Logic, install the free BlackHole virtual audio device (16ch gives each of 4 guests their own inputs):")
                        CodeBox(code: "brew install --cask blackhole-16ch")
                    }
                }
            }
            TakeButton()
            FilesSection()
        }
    }

    private var mtcStatus: some View {
        HStack(spacing: 6) {
            Image(systemName: session.mtcActive ? "checkmark.circle.fill" : "clock.badge.questionmark")
                .foregroundStyle(session.mtcActive ? .green : .secondary)
            Text(session.mtcActive ? "Receiving Logic's timecode: guest takes will be auto-placed"
                                   : "Logic timecode not detected (needed to auto-place takes; see Help)")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct ParticipantCard: View {
    @EnvironmentObject var session: SessionViewModel
    let p: Participant
    @State private var response = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(p.name).font(.headline)
                Text(stateText).foregroundStyle(.secondary).font(.callout)
                if let rtt = p.rttMs { Text("· \(Int(rtt)) ms").foregroundStyle(.secondary).font(.callout) }
                Spacer()
                if p.state == .connected {
                    Button(p.controlling ? "Take control back" : "Give control") { session.toggleControl(for: p.id) }
                }
                Button { session.removeParticipant(p.id) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain).help("Remove")
            }

            if p.state == .connected {
                HStack {
                    QualityBadge(quality: p.quality)
                    if !session.audioFormatLabel.isEmpty {
                        Text("· Logic audio: \(session.audioFormatLabel)").font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                if let advice = p.quality?.advice { Text(advice).font(.caption).foregroundStyle(.yellow) }
            }

            if let code = p.inviteCode {
                Text("1. Send this invite code to them:").font(.callout)
                CodeBox(code: code)
                Text("2. Paste the response code they send back:").font(.callout)
                HStack {
                    PasteBox(text: $response, placeholder: "LCR1-…")
                    Button("Connect") { session.submitResponse(response, for: p.id) }
                        .buttonStyle(.borderedProminent).disabled(!response.contains("LCR1-"))
                }
            }

            if p.liveActive {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Live audio on **\(p.liveDevice ?? "BlackHole") \(p.liveInputs ?? "")**. In Logic, set that as the track input and record.",
                          systemImage: "waveform").font(.callout)
                    delayLine
                }
            }
            if p.midiActive {
                Label("MIDI on input port **\(p.midiPort ?? "")**. Pick it on a software-instrument track (or All Inputs).",
                      systemImage: "pianokeys").font(.callout)
                if !p.liveActive { delayLine }
            }
        }
        .padding(12)
        .card(glow: p.controlling || p.liveActive)
    }

    @ViewBuilder private var delayLine: some View {
        if let ms = p.delayMs {
            let fix = -(ms + Int(session.settings.syncOffsetMs))
            HStack {
                Text("Arrives exactly **\(ms) ms** late → after recording set **Region ▸ Delay** to **\(fix) ms**.")
                    .font(.callout).textSelection(.enabled)
                if p.dropped > 0 { Text("\(p.dropped) late packets").font(.caption).foregroundStyle(.orange) }
                Button("Re-measure") { session.relockDelay(for: p.id) }.controlSize(.small)
            }
        } else {
            Text("Measuring the delay (3 s)…").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var color: Color {
        switch p.state {
        case .connected: .green
        case .failed, .disconnected: .red
        default: .yellow
        }
    }

    private var stateText: String {
        switch p.state {
        case .new: "making invite…"
        case .waitingForResponse: p.viaRoom ? "joining via room…" : "waiting for response code"
        case .connecting: "connecting…"
        case .connected: p.controlling ? "connected · controlling your Mac" : "connected"
        case .disconnected: "disconnected"
        case .failed: "connection failed"
        }
    }
}

// MARK: - Guest

struct GuestDashboard: View {
    @EnvironmentObject var session: SessionViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Circle().fill(session.participants.first?.state == .connected ? .green : .orange).frame(width: 9, height: 9)
                Text("Joined \(session.peerName.nilIfEmpty ?? "host")").font(.headline)
                if let rtt = session.participants.first?.rttMs { Text("\(Int(rtt)) ms round trip").foregroundStyle(.secondary) }
                Spacer()
                Button("Show screen") { openWindow(id: "viewer") }
            }
            QualityBadge(quality: session.participants.first?.quality)
            if let advice = session.participants.first?.quality?.advice {
                Text(advice).font(.caption).foregroundStyle(.yellow)
            }

            GroupBox("My instrument / mic") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Audio interface", selection: $session.selectedInputDevice) {
                        ForEach(session.inputDevices) { d in Text("\(d.name) (\(d.inputChannels) in)").tag(Optional(d.id)) }
                    }
                    .frame(maxWidth: 420)
                    HStack(spacing: 4) {
                        Text("Inputs:").font(.callout)
                        ForEach(0..<min(session.inputChannelCount, 16), id: \.self) { ch in
                            Toggle("\(ch + 1)", isOn: Binding(
                                get: { session.selectedChannels.contains(ch) },
                                set: { on in
                                    if on { session.selectedChannels.insert(ch) }
                                    else if session.selectedChannels.count > 1 { session.selectedChannels.remove(ch) }
                                }))
                            .toggleStyle(.button).controlSize(.small)
                        }
                        Meter(left: session.inputPeak, right: session.inputPeak).padding(.leading, 6)
                    }
                    Toggle("Send live into \(session.peerName.nilIfEmpty ?? "the host")'s DAW (they record me on a track)", isOn: $session.sendLiveInput)
                    if let routing = session.myRouting {
                        Text(routing).font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Send my MIDI controller to their DAW", isOn: $session.sendMIDI)
                    if session.sendMIDI {
                        Text(session.midiSources.isEmpty ? "No MIDI devices found. Plug one in."
                                                         : "Sending: " + session.midiSources.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Hear myself instantly, in time with the music", isOn: Binding(
                        get: { !(session.mixer.first { $0.id == "self" }?.muted ?? false) },
                        set: { session.setMixer("self", muted: !$0) }))
                    Text("Your input plays back on this Mac in a few ms, so you hear yourself on the beat with the music you're receiving. Turn this off if your interface's direct-monitor knob already does it.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let info = session.hostSyncInfo {
                        Label(info, systemImage: "metronome").font(.caption).foregroundStyle(Theme.purpleBright)
                    }
                    Text("Max 4 inputs are sent live. Takes record every selected input.").font(.caption2).foregroundStyle(.tertiary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Text("Jitter buffer: \(Int(session.bufferMs)) ms").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(session.guestHasControl ? "Release control" : "Request control") { session.toggleControl() }
            }
            TakeButton()
            FilesSection()
        }
    }
}

// MARK: - Shared pieces

struct TakeButton: View {
    @EnvironmentObject var session: SessionViewModel

    var body: some View {
        HStack {
            Button { session.toggleTake() } label: {
                Label(session.isRecordingTake ? "Stop take" : "Record lossless take",
                      systemImage: session.isRecordingTake ? "stop.circle.fill" : "record.circle")
            }
            .tint(.red).buttonStyle(.borderedProminent)
            Text(session.role == .host
                 ? "Every guest records on their own Mac (no network glitches, \(session.settings.takeFloat32 ? "32-bit float" : "24-bit")); the WAVs come to you, auto-placed via Logic's timecode."
                 : "Records your selected inputs on this Mac and sends the WAV to the host when you stop.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct FilesSection: View {
    @EnvironmentObject var session: SessionViewModel
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Takes & files").font(.headline)
            VStack(spacing: 4) {
                Image(systemName: "tray.and.arrow.down").font(.title2)
                Text("Drop stems, bounces or a whole Logic project here to send them")
                    .font(.callout)
                Button("Choose files…") { pick() }.controlSize(.small)
            }
            .frame(maxWidth: .infinity, minHeight: 90)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
            .background(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6]))
                .foregroundStyle(targeted ? Theme.purpleBright : Theme.border))
            .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                Task {
                    var urls: [URL] = []
                    for p in providers {
                        if let item = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier),
                           let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                            urls.append(url)
                        }
                    }
                    await MainActor.run { session.sendFiles(urls) }
                }
                return true
            }
            ForEach(session.transfers) { TransferRow(item: $0) }
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { session.sendFiles(panel.urls) }
    }
}

struct TransferRow: View {
    let item: TransferItem

    var body: some View {
        HStack(alignment: .top) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.callout.bold()).lineLimit(1)
                Text("\(item.incoming ? "from" : "to") \(item.peerName.nilIfEmpty ?? "peer")").font(.caption).foregroundStyle(.secondary)
                if !item.detail.isEmpty { Text(item.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                if case .transferring(let p) = item.status { ProgressView(value: p).frame(maxWidth: 240) }
                if case .failed(let reason) = item.status { Text(reason).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if let url = item.url, case .done = item.status {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        .padding(10)
        .card(radius: 10)
    }

    @ViewBuilder private var icon: some View {
        switch item.status {
        case .recording: Image(systemName: "record.circle.fill").foregroundStyle(.red)
        case .transferring: Image(systemName: item.incoming ? "arrow.down.circle" : "arrow.up.circle").foregroundStyle(.blue)
        case .done(let placed): Image(systemName: placed ? "checkmark.seal.fill" : "checkmark.circle").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.orange)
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
            .frame(height: code.count > 120 ? 64 : 22)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                copied = true
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surfaceRaised))
    }
}

struct PasteBox: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        HStack(alignment: .top) {
            TextEditor(text: $text)
                .font(.system(.caption, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surfaceRaised))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
                .frame(height: 60)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty { Text(placeholder).foregroundStyle(.tertiary).padding(6).allowsHitTesting(false) }
                }
            Button("Paste") { text = NSPasteboard.general.string(forType: .string) ?? "" }
        }
    }
}
