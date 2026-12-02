# Logic Collab

Free, peer-to-peer music collaboration for Logic Pro on macOS. The host shares their Logic screen and **lossless** DAW audio; a collaborator anywhere (India, Australia, next door) listens, talks back, can drive the host's Mac, and **records takes in full quality on their own Mac that land in the right spot on the host's Logic timeline**.

No servers, no accounts, no subscriptions: swap a pair of text codes (or share a permanent room link) and connect directly. Up to 5 people, cameras on, everyone hearing the music and each other in time.

![Logic Collab](docs/screenshot-lobby.jpg)

## Get it

- **Using it**: download the latest zip from [Releases](https://github.com/savypraf2008/logic-collab/releases/latest) and follow `READ ME FIRST.txt` inside. In the app, **Help ▸ How to Use Logic Collab** has quick and detailed setup for hosts and guests. Full guide: [docs/USER_GUIDE.md](docs/USER_GUIDE.md).
- **Building it**: `brew install xcodegen && ./scripts/bootstrap.sh`, then `./scripts/package.sh` to make the shareable zip. See [docs/SETUP.md](docs/SETUP.md).

## What works

| | |
|---|---|
| Connect | Copy/paste codes, or **permanent rooms** with a fixed shareable link (encrypted rendezvous, no server of our own); STUN, optional TURN |
| People | Host + up to **4 guests**; guests hear each other's talkback via the host |
| Screen | ScreenCaptureKit 60 FPS → H.264, guest viewer window |
| DAW audio | **Automatic quality**: lossless 24/16-bit or **Opus 256k** on slow uploads, adapting live (screen bitrate yields first); bit-exact 32-bit float option |
| Mixer | Per-source level, **mute, solo**, meters |
| In-sync monitoring | Guests hear themselves instantly on the music; host **studio sync** plays Logic and every guest lined up (measured 0.00 ms apart), switched instantly with a button or **⌃⌥⌘Y** from inside Logic |
| Cameras | Webcams both ways for everyone, any camera (built-in, USB, iPhone, Iriun/Camo/OBS) switchable live, grid window + picture-in-picture |
| Talkback | Mic both ways with echo cancellation, mute, push-to-talk |
| Remote control | Mouse, scroll, keyboard + shortcuts; request/grant; host's mouse instantly takes over |
| Live into Logic | Each guest's interface inputs (up to 4 each) on their own BlackHole inputs, plus their **MIDI controller** as a Logic MIDI port, at one locked, displayed delay |
| Files | Drag-and-drop stems, bounces, whole Logic projects, either direction |
| Remote takes | Guests record 24-bit or 32-bit float WAV from their interface → auto-sent to host → BWF-stamped from Logic's MTC for *Move to Recorded Position* |
| Distribution | Universal (Apple Silicon + Intel) ad-hoc signed zip, ~13 MB |

Guests need only the app and headphones: no Logic, no BlackHole. Their interface and MIDI controller stream straight into the host's Logic.

Not included: DAW plug-in versions (VST3/AU/AAX). System audio capture already streams exactly what Logic outputs. AAX requires Avid's paid developer program.

**Tested:** 42 package tests (including hardware checks on BlackHole and a room rendezvous over the internet) plus a 46-check in-app self-test (`--self-test`) covering every feature end to end. See [docs/SETUP.md](docs/SETUP.md).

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
