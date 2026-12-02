import AppKit
import SwiftUI
import WebRTC

/// Everyone's webcam in a grid, plus my own preview.
struct CamerasWindow: View {
    @EnvironmentObject var session: SessionViewModel

    private var tiles: [(id: String, name: String, track: RTCVideoTrack?, on: Bool)] {
        var t = session.remoteCameras.keys.sorted().map { id in
            (id, session.cameraName(for: id), session.remoteCameras[id], session.remoteCameraOn[id] ?? false)
        }
        t.append(("me", "You", session.localCameraTrack, session.cameraOn))
        return t
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Cameras").font(.title3.weight(.heavy)).foregroundStyle(Theme.purpleBright)
                Spacer()
                CameraPicker()
                Toggle(isOn: $session.cameraOn) { Label("My camera", systemImage: "video.fill") }
                    .toggleStyle(.switch)
            }
            if session.phase == .lobby {
                Text("Preview your camera here before you join. Switching cameras during a session is instant.")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
            }
            let columns = [GridItem(.adaptive(minimum: 260), spacing: 12)]
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(tiles, id: \.id) { tile in
                        VideoTile(track: tile.on ? tile.track : nil, name: tile.name, mirrored: tile.id == "me")
                            .aspectRatio(16 / 9, contentMode: .fit)
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 320, minHeight: 240)
        .themedWindow()
    }
}

/// One video with a name label; shows a placeholder when the camera is off.
struct VideoTile: View {
    let track: RTCVideoTrack?
    let name: String
    var mirrored = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 12).fill(Theme.surfaceRaised)
            if let track {
                VideoTrackView(track: track)
                    .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "video.slash.fill").font(.title2).foregroundStyle(Theme.purple)
                    Text("Camera off").font(.caption).foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(name)
                .font(.caption.bold())
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color.black.opacity(0.6)))
                .padding(8)
        }
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.purple.opacity(track == nil ? 0.2 : 0.6)))
    }
}

/// Renders a WebRTC video track aspect-fit (no stretching).
struct VideoTrackView: NSViewRepresentable {
    let track: RTCVideoTrack

    func makeNSView(context: Context) -> AspectVideoView {
        let v = AspectVideoView()
        v.attach(track)
        return v
    }

    func updateNSView(_ v: AspectVideoView, context: Context) { v.attach(track) }

    static func dismantleNSView(_ v: AspectVideoView, coordinator: ()) { v.detach() }
}

final class AspectVideoView: NSView, RTCVideoViewDelegate {
    private let video = RTCMTLNSVideoView(frame: .zero)
    private weak var track: RTCVideoTrack?
    private var videoSize = CGSize(width: 16, height: 9)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        video.delegate = self
        addSubview(video)
    }

    required init?(coder: NSCoder) { fatalError() }

    func attach(_ t: RTCVideoTrack) {
        guard t !== track else { return }
        track?.remove(video)
        t.add(video)
        track = t
    }

    func detach() { track?.remove(video) }

    func videoView(_ videoView: RTCVideoRenderer, didChangeVideoSize size: CGSize) {
        DispatchQueue.main.async {
            self.videoSize = size
            self.needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        guard videoSize.width > 0, videoSize.height > 0 else { video.frame = bounds; return }
        let s = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let w = videoSize.width * s, h = videoSize.height * s
        video.frame = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }
}

/// Host: the studio sync switch.
struct StudioSyncPanel: View {
    @EnvironmentObject var session: SessionViewModel

    var body: some View {
        GroupBox("Studio sync: hear guests and the music together") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    SyncPill()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.studioSync
                             ? "You hear Logic and every guest lined up\(session.syncDelayMs.map { ", \($0) ms behind live" } ?? "")."
                             : session.routingReady ? "You hear Logic live; guests arrive late." : "Needs a one-time Logic setting.")
                            .font(.callout)
                        Text("Toggle any time: the button, Session ▸ Studio Sync, or **\(GlobalHotKey.studioSyncLabel)** from inside Logic (you'll hear a click).")
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button(session.routingReady ? "Setup…" : "Set up (1 min)") { session.showSyncSetup = true }
                }
                if session.studioSync {
                    Text("Logic's transport and knobs are heard ~\(session.syncDelayMs ?? 400) ms late while it's on, so switch it off for detailed editing.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .sheet(isPresented: $session.showSyncSetup) { SyncSetupSheet().environmentObject(session) }
    }
}

