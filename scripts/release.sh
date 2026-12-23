#!/usr/bin/env bash
#
# release.sh — Signed + notarized Developer ID release pipeline for Sano.app
# ==========================================================================
#
# Builds Sano.app (menu-bar app + embedded SanoWidget.appex) in Release,
# code-signs it with a Developer ID Application identity + Hardened Runtime,
# notarizes it through Apple's notary service, staples the ticket, and packages
# a distributable DMG.
#
# This is the COUNTERPART to build-app.sh: build-app.sh produces an ad-hoc /
# unsigned bundle for LOCAL use with no Apple Developer account. release.sh is
# the DISTRIBUTION path and REQUIRES a paid Apple Developer account, a
# "Developer ID Application" certificate, and (for notarization) notary
# credentials.
#
# HONESTY CONTRACT
# ----------------
# This script never fakes a signature and never fakes notarization. If the
# signing identity or required configuration is missing it FAILS in the
# preflight with an explicit "what's missing + how to get it" message — so
# running it TODAY (with 0 valid identities) is self-documenting, not a fake
# success.
#
# USAGE
# -----
#   DEVELOPMENT_TEAM=ABCDE12345 \
#   SIGN_IDENTITY="Developer ID Application: Your Name (ABCDE12345)" \
#   NOTARY_PROFILE=SanoNotary \
#   scripts/release.sh
#
#   # Skip notarization (sign + DMG only — NOT distributable to other Macs):
#   NOTARIZE=0 DEVELOPMENT_TEAM=... SIGN_IDENTITY="..." scripts/release.sh
#
# ENVIRONMENT (required)
# ----------------------
#   DEVELOPMENT_TEAM    Apple Developer Team ID (10 chars), e.g. ABCDE12345.
#   SIGN_IDENTITY       Full "Developer ID Application: …" identity string,
#                       exactly as printed by:
#                         security find-identity -p codesigning -v
#
# ENVIRONMENT (notarization — required unless NOTARIZE=0)
# ------------------------------------------------------
#   Provide EITHER a stored keychain profile:
#     NOTARY_PROFILE    Name of a notarytool keychain profile created with:
#                         xcrun notarytool store-credentials "SanoNotary" \
#                           --apple-id you@example.com \
#                           --team-id ABCDE12345 \
#                           --password <app-specific-password>
#   OR the three raw credentials:
#     APPLE_ID          Apple ID e-mail used for notarization.
#     TEAM_ID           Team ID (defaults to DEVELOPMENT_TEAM if unset).
#     APP_PASSWORD      App-specific password (https://appleid.apple.com).
#
# ENVIRONMENT (optional — sensible defaults)
# ------------------------------------------
#   NOTARIZE=1                 1 = notarize+staple (default). 0 = skip.
#   MAKE_DMG=1                 1 = build a DMG (default). 0 = skip.
#   SANO_SIGNED_HELPER=0     1 = also build+embed+sign the privileged
#                              SanoFanHelper (see docs/fan-control-signing.md).
#   CODE_SIGN_STYLE=Manual     Manual (uses SIGN_IDENTITY) or Automatic.
#   ALLOW_PROVISIONING_UPDATES=1  Pass -allowProvisioningUpdates to xcodebuild
#                              (lets Xcode fetch/generate profiles; needed for
#                              the App Group capability under Automatic signing).
#   PROVISIONING_PROFILE_SPECIFIER=""  Optional manual profile name.
#   DIST_DIR=dist              Output directory for the .app / .zip / .dmg.
#   DERIVED=.build-release     xcodebuild derived-data path.
#   SCHEME=Sano              xcodebuild scheme.
#   CONFIG=Release             xcodebuild configuration.
#   PROJECT=Sano.xcodeproj   Generated xcodeproj (xcodegen output).
#
# EXIT CODES
# ----------
#   0  success
#   1  build / signing / notarization failure
#   2  preflight failure (missing identity, env, or tools) — read the message
#
# ==========================================================================

set -euo pipefail

