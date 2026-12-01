#!/usr/bin/env bash
# One-time (and safe to re-run) project setup.
set -euo pipefail
cd "$(dirname "$0")/.."

need() { command -v "$1" >/dev/null || { echo "Missing $1 — install with: brew install $2"; exit 1; }; }
need xcodegen xcodegen
need xcodebuild "Xcode from the App Store"

echo "→ Resolving Swift packages (downloads WebRTC.xcframework)…"
(cd Packages/CollabKit && swift package resolve)

echo "→ Generating LogicCollab.xcodeproj…"
xcodegen generate

echo "→ Running unit tests…"
(cd Packages/CollabKit && swift test 2>&1 | tail -1)

echo
echo "Done. Next:"
echo "  open LogicCollab.xcodeproj   (run the LogicCollab scheme)"
echo "  ./scripts/package.sh          (make a zip to send someone)"