/// One-time setup: Logic ▸ Output Device = BlackHole 2ch.
struct SyncSetupSheet: View {
    @EnvironmentObject var session: SessionViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set up studio sync").font(.title2.weight(.heavy)).foregroundStyle(Theme.purpleBright)
            Text("Do this once. Afterwards studio sync is a single click or \(GlobalHotKey.studioSyncLabel).")
                .foregroundStyle(Theme.textSecondary)

            step(1, "In Logic: **Logic Pro ▸ Settings ▸ Audio ▸ Devices**")
            step(2, "Set **Output Device** to **BlackHole 2ch**. Logic Collab then plays Logic for you whenever it's open (in a session or not), on the device you pick below. If you quit Logic Collab, set Logic's output back to your interface.")
            step(3, "Set **Input Device** to **BlackHole 16ch** (guests' live inputs), or an Aggregate Device with your interface + BlackHole 16ch.")
            step(4, "Click the button below, then press Play in Logic. The meter should move.")

            if session.routingReady {
                Picker("Play Logic through", selection: Binding(get: { AppSettings.shared.logicOutputName }, set: { session.setLogicOutput($0) })) {
                    Text("Mac sound output").tag("")
                    ForEach(session.logicOutputChoices, id: \.self) { Text($0).tag($0) }
                }
                .frame(maxWidth: 360)
                HStack {
                    Text("Logic → app:").font(.callout)
                    Meter(left: session.routingMeter, right: session.routingMeter).frame(width: 160)
                    Text(session.routingHasSignalRecently ? "receiving ✓" : "no sound yet, press Play in Logic")
                        .font(.caption).foregroundStyle(session.routingHasSignalRecently ? Color.green : Theme.textSecondary)
                }
                Text("Hearing Logic twice (a slight echo)? Logic's output is still on your speakers. Set it to BlackHole 2ch.")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
            }

            HStack {
                if session.routingReady {
                    Button("Stop routing Logic through the app", role: .destructive) { session.disableRouting() }
                }
                Spacer()
                Button("Close") { dismiss() }
                if !session.routingReady {
                    Button("Done: route Logic through the app") { session.enableRouting(); session.showSyncSetup = true }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(session.studioSync ? "Studio sync is on" : "Turn studio sync on") {
                        if !session.studioSync { session.toggleStudioSync() }
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.studioSync)
                }
            }
        }
        .padding(24)
        .frame(width: 560)
        .themedWindow()
    }

    private func step(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.caption.bold()).frame(width: 22, height: 22).background(Circle().fill(Theme.purple))
            Text(text)
        }
    }
}

/// Which webcam to use. Remembered between launches.
struct CameraPicker: View {
    @EnvironmentObject var session: SessionViewModel

    var body: some View {
        Picker(selection: Binding(get: { session.selectedCameraID }, set: { session.selectCamera($0) })) {
            if session.cameraDevices.isEmpty { Text("No camera found").tag("") }
            ForEach(session.cameraDevices) { cam in
                Text(cam.name).tag(cam.id)
            }
        } label: {
            Image(systemName: "web.camera")
        }
        .frame(maxWidth: 260)
        .help("Choose camera")
        .onAppear { session.refreshCameras() }
    }
}

/// Shown while Logic's output is routed through the app.
struct LogicRoutingCard: View {
    @EnvironmentObject var session: SessionViewModel
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.wave.2.fill").foregroundStyle(Theme.purpleBright)
            VStack(alignment: .leading, spacing: 2) {
                Text("Logic is playing through Logic Collab").font(.callout.bold())
                Text(session.routingHasSignalRecently ? "Sound arriving from Logic ✓" : "Waiting for sound: press Play in Logic")
                    .font(.caption).foregroundStyle(session.routingHasSignalRecently ? Color.green : Theme.textSecondary)
            }
            Meter(left: session.routingMeter, right: session.routingMeter).frame(width: 90)
            Spacer()
            Picker("Hear it on", selection: Binding(get: { settings.logicOutputName }, set: { session.setLogicOutput($0) })) {
                Text("Mac sound output").tag("")
                ForEach(session.logicOutputChoices, id: \.self) { Text($0).tag($0) }
            }
            .frame(maxWidth: 260)
            Button("Setup…") { session.showSyncSetup = true }
        }
        .padding(12)
        .card()
        .sheet(isPresented: $session.showSyncSetup) { SyncSetupSheet().environmentObject(session) }
    }
}
