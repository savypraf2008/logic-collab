# Architecture

## Constraints

- **$0 to run and distribute.** No servers, no Apple Developer membership, no paid relays.
- Partners are intercontinental (e.g. US ↔ India / Australia): 150–350 ms round trips, so playing in real-time sync is impossible. The design goal is **monitoring + lossless recording with correct placement**, not jamming.

## Stack: native Swift

ScreenCaptureKit → IOSurface frames → VideoToolbox H.264 (zero copy). One small binary (13 MB universal zip) with all macOS permissions belonging to it. Electron would add 200+ MB, more RAM next to Logic, and permissions split across helper processes. See git history for the full comparison.

## One peer connection, everything on it

```
HOST Mac                                                      GUEST Mac
─────────────────────────────────                             ─────────────────────────────────
Logic Pro
  │ screen + system audio
ScreenCaptureKit ──► screen video track ═══ H.264 RTP ═══════► RTCMTLNSVideoView (viewer window)
   (excludes our own app)
               └──► DAWAudioSender ════ "daw-audio" data ch ══► DAWAudioPlayer (jitter buffer, host-time ring)
                     PCM24/16, host-clock timestamps                │
InputInjector (CGEvent) ◄════════ "control" data ch ═══════════ InputCaptureView (mouse/keys)
HostOverrideMonitor (event tap)                                    │
Mic ◄═════════════════════ talkback audio track (AEC/NS/AGC) ═════► Mic
TakeInbox ◄══════════════ "files" data ch (reliable) ══════════ TakeRecorder (24-bit WAV, native rate)
  └─ MTCListener (Logic MTC via IAC) → BWF timestamp
```

### Serverless connection

Instead of a signaling server, each side waits for ICE gathering to finish and exports its complete SDP (with candidates) as a compressed text code (`InviteCode`: zlib + base64url, ~1.8 KB). Users swap two codes over any chat app. STUN (public Google/Cloudflare servers) handles typical home NATs; an optional user-supplied TURN server handles strict ones.

### Why DAW audio uses a data channel instead of a WebRTC audio track

The macOS build of libwebrtc doesn't expose a custom audio-device API, so a WebRTC audio track can only carry the mic, through voice processing and Opus. Sending DAW audio as **raw PCM on an unordered, zero-retransmit data channel** gives:

- **Lossless audio**: 24-bit PCM ≈ 2.3 Mbit/s or 16-bit ≈ 1.5 Mbit/s. No codec, no AGC/NS/AEC.
- **Our own timestamps**, which take alignment depends on.
- Packets ≤ ~1 KB (160 frames) so each fits in one SCTP chunk; a lost packet is 3.3 ms of silence, not a stall.

Talkback stays on a normal WebRTC audio track so voices get echo cancellation.

### Host-clock timeline (the key idea)

ScreenCaptureKit, Core Audio and CoreMIDI all timestamp with the same Mach host clock.

1. **Host**: every DAW audio packet carries the host-clock time of its first sample (`DAWAudioSender` keeps it sample-continuous despite timestamp jitter).
2. **Guest**: `DAWAudioPlayer` writes packets into a ring buffer indexed by *host* sample time and renders at `guestTime − offset`. Gaps (Logic stopped, packet loss) are silence and never shift the timeline. The offset grows on late packets and shrinks slowly when there's spare buffer, to handle network jitter and clock drift.
3. **Guest records**: `TakeRecorder` stamps the first mic sample with the host time of the DAW audio audible at that instant (input/output latencies included).
4. **Host places**: `MTCListener` decodes Logic's MIDI Time Code from the IAC bus and maps host time to Logic's SMPTE position (extrapolating back if the guest hit record before Logic played). That becomes the WAV's BWF `TimeReference`, which Logic uses for *Move to Recorded Position*.

Network latency cancels out: the take is aligned to what the guest *heard*, wherever it was in the network pipe.

**Known limits**: residual error of a few ms from reported device latencies and MTC quarter-frame resolution (adjustable offset in Settings). The guest's interface clock isn't resampled to the host's, which adds ~1 ms of drift per minute at 20 ppm.

### Remote control

Guest sends normalized (0…1) coordinates + virtual key codes + modifiers over the reliable `control` channel. Host maps them to the main display and posts `CGEvent`s marked with a sentinel in `eventSourceUserData`. A listen-only event tap revokes control on any *unmarked* host input. Requires Accessibility and **no App Sandbox**, so no Mac App Store.

## Distribution without paying Apple

Universal build (`scripts/package.sh`) signed with a self-made "Logic Collab Signing" certificate (stable designated requirement, so privacy permissions survive updates), hardened runtime off. Recipients approve once via *Privacy & Security ▸ Open Anyway*. Costs: TCC permissions reset on every new build, and each Mac shows a firewall prompt that must be allowed. Upgrading later to Developer ID + notarization ($99/yr) removes all of that with no code changes.
