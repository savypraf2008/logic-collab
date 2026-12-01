# Roadmap

## Done
- [x] **M0 – Scaffold**: modules, XcodeGen app, tests.
- [x] **M1 – Serverless connect**: copy/paste invite + response codes, STUN, optional TURN.
- [x] **M2 – Screen share**: ScreenCaptureKit 60 FPS → H.264 → guest viewer (own app excluded from capture).
- [x] **M3 – DAW audio**: lossless PCM 16/24-bit or 32-bit float over an unreliable data channel, host-clock timestamps, adaptive jitter buffer.
- [x] **M4 – Talkback**: mic both ways with echo cancellation, mute, push-to-talk; guest↔guest voice relay.
- [x] **M5 – Remote control**: mouse/scroll/keys incl. shortcuts, give/request/release, host override, stuck-modifier release.
- [x] **M6 – Remote takes**: guest-side 24-bit/32-bit float WAV, reliable transfer, MTC-based BWF placement in Logic.
- [x] **M7 – Free distribution**: universal ad-hoc signed zip + recipient instructions.
- [x] **M8 – Live into Logic**: each guest's inputs (up to 4) on their own BlackHole 16ch inputs at a locked delay; guest MIDI controllers as Logic MIDI ports.
- [x] **M9 – Multi-person & rooms**: host + 4 guests; permanent rooms with a fixed shareable link (encrypted rendezvous).
- [x] **M10 – Studio tools**: mixer with mute/solo/meters, drag-and-drop stems and projects, black/purple UI.
- [x] **M11 – Cameras**: webcams both ways, grid window, picture-in-picture.
- [x] **M12 – In-sync monitoring**: guests hear themselves instantly on the music; host studio sync lines up Logic and guests, one-click / ⌃⌥⌘Y toggle; audio engines auto-recover from device reconfiguration.

## Next
- [ ] **Field test** with a remote partner: tune jitter-buffer defaults and the placement offset; collect real RTT/bandwidth numbers.
- [ ] Turn on GitHub Pages so `room.html` links work in a browser.
- [ ] Share a single window (Logic only) instead of the whole display; multi-display picker.
- [ ] Output-device picker for the guest; headphone device picker for the host's synced mix.
- [ ] Clock-drift correction for long takes (resample guest take to the host-clock rate).
- [ ] Reconnect without new codes (ICE restart over the control channel).
- [ ] Optional compressed DAW mode (AAC/Opus) for slow links.