# ---- Locate repo root (script lives in <root>/scripts) ----
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

# ---- Configuration (env-overridable) ----
APP_NAME="Sano"
SCHEME="${SCHEME:-Sano}"
CONFIG="${CONFIG:-Release}"
PROJECT="${PROJECT:-Sano.xcodeproj}"
DERIVED="${DERIVED:-$ROOT/.build-release}"
DIST_DIR="${DIST_DIR:-$ROOT/dist}"

WIDGET_NAME="SanoWidget"
APP_ENTITLEMENTS="${APP_ENTITLEMENTS:-$ROOT/Sources/Sano/Sano.entitlements}"
WIDGET_ENTITLEMENTS="${WIDGET_ENTITLEMENTS:-$ROOT/Sources/SanoWidget/SanoWidget.entitlements}"

HELPER_NAME="SanoFanHelper"
HELPER_ENTITLEMENTS="${HELPER_ENTITLEMENTS:-$ROOT/Sources/SanoFanHelper/SanoFanHelper.entitlements}"
SANO_SIGNED_HELPER="${SANO_SIGNED_HELPER:-0}"

CODE_SIGN_STYLE="${CODE_SIGN_STYLE:-Manual}"
ALLOW_PROVISIONING_UPDATES="${ALLOW_PROVISIONING_UPDATES:-1}"
PROVISIONING_PROFILE_SPECIFIER="${PROVISIONING_PROFILE_SPECIFIER:-}"

NOTARIZE="${NOTARIZE:-1}"
MAKE_DMG="${MAKE_DMG:-1}"

# ---- Pretty output ----
BOLD=$'\033[1m'; DIM=$'\033[2m'; RED=$'\033[31m'; GRN=$'\033[32m'; YLW=$'\033[33m'; RST=$'\033[0m'
STEP_N=0
step()  { STEP_N=$((STEP_N+1)); printf '\n%s[%d] %s%s\n' "$BOLD" "$STEP_N" "$*" "$RST"; }
info()  { printf '    %s\n' "$*"; }
ok()    { printf '    %s✓ %s%s\n' "$GRN" "$*" "$RST"; }
warn()  { printf '    %s! %s%s\n' "$YLW" "$*" "$RST"; }
die()   { printf '\n%s✗ %s%s\n' "$RED" "$*" "$RST" >&2; exit "${2:-1}"; }

# fail_preflight <title> then read remaining lines as guidance, exit 2.
fail_preflight() {
  printf '\n%s✗ RELEASE PREFLIGHT FAILED — %s%s\n' "$RED" "$1" "$RST" >&2
  shift
  for line in "$@"; do printf '  %s\n' "$line" >&2; done
  printf '\n  %sNothing was built or signed. Fix the above and re-run.%s\n\n' "$DIM" "$RST" >&2
  exit 2
}

# ==========================================================================
# STEP 1 — Preflight: tools, identity, env, notary credentials
# ==========================================================================
step "Preflight — verifying toolchain, signing identity, and credentials"

# 1a. Required command-line tools.
for tool in xcodegen xcodebuild codesign security hdiutil ditto; do
  command -v "$tool" >/dev/null 2>&1 || fail_preflight \
    "missing required tool: $tool" \
    "Install Xcode + command-line tools (xcode-select --install)." \
    "xcodegen comes from Homebrew: brew install xcodegen"
done
# notarytool / stapler live under xcrun.
xcrun --find notarytool >/dev/null 2>&1 || fail_preflight \
  "xcrun cannot find notarytool" \
  "Install a recent Xcode (notarytool ships with Xcode 13+)." \
  "Verify with: xcrun --find notarytool"
ok "All required tools present."

# 1b. Developer ID Application signing identity.
IDENTITIES="$(security find-identity -p codesigning -v 2>/dev/null || true)"
DEVID_LIST="$(printf '%s\n' "$IDENTITIES" | grep -E 'Developer ID Application' || true)"

