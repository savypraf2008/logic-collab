# Logic Collab

Free, lightweight, peer-to-peer music collaboration for macOS. One Mac hosts the DAW (e.g. Logic Pro); a collaborator anywhere on the internet sees the screen at 60 FPS, hears the stereo mix at full quality, talks back over a separate voice/video channel, and can take turns driving the mouse and keyboard.

**Status:** M0 scaffold — modules compile, protocol is tested, app shell + signaling relay run. See [docs/ROADMAP.md](docs/ROADMAP.md).

## Stack

Native **Swift / SwiftUI** + **ScreenCaptureKit** + **Google libwebrtc** (prebuilt XCFramework via SwiftPM) + **CoreGraphics `CGEvent`**, with a ~80-line **Node `ws`** signaling relay. Why not Electron: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Quick start

```bash
brew install xcodegen node
./scripts/bootstrap.sh
cd signaling && npm start     # terminal 1
open LogicCollab.xcodeproj    # run the LogicCollab scheme
```

Full details, permissions, TURN and notarization: [docs/SETUP.md](docs/SETUP.md).

## Layout

```
Logic_Collab/
├── project.yml                  # XcodeGen spec → LogicCollab.xcodeproj (generated, git-ignored)
├── App/
│   └── Sources/
│       ├── LogicCollabApp.swift     # @main, lobby window + floating control bar window
│       ├── SessionViewModel.swift   # session state, signaling, control handoff
│       ├── LobbyView.swift          # host / join by room code
│       └── ControlBarView.swift     # status, ping, mic/cam, control lock, DAW/voice volume
├── Packages/CollabKit/          # Swift package — all real logic lives here, testable with `swift test`
│   ├── Sources/
│   │   ├── CollabProtocol/      # Codable signaling + control messages, room codes, Opus SDP munging
│   │   ├── HostCapture/         # ScreenCaptureKit 60 FPS video + 48 kHz stereo system audio
│   │   ├── RemoteInput/         # CGEvent injector, Accessibility permission, host-override event tap
│   │   └── Transport/           # WebRTC factories, PeerSession, screen video source, signaling client
│   └── Tests/
├── signaling/                   # Node WebSocket room relay (SDP/ICE only, no media)
├── Drivers/                     # Phase 2: virtual input HAL plug-in
├── scripts/bootstrap.sh
└── docs/                        # ARCHITECTURE, SETUP, ROADMAP
```

## Feature map

| Feature | Where |
|---|---|
| P2P over the internet (STUN/TURN, room code / `logiccollab://join/CODE` link) | `Transport/`, `signaling/`, `CollabProtocol/RoomCode.swift` |
| Stereo DAW audio, AEC/AGC/NS off, 510 kbps Opus | `HostCapture/`, `Transport/WebRTCFactory.swift`, `CollabProtocol/SDPMunger.swift` |
| Separate talkback voice/video, mute, push-to-talk | `Transport/PeerSession.swift` (`talkback` channel), `ControlBarView` |
| 60 FPS screen share (display or Logic Pro only) | `HostCapture/ScreenAudioCapture.swift`, `Transport/ScreenVideoSource.swift` |
| Remote mouse/keyboard with take/release + host override | `RemoteInput/`, `SessionViewModel` |
| Guest audio → host recording (phase 2) | `Drivers/`, roadmap M7–M8 |
