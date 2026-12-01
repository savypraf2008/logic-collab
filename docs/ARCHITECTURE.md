# Architecture

## Stack decision: native Swift, not Electron

| Concern | Native Swift + ScreenCaptureKit + libwebrtc | Electron + Node/C++ addons |
|---|---|---|
| Screen capture | `SCStream` → IOSurface-backed NV12 `CVPixelBuffer` → VideoToolbox H.264 encoder. Zero copies, GPU path end to end. | Chromium's `desktopCapturer` (also SCK underneath now), but frames cross into a renderer; app-window filtering and 60 FPS tuning are limited. |
| DAW audio | SCK delivers float32 48 kHz stereo on the same clock as video. Fed straight into our own audio device module. | `getDisplayMedia` audio on macOS is limited; usually means a native addon + IPC anyway. |
| Audio processing control | Full control: separate peer connection factory with AEC/AGC/NS off, SDP munging for 510 kbps stereo Opus. | Constraints work, but the ADM is shared with Chromium's voice path. |
| Remote input | `CGEvent` posted in-process, event tap for host override. | Needs a native addon (e.g. nut.js / robotjs) + Accessibility on the Electron helper binaries (TCC attributes to the wrong process often). |
| Bundle size / RAM | ~25 MB app (WebRTC.xcframework is most of it), ~80–150 MB RAM. | 200+ MB app, 300–500 MB RAM — bad next to Logic Pro. |
| Packaging | One `.app`, Developer ID + notarization, universal binary. | Same requirements, plus multiple helper apps to sign and grant permissions to. |

**Verdict:** native Swift/SwiftUI. Lowest latency, lowest CPU next to a running DAW, and every macOS permission (Screen Recording, Accessibility, Microphone) belongs to one binary.

## Process & data flow

```
                       ┌──────────────── Signaling (WebSocket, JSON) ────────────────┐
                       │      only SDP + ICE candidates; tiny Node relay            │
                       ▼                                                            ▼
┌──────────────── HOST Mac ────────────────┐                  ┌──────────────── GUEST Mac ───────────────┐
│ Logic Pro                                │                  │                                          │
│   │ screen + system audio                │                  │                                          │
│   ▼                                      │  PeerConnection  │                                          │
│ ScreenCaptureKit ─► ScreenVideoSource ───┼═══ "daw" ═══════►│ RTCMTLNSVideoView (screen)               │
│        └─────────► DAW audio (raw ADM) ──┼═══  H.264 60fps  │ DAW audio  ─► volume slider              │
│                                          │     Opus 510k st │                                          │
│ InputInjector (CGEvent) ◄── control DC ◄─┼═══  data chan ◄══│ mouse/keyboard capture over video view   │
│ HostOverrideMonitor (event tap)          │                  │                                          │
│                                          │  PeerConnection  │                                          │
│ Mic (AEC/NS/AGC) + webcam ◄─────────────►┼═══ "talkback" ══►│ Mic + webcam ─► voice volume slider       │
└──────────────────────────────────────────┘                  └──────────────────────────────────────────┘
```

### Why two peer connections

libwebrtc binds one **audio device module (ADM)** per `RTCPeerConnectionFactory`, and voice processing (echo cancellation, AGC, noise suppression) lives in the ADM's capture path. Putting the DAW mix and the mic through the same ADM means either the music gets pumped by AGC/NS, or the voice gets no echo cancellation. So:

- **`daw` connection** — factory with a custom ADM (`DAWAudioDevice`, milestone M3) that pulls PCM from ScreenCaptureKit, processing disabled. Carries screen video and the control data channel. Host → Guest only (except control).
- **`talkback` connection** — default ADM, full voice processing. Bidirectional mic + optional webcam.

Both share the same signaling socket and ICE servers; messages are tagged with `MediaChannel`.

### Audio quality

- Capture: SCK at 48 kHz / float32 / stereo — no resampling before Opus.
- Codec: Opus forced to `stereo=1; maxaveragebitrate=510000; usedtx=0; cbr=1; ptime=10` by `SDPMunger`. At 510 kbps Opus is transparent for mixed music in blind tests; it's the highest-quality option libwebrtc's audio pipeline supports.
- **Lossless mode (later):** for true bit-exact monitoring, send 24-bit PCM (≈2.3 Mbps) or FLAC frames over an unordered, `maxRetransmits: 0` data channel with our own jitter buffer and `AVAudioEngine` playback. Costs bandwidth and some latency; keep Opus as the default.

### Latency budget (target ≈ 60–120 ms glass-to-ear, same region)

| Stage | Typical |
|---|---|
| SCK capture interval @ 60 fps | ≤ 16 ms |
| H.264 HW encode (VideoToolbox) | 3–8 ms |
| Network (one way, same continent) | 15–50 ms |
| WebRTC jitter buffer | 20–60 ms (adaptive) |
| Decode + present | 5–10 ms |

Audio runs on 10 ms Opus frames with the jitter buffer as the dominant term.

### Remote control

- Guest captures `NSEvent`s over the remote video view and sends `InputEvent`s with **normalized 0…1 coordinates** plus virtual key codes and modifiers over the reliable, ordered `control` data channel.
- Host `InputInjector` maps them onto the shared display/window rect and posts `CGEvent`s at `.cghidEventTap`, stamped with a marker in `eventSourceUserData`.
- `HostOverrideMonitor` is a listen-only `CGEventTap`. Any unmarked (i.e. physical) host input above a small movement threshold immediately revokes guest control.
- Both need the **Accessibility** permission, and the app **cannot be sandboxed** (sandboxed apps can't post events into other apps). That rules out the Mac App Store; distribute via Developer ID + notarization (free to download, $99/yr Apple Developer membership for signing).

### Phase 2: guest audio into the host's Logic

Two options, both in `Drivers/`:

1. **Virtual input device** — a Core Audio `AudioServerPlugIn` (HAL driver, same mechanism as BlackHole) named "Logic Collab Guest". The app writes the guest's received audio into it; in Logic you set an audio track's input to that device. Real-time, but subject to network latency (fine for overdubs if you nudge the region).
2. **Local lossless record + transfer** — guest records 24-bit WAV locally against the host's transport, then the file goes over a reliable data channel into a shared folder on the host. Sample-accurate, not real-time.

Option 2 is simpler and higher quality; do it first.
