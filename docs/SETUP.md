# Setup

## Requirements

- macOS 14 Sonoma or newer (ScreenCaptureKit audio capture needs 13+, we target 14 for SwiftUI APIs), Apple Silicon recommended
- Xcode 16+ (Swift 5.10+)
- Homebrew: `brew install xcodegen node`

## First-time setup

```bash
git clone <your-repo-url> Logic_Collab
cd Logic_Collab
./scripts/bootstrap.sh
```

`bootstrap.sh` resolves Swift packages (downloads the prebuilt `WebRTC.xcframework`), generates `LogicCollab.xcodeproj` from `project.yml`, and installs the signaling server's dependencies.

## Running locally (two Macs, or one Mac for UI work)

1. Start the signaling relay:
   ```bash
   cd signaling && npm start
   ```
2. Open `LogicCollab.xcodeproj`, run the **LogicCollab** scheme.
3. For a second machine, point it at your relay:
   ```bash
   LOGICCOLLAB_SIGNALING=ws://<host-ip>:8787 open build/DerivedData/Build/Products/Debug/LogicCollab.app
   ```

## macOS permissions (Host)

Granted per-binary in **System Settings → Privacy & Security**:

| Permission | Why | When it's requested |
|---|---|---|
| Screen & System Audio Recording | ScreenCaptureKit video + DAW audio | First "Host a session" |
| Accessibility | Inject guest mouse/keyboard, host-override event tap | First time you grant guest control |
| Microphone | Talkback | First unmute |
| Camera | Optional webcam | First camera toggle |

> Rebuilding with a different signature makes TCC forget grants. For a stable dev identity, set `DEVELOPMENT_TEAM` in `project.yml` and use "Apple Development" signing instead of ad-hoc.

## Internet connectivity (different Wi-Fi networks)

- **STUN** (public Google/Cloudflare servers) handles most home/office NATs.
- **TURN** is required for symmetric NATs, campus/corporate Wi-Fi, and some mobile hotspots. Options:
  - Self-host [coturn](https://github.com/coturn/coturn) on a small VPS, or
  - A hosted TURN provider's free tier.
  
  Then start the relay with:
  ```bash
  TURN_URLS="turn:turn.example.com:3478?transport=udp,turns:turn.example.com:5349" \
  TURN_USERNAME=user TURN_CREDENTIAL=secret npm start
  ```
- Deploy the relay anywhere that supports WebSockets (Fly.io, Render, a VPS). It carries only a few KB per session.

## Distribution

The app is **not sandboxed** (required for `CGEvent` injection), so it ships outside the Mac App Store:

1. Set `DEVELOPMENT_TEAM` and switch `CODE_SIGN_IDENTITY` to "Developer ID Application".
2. Archive a universal Release build.
3. `xcrun notarytool submit LogicCollab.zip --keychain-profile <profile> --wait`
4. `xcrun stapler staple LogicCollab.app`, then ship a DMG.