if [[ -z "$DEVID_LIST" ]]; then
  fail_preflight \
    "no 'Developer ID Application' signing identity found in your keychain" \
    "You currently have these codesigning identities:" \
    "$(printf '%s' "${IDENTITIES:-  (none)}")" \
    "" \
    "To distribute Sano you need a paid Apple Developer account and a" \
    "'Developer ID Application' certificate:" \
    "  1. Enroll: https://developer.apple.com/programs/ (\$99/yr)." \
    "  2. In Xcode > Settings > Accounts > Manage Certificates, or at" \
    "     https://developer.apple.com/account/resources/certificates," \
    "     create a 'Developer ID Application' certificate and install it." \
    "  3. Re-run after confirming it appears in:" \
    "       security find-identity -p codesigning -v" \
    "" \
    "See docs/distribution.md for the full enrollment + provisioning runbook."
fi

# 1c. Required env: DEVELOPMENT_TEAM + SIGN_IDENTITY.
if [[ -z "${DEVELOPMENT_TEAM:-}" ]]; then
  fail_preflight \
    "DEVELOPMENT_TEAM is not set" \
    "Set your 10-character Apple Developer Team ID, e.g.:" \
    "  export DEVELOPMENT_TEAM=ABCDE12345" \
    "Find it at https://developer.apple.com/account (Membership > Team ID)" \
    "or in the parentheses of your identity below:" \
    "$DEVID_LIST"
fi

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  fail_preflight \
    "SIGN_IDENTITY is not set" \
    "Set it to the FULL identity string (copy it verbatim, incl. the team in" \
    "parentheses) from one of these:" \
    "$DEVID_LIST" \
    "" \
    "Example:" \
    "  export SIGN_IDENTITY=\"Developer ID Application: Your Name (ABCDE12345)\""
fi

# Confirm the requested identity actually exists in the keychain.
if ! printf '%s\n' "$DEVID_LIST" | grep -qF "$SIGN_IDENTITY"; then
  fail_preflight \
    "SIGN_IDENTITY does not match any installed Developer ID Application identity" \
    "Requested:" \
    "  $SIGN_IDENTITY" \
    "Available Developer ID Application identities:" \
    "$DEVID_LIST" \
    "" \
    "Copy the identity string EXACTLY (the importable part after the hash)."
fi
ok "Signing identity found: $SIGN_IDENTITY"
ok "Team: $DEVELOPMENT_TEAM"

# 1d. Notary credentials (unless notarization is disabled).
NOTARY_ARGS=()
if [[ "$NOTARIZE" == "1" ]]; then
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
    ok "Notarization: using keychain profile '$NOTARY_PROFILE'."
  elif [[ -n "${APPLE_ID:-}" && -n "${APP_PASSWORD:-}" ]]; then
    NOTARY_TEAM="${TEAM_ID:-$DEVELOPMENT_TEAM}"
    NOTARY_ARGS=(--apple-id "$APPLE_ID" --team-id "$NOTARY_TEAM" --password "$APP_PASSWORD")
    ok "Notarization: using Apple ID '$APPLE_ID' (team $NOTARY_TEAM)."
  else
    fail_preflight \
      "notarization is enabled but no notary credentials were provided" \
      "Provide EITHER a stored keychain profile (recommended):" \
      "  xcrun notarytool store-credentials \"SanoNotary\" \\" \
      "    --apple-id you@example.com --team-id $DEVELOPMENT_TEAM \\" \
      "    --password <app-specific-password>" \
      "  export NOTARY_PROFILE=SanoNotary" \
      "" \
      "OR the three raw values:" \
      "  export APPLE_ID=you@example.com" \
      "  export TEAM_ID=$DEVELOPMENT_TEAM" \
      "  export APP_PASSWORD=<app-specific-password>   # appleid.apple.com" \
      "" \
      "App-specific passwords: https://support.apple.com/102654" \
      "Or skip notarization for a local-only signed build: NOTARIZE=0"
  fi
else
  warn "NOTARIZE=0 — the build will be signed but NOT notarized."
  warn "An un-notarized app is blocked by Gatekeeper on other Macs."
