#!/bin/bash
# Build the full Sano.app — menu-bar app + embedded WidgetKit extension + fan helper —
# via xcodegen + xcodebuild (Release). Output: ./Sano.app at the repo root.
#
# Two modes:
#   • DEVELOPMENT_TEAM set (env, or the gitignored ./signing.env): signed with your Apple
#     Development identity → widget + App Group + fan control are live.
#   • unset: ad-hoc signed, no Apple Developer account needed; those features stay gated.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"

DERIVED="$HERE/.build-xcode"
[ -f "$HERE/signing.env" ] && . "$HERE/signing.env"

echo "→ Generating Xcode project (xcodegen)…"
xcodegen generate >/dev/null

if [ -n "$DEVELOPMENT_TEAM" ]; then
  echo "→ Building Sano.app (Release, signed — team $DEVELOPMENT_TEAM)…"
  # Automatic signing: Xcode creates/fetches the Mac development profiles and registers
  # this Mac on the team the first time. SANO_SIGNED_HELPER turns on the real fan
  # backend (it must reach the SanoCore package target, hence the command line).
  # Hardened Runtime + no injected get-task-allow: otherwise any local process could
  # inject into the app and reach the root helper through its (pinned) connection.
  SIGNING=(CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_STYLE=Automatic
           CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM"
           ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
           'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SANO_SIGNED_HELPER'
           -allowProvisioningUpdates -allowProvisioningDeviceRegistration)
else
  echo "→ Building Sano.app (Release, signing disabled)…"
  SIGNING=(CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO)
fi

LOG="$DERIVED/build.log"
mkdir -p "$DERIVED"
xcodebuild -project Sano.xcodeproj -scheme Sano \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" \
  build ONLY_ACTIVE_ARCH=YES "${SIGNING[@]}" \
  >"$LOG" 2>&1 || { grep -E "error:|BUILD FAILED" "$LOG" | sort -u; echo "ERROR: build failed — full log: $LOG"; exit 1; }

SRC="$DERIVED/Build/Products/Release/Sano.app"
[ -d "$SRC" ] || { echo "ERROR: build did not produce $SRC"; exit 1; }

echo "→ Placing Sano.app at repo root…"
rm -rf "$HERE/Sano.app"
cp -R "$SRC" "$HERE/Sano.app"

if [ -z "$DEVELOPMENT_TEAM" ]; then
  echo "→ Ad-hoc signing…"
  codesign --force --deep --sign - "$HERE/Sano.app" 2>/dev/null || echo "  (codesign skipped)"
fi
xattr -dr com.apple.quarantine "$HERE/Sano.app" 2>/dev/null || true
codesign --verify --deep --strict "$HERE/Sano.app" || { echo "ERROR: signature does not verify"; exit 1; }

echo "✓ Built: $HERE/Sano.app"
echo "  Signed: $(codesign -dvv "$HERE/Sano.app" 2>&1 | grep -E '^(Authority|Signature)=' | head -1)"
echo "  Widget: $( [ -d "$HERE/Sano.app/Contents/PlugIns/SanoWidget.appex" ] && echo "SanoWidget.appex embedded" || echo "MISSING" )"
echo "  Install: copy Sano.app to /Applications (fan control needs it there)"
