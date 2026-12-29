#!/usr/bin/env bash
# Zips an already built build/ClaudeBuddy.app, together with the hook and its install scripts,
# into build/ClaudeBuddy-<version>.zip (used by .github/workflows/release.yml).
#
#   scripts/build.sh && scripts/package-release.sh 1.2.0
#
# The zip unpacks to a ClaudeBuddy-<version>/ folder:
#   ClaudeBuddy.app
#   hooks/      claude-buddy-hook.sh, claude-buddy-statusline.sh, events.txt
#   scripts/    install-hooks.sh, uninstall-hooks.sh, lib-settings.sh, lib-statusline.sh, dev-claude.sh, buddy-run
#   README.md, LICENSE (if present)
# so scripts/install-hooks.sh works from the unzipped folder just as it does from a checkout.
#
# The app is signed ad hoc unless these are set (the release workflow sets them from repository
# secrets, see CONTRIBUTING.md):
#   SIGN_IDENTITY     a Developer ID Application identity in the keychain: sign with it, with the
#                     hardened runtime and a secure timestamp
#   NOTARY_APPLE_ID, NOTARY_PASSWORD (app-specific), NOTARY_TEAM_ID
#                     also notarize the signed app with Apple and staple the ticket to it
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?usage: scripts/package-release.sh <version, e.g. 1.2.0>}"
VERSION="${VERSION#v}"
APP="$ROOT/build/ClaudeBuddy.app"
[[ -d $APP ]] || { echo "No $APP; run scripts/build.sh first" >&2; exit 1; }

NAME="ClaudeBuddy-$VERSION"
STAGE="$ROOT/build/release/$NAME"
ZIP="$ROOT/build/$NAME.zip"
rm -rf "$ROOT/build/release" "$ZIP"
mkdir -p "$STAGE/hooks" "$STAGE/scripts"

ditto "$APP" "$STAGE/ClaudeBuddy.app"
# Stamp the release version into the bundle, then re-sign (editing Info.plist breaks the signature).
plutil -replace CFBundleShortVersionString -string "$VERSION" "$STAGE/ClaudeBuddy.app/Contents/Info.plist"
if [[ -n ${SIGN_IDENTITY:-} ]]; then
  # The entitlements let the hardened runtime send Apple events (click-to-focus in iTerm2, Terminal and cmux).
  codesign --force --options runtime --timestamp --entitlements "$ROOT/Resources/ClaudeBuddy.entitlements" \
    --sign "$SIGN_IDENTITY" "$STAGE/ClaudeBuddy.app"
else
  codesign --force --sign - "$STAGE/ClaudeBuddy.app" >/dev/null 2>&1
fi
codesign --verify --strict "$STAGE/ClaudeBuddy.app"
lipo -info "$STAGE/ClaudeBuddy.app/Contents/MacOS/ClaudeBuddy" >&2

if [[ -n ${SIGN_IDENTITY:-} && -n ${NOTARY_APPLE_ID:-} && -n ${NOTARY_PASSWORD:-} && -n ${NOTARY_TEAM_ID:-} ]]; then
  SUBMISSION="$ROOT/build/release/notarize.zip"
  ditto -c -k --keepParent "$STAGE/ClaudeBuddy.app" "$SUBMISSION"
  NOTARY=(--apple-id "$NOTARY_APPLE_ID" --password "$NOTARY_PASSWORD" --team-id "$NOTARY_TEAM_ID")
  # notarytool can exit 0 for a rejected submission, so check the status it reports.
  result=$(xcrun notarytool submit "$SUBMISSION" "${NOTARY[@]}" --wait --timeout 30m --output-format json)
  rm "$SUBMISSION"
  status=$(plutil -extract status raw -o - - <<<"$result")
  if [[ $status != Accepted ]]; then
    echo "Notarization: $status" >&2
    xcrun notarytool log "$(plutil -extract id raw -o - - <<<"$result")" "${NOTARY[@]}" >&2 || true
    exit 1
  fi
  xcrun stapler staple "$STAGE/ClaudeBuddy.app" >&2
  spctl --assess --type execute --verbose "$STAGE/ClaudeBuddy.app" >&2
fi

cp "$ROOT/hooks/claude-buddy-hook.sh" "$ROOT/hooks/events.txt" "$STAGE/hooks/"
cp "$ROOT/hooks/claude-buddy-statusline.sh" "$STAGE/hooks/"
for script in install-hooks.sh uninstall-hooks.sh lib-settings.sh lib-statusline.sh dev-claude.sh buddy-run; do
  cp "$ROOT/scripts/$script" "$STAGE/scripts/"
done
cp "$ROOT/README.md" "$STAGE/"
[[ -f $ROOT/LICENSE ]] && cp "$ROOT/LICENSE" "$STAGE/"

ditto -c -k --keepParent "$STAGE" "$ZIP"
echo "$ZIP"