fi

# 1e. Hardened-runtime entitlements sanity.
[[ -f "$APP_ENTITLEMENTS" ]]    || die "Missing app entitlements: $APP_ENTITLEMENTS"
[[ -f "$WIDGET_ENTITLEMENTS" ]] || die "Missing widget entitlements: $WIDGET_ENTITLEMENTS"
ok "Entitlements present."

if [[ "$SANO_SIGNED_HELPER" == "1" ]]; then
  warn "SANO_SIGNED_HELPER=1 — the privileged fan helper will be built, embedded, and signed."
  warn "See docs/fan-control-signing.md. The helper target must exist in project.yml."
fi

# ==========================================================================
# STEP 2 — Generate project + build Release (signed, hardened runtime)
# ==========================================================================
step "Generating Xcode project (xcodegen)"
xcodegen generate >/dev/null
ok "Sano.xcodeproj generated."

step "Building $APP_NAME ($CONFIG, signed: $CODE_SIGN_STYLE, Hardened Runtime ON)"
rm -rf "$DERIVED"

XCB_ARGS=(
  -project "$PROJECT"
  -scheme "$SCHEME"
  -configuration "$CONFIG"
  -derivedDataPath "$DERIVED"
  -destination 'generic/platform=macOS'
  ONLY_ACTIVE_ARCH=NO
  # Override project.yml's 0-signing defaults — this is NOT a signing-disabled build.
  CODE_SIGNING_ALLOWED=YES
  CODE_SIGNING_REQUIRED=YES
  ENABLE_HARDENED_RUNTIME=YES
  CODE_SIGN_STYLE="$CODE_SIGN_STYLE"
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM"
  OTHER_CODE_SIGN_FLAGS="--timestamp"
)
if [[ "$CODE_SIGN_STYLE" == "Manual" ]]; then
  XCB_ARGS+=( CODE_SIGN_IDENTITY="$SIGN_IDENTITY" )
  [[ -n "$PROVISIONING_PROFILE_SPECIFIER" ]] && \
    XCB_ARGS+=( PROVISIONING_PROFILE_SPECIFIER="$PROVISIONING_PROFILE_SPECIFIER" )
fi
[[ "$ALLOW_PROVISIONING_UPDATES" == "1" ]] && XCB_ARGS+=( -allowProvisioningUpdates )

info "xcodebuild ${XCB_ARGS[*]} build"
xcodebuild "${XCB_ARGS[@]}" build

BUILT_APP="$DERIVED/Build/Products/$CONFIG/$APP_NAME.app"
[[ -d "$BUILT_APP" ]] || die "Build did not produce $BUILT_APP"
ok "Built: $BUILT_APP"

# ---- Stage a clean copy in DIST_DIR (idempotent) ----
mkdir -p "$DIST_DIR"
APP="$DIST_DIR/$APP_NAME.app"
rm -rf "$APP"
cp -R "$BUILT_APP" "$APP"
xattr -cr "$APP" 2>/dev/null || true
ok "Staged: $APP"

# ==========================================================================
# STEP 3 — Re-sign nested-first (authoritative), Hardened Runtime + entitlements
# ==========================================================================
# Even though xcodebuild signs, we re-sign explicitly inside-out so the final
# signature is deterministic: secure timestamp, --options runtime, and the exact
# entitlements files — regardless of project/Xcode signing drift. codesign MUST
# sign nested code (helpers, plug-ins, frameworks) BEFORE the outer bundle.
step "Code-signing nested code first, then the app (Hardened Runtime)"

# The entitlements name the App Group as $(TeamIdentifierPrefix)… — Xcode expands
# that at build time, but codesign takes the file literally, so expand it here.
ENT_TMP="$(mktemp -d)"
for ents in "$APP_ENTITLEMENTS" "$WIDGET_ENTITLEMENTS"; do
  sed "s/\$(TeamIdentifierPrefix)/$DEVELOPMENT_TEAM./" "$ents" > "$ENT_TMP/$(basename "$ents")"
