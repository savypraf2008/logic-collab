#!/usr/bin/env bash
# Builds a free, shareable copy of Logic Collab:
#   dist/LogicCollab-<version>.zip  (universal: Apple Silicon + Intel)
#
# Signed with the free, self-made "Logic Collab Signing" certificate from the
# login keychain (no $99 Apple Developer account). Because every release is
# signed by the same certificate, macOS keeps Screen Recording / Microphone /
# Accessibility permissions across updates. Recipients still approve the app
# once in System Settings on first launch (it isn't notarized).
#
# The certificate must be the SAME for every release. Back it up from Keychain
# Access (export "Logic Collab Signing" as .p12) and never commit it to git.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(grep MARKETING_VERSION project.yml | head -1 | sed -E 's/.*"(.*)".*/\1/')
DERIVED=build/ReleaseDerivedData
APP="$DERIVED/Build/Products/Release/LogicCollab.app"
OUT=dist/LogicCollab-$VERSION
rm -rf "$OUT" "$OUT.zip"
mkdir -p "$OUT"

echo "→ Generating project…"
xcodegen generate --quiet

echo "→ Building universal Release…"
xcodebuild -project LogicCollab.xcodeproj -scheme LogicCollab -configuration Release \
  -derivedDataPath "$DERIVED" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=YES build -quiet

IDENTITY="${LOGICCOLLAB_SIGN_IDENTITY:-Logic Collab Signing}"
if security find-identity -p codesigning 2>/dev/null | grep -q "\"$IDENTITY\""; then
  echo "→ Signing with \"$IDENTITY\" (inside-out)…"
else
  echo "⚠️  Signing identity \"$IDENTITY\" not found: falling back to ad-hoc."
  echo "   Users will have to re-grant permissions after installing this build."
  IDENTITY="-"
fi
find "$APP/Contents/Frameworks" -maxdepth 1 -name "*.framework" -exec codesign --force --sign "$IDENTITY" {} \;
codesign --force --sign "$IDENTITY" --entitlements App/LogicCollab.entitlements "$APP"
codesign --verify --deep --strict "$APP"
codesign -dr - "$APP" 2>&1 | grep designated
lipo -info "$APP/Contents/MacOS/LogicCollab"

ditto "$APP" "$OUT/Logic Collab.app"
cp docs/RECIPIENT_README.txt "$OUT/READ ME FIRST.txt"
(cd dist && ditto -c -k --keepParent "LogicCollab-$VERSION" "LogicCollab-$VERSION.zip")
rm -rf "$OUT"

# Keep build products out of Spotlight / "Open With" so the Mac only ever
# knows about the one installed copy.
touch build/.metadata_never_index
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
find build -maxdepth 6 -name "*.app" -prune -exec "$LSREG" -u {} \; 2>/dev/null || true

echo
echo "✓ dist/LogicCollab-$VERSION.zip ($(du -h "dist/LogicCollab-$VERSION.zip" | cut -f1))"
echo "  Send it with Google Drive, Dropbox, WeTransfer, a GitHub Release, etc."
