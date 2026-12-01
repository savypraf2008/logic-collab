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
                Toggle(isOn: $session.cameraOn) { Label("My camera", systemImage: "video.fill") }
                    .toggleStyle(.switch)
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

/// Host: studio sync switch + the one-time Logic routing it needs.
struct StudioSyncPanel: View {
    @EnvironmentObject var session: SessionViewModel

    var body: some View {
        GroupBox("Studio sync: hear guests and the music together") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $session.studioSync) {
                    Text(session.studioSync
                         ? "On: you hear Logic and every guest lined up\(session.syncDelayMs.map { ", \($0) ms behind live" } ?? "")"
                         : "Off: you hear Logic live and guests late")
                }
                .toggleStyle(.switch)
                Text("Your guests' playing reaches you late. Studio sync delays *your* playback of Logic by the same amount, so the beat and their performance land together in your headphones, like they're in the room. Guests hear themselves instantly on their side.")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("One-time Logic setup for studio sync:").font(.caption.bold())
                    Text("• Settings ▸ Audio ▸ Devices ▸ **Output Device: BlackHole 2ch** (Logic goes silent; the app plays it back in sync)")
                    Text("• **Input Device: BlackHole 16ch** (guests' live inputs). Add your own interface via an Aggregate Device if you also record yourself.")
                    Text("• Your headphones = your Mac's normal sound output (the app plays the synced mix there).")
                    Text("• Transport reacts ~\(session.syncDelayMs ?? 400) ms late while it's on, so turn it off for detailed editing.")
                }
                .font(.caption).foregroundStyle(Theme.textSecondary)
            }
        }
    }
}
