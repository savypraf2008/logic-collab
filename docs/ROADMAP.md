# Roadmap

- [x] **M0 – Scaffold**: modules, XcodeGen app, tests.
- [x] **M1 – Serverless connect**: copy/paste invite + response codes, STUN, optional TURN.
- [x] **M2 – Screen share**: ScreenCaptureKit 60 FPS main display → H.264 → guest viewer window (own app excluded from capture).
- [x] **M3 – DAW audio**: lossless PCM24/16 over unreliable data channel, host-clock timestamps, adaptive jitter buffer, guest DAW volume + meters.
- [x] **M4 – Talkback**: mic both ways with echo cancellation, mute, push-to-talk, voice volume.
- [x] **M5 – Remote control**: mouse/scroll/keys incl. shortcuts, request/grant/release, host override, stuck-modifier release.
- [x] **M6 – Remote takes**: guest-side 24-bit WAV recording from any interface, reliable transfer, MTC-based BWF placement in Logic.
- [x] **M7 – Free distribution**: universal ad-hoc signed zip + recipient instructions.
- [ ] **Field test** with a remote partner: tune jitter buffer defaults and the placement offset; collect real RTT/bandwidth numbers.
- [ ] Share a single window (Logic only) instead of the whole display; multi-display picker.
- [ ] Webcam video (both ways).
- [ ] Output-device picker for the guest; separate monitor mix.
- [ ] Clock-drift correction for long takes (resample guest take to the host-clock rate).
- [ ] Reconnect without new codes (ICE restart over the control channel).
- [ ] Optional compressed DAW mode (AAC/Opus) for slow links.
- [ ] Live guest input straight into Logic via a virtual audio device (see `Drivers/`).