done
APP_ENTITLEMENTS="$ENT_TMP/$(basename "$APP_ENTITLEMENTS")"
WIDGET_ENTITLEMENTS="$ENT_TMP/$(basename "$WIDGET_ENTITLEMENTS")"

sign() { # sign <path> [entitlements]
  local target="$1"; local ents="${2:-}"
  local args=(--force --timestamp --options runtime --sign "$SIGN_IDENTITY")
  [[ -n "$ents" ]] && args+=(--entitlements "$ents")
  codesign "${args[@]}" "$target"
}

# 3a. Privileged fan helper (opt-in). Embedded location may vary by integration;
#     sign it wherever it landed inside the bundle.
if [[ "$SANO_SIGNED_HELPER" == "1" ]]; then
  HELPER_ENT_ARG=""
  [[ -f "$HELPER_ENTITLEMENTS" ]] && HELPER_ENT_ARG="$HELPER_ENTITLEMENTS"
  HELPER_FOUND=0
  while IFS= read -r -d '' helper; do
    info "Signing helper: ${helper#$APP/}"
    sign "$helper" "$HELPER_ENT_ARG"
    HELPER_FOUND=1
  done < <(find "$APP/Contents" \( -name "$HELPER_NAME" -o -name "$HELPER_NAME.xpc" \
             -o \( -path "$APP/Contents/Library/LaunchDaemons/*" -type f ! -name "*.plist" \) \) -print0 2>/dev/null)
  if [[ "$HELPER_FOUND" == "0" ]]; then
    warn "SANO_SIGNED_HELPER=1 but no '$HELPER_NAME' was found inside the bundle."
    warn "Build+embed it first (docs/fan-control-signing.md); skipping helper signing."
  else
    ok "Fan helper signed."
  fi
fi

# 3b. Any embedded frameworks / dylibs (none today; future-proof).
if [[ -d "$APP/Contents/Frameworks" ]]; then
  while IFS= read -r -d '' fw; do
    info "Signing framework: ${fw#$APP/}"
    sign "$fw"
  done < <(find "$APP/Contents/Frameworks" -type d -name "*.framework" -print0 2>/dev/null)
  while IFS= read -r -d '' dy; do
    info "Signing dylib: ${dy#$APP/}"
    sign "$dy"
  done < <(find "$APP/Contents/Frameworks" -type f -name "*.dylib" -print0 2>/dev/null)
fi

# 3c. The WidgetKit extension (.appex) — sandboxed, its own entitlements.
WIDGET_APPEX="$APP/Contents/PlugIns/$WIDGET_NAME.appex"
if [[ -d "$WIDGET_APPEX" ]]; then
  info "Signing widget: ${WIDGET_APPEX#$APP/}"
  sign "$WIDGET_APPEX" "$WIDGET_ENTITLEMENTS"
  ok "Widget extension signed."
else
  warn "No $WIDGET_NAME.appex found at $WIDGET_APPEX (widget not embedded?)."
fi

# 3d. Finally, the outer app bundle with its entitlements.
info "Signing app: ${APP#$ROOT/}"
sign "$APP" "$APP_ENTITLEMENTS"
ok "App bundle signed."

# 3e. Verify the signature chain (strict).
info "Verifying signature (codesign --verify --deep --strict)…"
codesign --verify --deep --strict --verbose=2 "$APP"
ok "Signature verified."

