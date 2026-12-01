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

## Make a build to send someone

```bash
./scripts/package.sh            # → dist/LogicCollab-<version>.zip (universal, ad-hoc signed)
```

Bump `MARKETING_VERSION` in `project.yml` for each release. Share via any file host, or a GitHub Release:

```bash
gh release create v0.1.0 dist/LogicCollab-0.1.0.zip --title "Logic Collab 0.1.0" --notes "First test build"
```

(A **private** repo's releases are only downloadable by collaborators: add your tester as one, make the repo public, or send the zip directly.)

## Optional: TURN for strict networks

Most home connections connect with STUN alone. Campus/office Wi-Fi, VPNs and some mobile carriers (CGNAT) need a TURN relay. Free options: some hosted TURN providers have a small free monthly tier (check current limits), or run [coturn](https://github.com/coturn/coturn) on an always-free cloud VM. Enter the URL/username/credential in **Settings ▸ Network** on both Macs.

## Upgrading to notarized builds later ($99/yr)

Set `DEVELOPMENT_TEAM`, switch `CODE_SIGN_IDENTITY` to "Developer ID Application", set `ENABLE_HARDENED_RUNTIME: YES` (add `com.apple.security.cs.disable-library-validation` if needed), then `xcrun notarytool submit … --wait` and `xcrun stapler staple`. Recipients then open it with a normal double-click.
