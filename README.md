# Logic Collab

Free, peer-to-peer music collaboration for Logic Pro on macOS. The host shares their Logic screen and **lossless** DAW audio; a collaborator anywhere (India, Australia, next door) listens, talks back, can drive the host's Mac, and **records takes in full quality on their own Mac that land in the right spot on the host's Logic timeline**.

No servers, no accounts, no subscriptions: two people swap a pair of text codes over any chat app and connect directly.

## Get it

- **Using it**: get `LogicCollab-x.y.z.zip` from whoever builds it and follow `READ ME FIRST.txt` inside. Full guide: [docs/USER_GUIDE.md](docs/USER_GUIDE.md).
- **Building it**: `brew install xcodegen && ./scripts/bootstrap.sh`, then `./scripts/package.sh` to make the shareable zip. See [docs/SETUP.md](docs/SETUP.md).

## What works

| | |
|---|---|
| Connect | Copy/paste invite + response codes (no server), STUN, optional TURN |
| Screen | ScreenCaptureKit 60 FPS → H.264, guest viewer window |
| DAW audio | Lossless 24-bit (or 16-bit) PCM, adaptive jitter buffer, separate DAW/voice volume |
| Talkback | Mic both ways with echo cancellation, mute, push-to-talk |
| Remote control | Mouse, scroll, keyboard + shortcuts; request/grant; host's mouse instantly takes over |
| Live into Logic | Guest's interface streams losslessly into the host's Logic via BlackHole, at a locked, displayed delay |
| Remote takes | Guest records 24-bit WAV from their interface → auto-sent to host → BWF-stamped from Logic's MTC for *Move to Recorded Position* |
| Distribution | Universal (Apple Silicon + Intel) ad-hoc signed zip, ~13 MB |

How it works, including why takes line up despite 300 ms of latency: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Layout

```
App/Sources/                 SwiftUI app: lobby/invite flow, session dashboard, control bar, viewer, settings
Packages/CollabKit/
  CollabProtocol/            messages, invite codes, audio packets, BWF writer, MTC decoder, host clock
  HostCapture/               ScreenCaptureKit video + system audio
  DAWAudio/                  DAW audio sender/player, take recorder, device list, MTC listener
  RemoteInput/               CGEvent injection, Accessibility, host-override tap
  Transport/                 WebRTC peer connection, data channels, screen video source
  Tests/                     unit tests + full host↔guest loopback over real WebRTC
scripts/                     bootstrap.sh, package.sh
docs/                        USER_GUIDE, ARCHITECTURE, SETUP, ROADMAP, RECIPIENT_README
```