# ==========================================================================
# STEP 4 — Notarize + staple
# ==========================================================================
if [[ "$NOTARIZE" == "1" ]]; then
  step "Notarizing with Apple notary service (notarytool submit --wait)"
  NOTARIZE_ZIP="$DIST_DIR/$APP_NAME-notarize.zip"
  rm -f "$NOTARIZE_ZIP"
  info "Zipping app for submission…"
  ditto -c -k --keepParent "$APP" "$NOTARIZE_ZIP"

  info "Submitting (this blocks until Apple finishes)…"
  # ponytail: notarytool exits 0 even when the submission is Invalid, so check the status line.
  NOTARY_OUT="$(xcrun notarytool submit "$NOTARIZE_ZIP" "${NOTARY_ARGS[@]}" --wait 2>&1)" || true
  printf '%s\n' "$NOTARY_OUT" | sed 's/^/    /'
  if ! grep -q "status: Accepted" <<<"$NOTARY_OUT"; then
    die "Notarization failed. Inspect the log with:
      xcrun notarytool log <submission-id> ${NOTARY_ARGS[*]}
    (submission id is printed above)"
  fi
  rm -f "$NOTARIZE_ZIP"
  ok "Notarization accepted."

  step "Stapling notarization ticket to the app"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  ok "Ticket stapled + validated."

  # Gatekeeper assessment (best-effort; informational).
  if spctl -a -t exec -vvv "$APP" 2>&1 | sed 's/^/    /'; then
    ok "Gatekeeper accepts the app."
  else
    warn "spctl assessment reported issues (review the lines above)."
  fi
else
  warn "Skipping notarization (NOTARIZE=0)."
fi

# ==========================================================================
# STEP 5 — Package DMG
# ==========================================================================
DMG_PATH=""
if [[ "$MAKE_DMG" == "1" ]]; then
  # Derive a version label from the built Info.plist for the artifact name.
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
              "$APP/Contents/Info.plist" 2>/dev/null || echo "0.0")"
  DMG_PATH="$DIST_DIR/$APP_NAME-$VERSION.dmg"
  step "Packaging DMG ($([ -x "$(command -v create-dmg)" ] && echo create-dmg || echo hdiutil))"
  rm -f "$DMG_PATH"

  if command -v create-dmg >/dev/null 2>&1; then
    create-dmg \
      --volname "$APP_NAME $VERSION" \
      --app-drop-link 480 170 \
      --icon "$APP_NAME.app" 160 170 \
      --window-size 640 360 \
      "$DMG_PATH" "$APP" >/dev/null
  else
    # hdiutil fallback: stage app + an /Applications symlink, then build a
    # compressed, read-only DMG.
    DMG_STAGE="$(mktemp -d)"
    cp -R "$APP" "$DMG_STAGE/"
    ln -s /Applications "$DMG_STAGE/Applications"
    hdiutil create \
      -volname "$APP_NAME $VERSION" \
      -srcfolder "$DMG_STAGE" \
      -fs HFS+ -format UDZO -ov \
      "$DMG_PATH" >/dev/null
    rm -rf "$DMG_STAGE"
  fi
  [[ -f "$DMG_PATH" ]] || die "DMG was not produced at $DMG_PATH"
  ok "DMG built: $DMG_PATH"

  # Sign + (optionally) notarize/staple the DMG itself so the container is also
  # trusted on first download.
  info "Signing DMG…"
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
  if [[ "$NOTARIZE" == "1" ]]; then
    info "Notarizing DMG…"
    if xcrun notarytool submit "$DMG_PATH" "${NOTARY_ARGS[@]}" --wait; then
      xcrun stapler staple "$DMG_PATH"
      ok "DMG notarized + stapled."
    else
      warn "DMG notarization failed; the stapled .app inside is still valid."
    fi
  fi
else
  warn "Skipping DMG (MAKE_DMG=0)."
fi

# ==========================================================================
# Done
# ==========================================================================
printf '\n%s════════════════════════════════════════════════════════════%s\n' "$GRN" "$RST"
printf '%s✓ RELEASE COMPLETE%s\n' "$GRN" "$RST"
printf '%s════════════════════════════════════════════════════════════%s\n' "$GRN" "$RST"
info "Signed app : $APP"
[[ -n "$DMG_PATH" ]] && info "DMG        : $DMG_PATH"
if [[ "$NOTARIZE" == "1" ]]; then
  info "State      : signed + notarized + stapled (Gatekeeper-ready)."
else
  info "State      : signed only (NOT notarized — local use, blocked elsewhere)."
fi
printf '\n'
