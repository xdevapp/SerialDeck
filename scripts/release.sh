#!/bin/bash
# Builds, signs and packages SerialDeck into dist/ (dmg + zip + SHA-256). Used by `make dist` and CI.
#
#   VERSION                     marketing version, "1.2.3" or "v1.2.3" (default: MARKETING_VERSION in project.yml)
#   BUILD_NUMBER                CFBundleVersion (default: $GITHUB_RUN_NUMBER, else 1)
#   DEVELOPER_ID_APPLICATION    signing identity, e.g. "Developer ID Application: Name (TEAMID)".
#                               Set   -> Developer ID signature + notarization + stapling; needs
#                                        NOTARY_KEY_ID, NOTARY_ISSUER_ID, NOTARY_KEY_PATH (App Store Connect API key .p8).
#                               Unset -> ad-hoc signature, no notarization (Gatekeeper will warn users).
#   SIGNING_KEYCHAIN            optional keychain to take the identity from (CI)
#
# Any failure aborts; a requested Developer ID release never falls back to ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)}"
VERSION="${VERSION#v}"
BUILD_NUMBER="${BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: VERSION '$VERSION' is not X.Y.Z" >&2; exit 1; }
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || { echo "error: BUILD_NUMBER '$BUILD_NUMBER' is not a number" >&2; exit 1; }

IDENTITY="${DEVELOPER_ID_APPLICATION:-}"
if [[ -n "$IDENTITY" ]]; then
  : "${NOTARY_KEY_ID:?DEVELOPER_ID_APPLICATION is set, so NOTARY_KEY_ID is required}"
  : "${NOTARY_ISSUER_ID:?DEVELOPER_ID_APPLICATION is set, so NOTARY_ISSUER_ID is required}"
  : "${NOTARY_KEY_PATH:?DEVELOPER_ID_APPLICATION is set, so NOTARY_KEY_PATH is required}"
  [[ -f "$NOTARY_KEY_PATH" ]] || { echo "error: NOTARY_KEY_PATH '$NOTARY_KEY_PATH' does not exist" >&2; exit 1; }
  SIGN=(--sign "$IDENTITY" --timestamp)
  [[ -n "${SIGNING_KEYCHAIN:-}" ]] && SIGN+=(--keychain "$SIGNING_KEYCHAIN")
  echo "==> SerialDeck $VERSION ($BUILD_NUMBER): Developer ID + notarization"
else
  SIGN=(--sign -)
  echo "==> SerialDeck $VERSION ($BUILD_NUMBER): AD-HOC signature, NOT notarized"
fi

DERIVED=build-release   # never ./build: that holds the developer's running app
APP="$DERIVED/Build/Products/Release/SerialDeck.app"
DIST=dist
NAME="SerialDeck-$VERSION"

notarize() { # $1 = zip or dmg to submit
  local out
  out=$(xcrun notarytool submit "$1" --wait \
    --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" | tee /dev/stderr)
  # notarytool exits 0 even when Apple answers "Invalid", so check the status itself.
  grep -q "status: Accepted" <<<"$out" || {
    echo "error: notarization of $1 was not accepted; inspect with: xcrun notarytool log <id> --key ... " >&2; exit 1; }
}

echo "==> Build (universal Release)"
xcodegen generate --quiet
rm -rf "$APP"
xcodebuild -project SerialDeck.xcodeproj -scheme SerialDeck -configuration Release \
  -derivedDataPath "$DERIVED" -destination 'generic/platform=macOS' -quiet \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" build

ARCHS_BUILT=$(lipo -archs "$APP/Contents/MacOS/SerialDeck")
[[ "$ARCHS_BUILT" == *arm64* && "$ARCHS_BUILT" == *x86_64* ]] || { echo "error: not universal: $ARCHS_BUILT" >&2; exit 1; }

echo "==> Sign"
# ponytail: the bundle has no nested code today (SwiftPM libs are linked statically).
# When a framework/helper is embedded, sign those inside-out here before the app.
if [[ -n "$(find "$APP/Contents" -mindepth 1 \( -name '*.dylib' -o -name '*.framework' -o -name '*.xpc' -o -name '*.app' \) -print -quit)" ]]; then
  echo "error: nested code found in $APP; teach scripts/release.sh to sign it" >&2; exit 1
fi
# Re-sign explicitly: no entitlements (drops any get-task-allow), hardened runtime on.
codesign --force --options runtime "${SIGN[@]}" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

rm -rf "$DIST"; mkdir -p "$DIST"

if [[ -n "$IDENTITY" ]]; then
  echo "==> Notarize app"
  ditto -c -k --keepParent "$APP" "$DERIVED/notarize.zip"
  notarize "$DERIVED/notarize.zip"
  xcrun stapler staple "$APP"
fi

echo "==> Package"
STAGE="$DERIVED/dmg"
rm -rf "$STAGE"; mkdir -p "$STAGE"
ditto "$APP" "$STAGE/SerialDeck.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "SerialDeck $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov -quiet "$DIST/$NAME.dmg"
ditto -c -k --keepParent "$APP" "$DIST/$NAME.zip"

if [[ -n "$IDENTITY" ]]; then
  echo "==> Sign, notarize and staple dmg"
  codesign --force "${SIGN[@]}" "$DIST/$NAME.dmg"
  notarize "$DIST/$NAME.dmg"
  xcrun stapler staple "$DIST/$NAME.dmg"
  xcrun stapler validate "$DIST/$NAME.dmg"
  spctl -a -vv -t open --context context:primary-signature "$DIST/$NAME.dmg"
  spctl -a -vv "$APP"
fi

(cd "$DIST" && shasum -a 256 "$NAME.dmg" "$NAME.zip" > "$NAME.sha256" && cat "$NAME.sha256")

if [[ -z "$IDENTITY" ]]; then
  cat <<'EOF'

NOTICE: this build is AD-HOC signed and NOT notarized (DEVELOPER_ID_APPLICATION is not set).
        On other Macs Gatekeeper blocks the first launch; users must use
        System Settings -> Privacy & Security -> Open Anyway. See docs/RELEASING.md.
EOF
fi
echo "==> Done: $DIST/$NAME.dmg  $DIST/$NAME.zip  $DIST/$NAME.sha256"
