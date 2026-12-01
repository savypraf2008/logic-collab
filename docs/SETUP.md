# Developer setup

## Requirements

- macOS 14+ (Apple Silicon or Intel), Xcode 16+
- `brew install xcodegen`

## Build & run

```bash
./scripts/bootstrap.sh          # resolve packages, generate LogicCollab.xcodeproj, run tests
open LogicCollab.xcodeproj      # run the LogicCollab scheme
```

`LogicCollab.xcodeproj` is generated from `project.yml`; edit that, not the project.

## Tests

```bash
cd Packages/CollabKit && swift test
```

- `CollabProtocolTests`: packets, invite codes, BWF writer, MTC decoding, sender continuity, player rendering through Core Audio.
- `TransportTests/LoopbackTests`: a full host+guest session over real WebRTC in one process (handshake, control, video, 300 DAW packets, 3 MB file). It runs ICE on the loopback adapter, because the macOS firewall silently drops inbound UDP to test runners. If you run tests from a sandboxed shell, run them unsandboxed.

## Full app self-test

```bash
xcodebuild -project LogicCollab.xcodeproj -scheme LogicCollab -derivedDataPath build/DerivedData build
build/DerivedData/Build/Products/Debug/LogicCollab.app/Contents/MacOS/LogicCollab --self-test
```

Runs a real host and three guests inside the app, through the app's own session code over real WebRTC, and prints PASS/FAIL for every feature (39 checks): codes, screen, DAW audio, multi-guest + voice relay, control handoff, live input routing + delay lock, MIDI port, studio sync, cameras, mixer, files and project folders, lossless takes placed from MTC, permanent rooms (over the internet), updater, leaving. Only device edges (mic, camera, screen capture, mouse injection, BlackHole reads) are replaced by silent test signals; nothing on the Mac is touched and test files go to a temp folder. Exit code 0 = all passed.

## Signing certificate (keeps users' permissions across updates)

Releases are signed with a free, self-made code-signing certificate named **Logic Collab Signing** in the release Mac's login keychain. macOS ties Screen Recording, Microphone, Camera and Accessibility grants to the signing certificate, so as long as every release uses the **same** certificate, users grant permissions once and keep them through updates. The in-app updater also refuses any update not signed by it.

- `scripts/package.sh` uses it automatically (override with `LOGICCOLLAB_SIGN_IDENTITY`), and falls back to ad-hoc with a warning if it's missing.
- **Back it up:** Keychain Access ▸ login ▸ My Certificates ▸ "Logic Collab Signing" ▸ Export as .p12 with a strong password, and store it somewhere safe (not in git). Losing it means every user re-grants permissions after the next update, and auto-update's certificate check would reject builds signed with a new one.
- To create it on a fresh machine: a self-signed X.509 certificate with Extended Key Usage = Code Signing, imported into the login keychain with access for `/usr/bin/codesign`.

## Make a build to send someone

```bash
./scripts/package.sh            # → dist/LogicCollab-<version>.zip (universal, ad-hoc signed)
```

Bump `MARKETING_VERSION` in `project.yml` for each release. Publishing it as the latest GitHub Release makes it appear in everyone's in-app update banner. Share via any file host, or a GitHub Release:

```bash
gh release create v0.1.0 dist/LogicCollab-0.1.0.zip --title "Logic Collab 0.1.0" --notes "First test build"
```

(A **private** repo's releases are only downloadable by collaborators: add your tester as one, make the repo public, or send the zip directly.)

## Optional: TURN for strict networks

Most home connections connect with STUN alone. Campus/office Wi-Fi, VPNs and some mobile carriers (CGNAT) need a TURN relay. Free options: some hosted TURN providers have a small free monthly tier (check current limits), or run [coturn](https://github.com/coturn/coturn) on an always-free cloud VM. Enter the URL/username/credential in **Settings ▸ Network** on both Macs.

## Upgrading to notarized builds later ($99/yr)

Set `DEVELOPMENT_TEAM`, switch `CODE_SIGN_IDENTITY` to "Developer ID Application", set `ENABLE_HARDENED_RUNTIME: YES` (add `com.apple.security.cs.disable-library-validation` if needed), then `xcrun notarytool submit … --wait` and `xcrun stapler staple`. Recipients then open it with a normal double-click.
