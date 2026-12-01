# Roadmap

- [x] **M0 – Scaffold**: Swift package modules, XcodeGen app, signaling relay, protocol + unit tests.
- [ ] **M1 – Signaling end to end**: host/guest join a room, exchange `peerJoined`, ICE servers delivered from relay.
- [ ] **M2 – Screen share**: create `daw` `PeerSession`, start `ScreenAudioCapture`, pipe frames through `ScreenVideoSource`, render on guest with `RTCMTLNSVideoView`. App picker (Logic Pro vs. full display).
- [ ] **M3 – DAW audio**: custom `RTCAudioDevice` (`DAWAudioDevice`) fed by SCK PCM through a lock-free ring buffer; verify stereo + 510 kbps in `chrome://webrtc-internals`-equivalent stats. Guest DAW volume via `RTCAudioTrack` source volume.
- [ ] **M4 – Talkback**: `talkback` `PeerSession` with mic + webcam, mute, push-to-talk (global hotkey), voice volume.
- [ ] **M5 – Remote control**: guest-side `NSEvent` capture over the video view → `InputEvent`; take/release/grant flow; host override; key-repeat and stuck-modifier safety (release all on revoke).
- [ ] **M6 – Control bar polish**: audio level meters (from RTC stats `audioLevel`), device pickers (`AVCaptureDevice.DiscoverySession`, Core Audio output devices), ping display.
- [ ] **M7 – Phase 2 stems**: local 24-bit WAV record on guest + transfer over reliable data channel into a host folder.
- [ ] **M8 – Virtual input driver**: `AudioServerPlugIn` "Logic Collab Guest" device for live guest takes into Logic.
- [ ] **M9 – Ship**: Developer ID signing, notarization, DMG, Sparkle auto-update.
