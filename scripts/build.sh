#!/usr/bin/env bash
# Builds build/ClaudeBuddy.app from the Swift package (Command Line Tools are enough; no Xcode needed).
#
#   scripts/build.sh            build only
#   scripts/build.sh --run      build, then (re)launch from build/
#   scripts/build.sh --install  build, copy to ~/Applications and launch from there
#
# UNIVERSAL=1 builds for both Apple silicon and Intel (arm64 + x86_64, one build each, joined
# with lipo); the release workflow does this. Without it, only for this Mac's architecture.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/ClaudeBuddy.app"

# With only the Command Line Tools installed:
#  - the macOS 27 SDK declares SwiftUI's @State as a macro whose plugin ships only with Xcode,
#    so build against the newest SDK that predates that (the app still runs on macOS 27);
#  - SwiftPM's new default build backend fails to start, so use the native one.
# Override with SDKROOT=... if you install full Xcode.
if [[ -z "${SDKROOT:-}" ]]; then
  SDKROOT="$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -1)"
  [[ -n "$SDKROOT" ]] || { echo "No macOS 26 SDK found; install full Xcode and run with SDKROOT=\$(xcrun --show-sdk-path)" >&2; exit 1; }
fi
export SDKROOT
# Package.swift looks at the buddy packs installed in Sources/ClaudeBuddy/Packs, so don't let SwiftPM
# reuse a manifest evaluated before a pack was added or removed.
BUILD=(swift build --package-path "$ROOT" -c release --build-system native --manifest-cache none)

# Check the compiler's own exit status: an older binary may still be lying around after a failed build.
mkdir -p "$ROOT/.build"   # holds the build log; missing in a fresh checkout
status=0
"${BUILD[@]}" > "$ROOT/.build/last-build.log" 2>&1 || status=$?
grep -v "build-system native' has been deprecated" "$ROOT/.build/last-build.log" || true
[[ $status -eq 0 ]] || { echo "Build failed" >&2; exit 1; }
BIN="$("${BUILD[@]}" --show-bin-path 2>/dev/null)/ClaudeBuddy"

# The native build system builds one architecture at a time, so build each and join them.
if [[ ${UNIVERSAL:-} == 1 ]]; then
  BINS=()
  for arch in arm64 x86_64; do
    status=0
    "${BUILD[@]}" --arch "$arch" >> "$ROOT/.build/last-build.log" 2>&1 || status=$?
    [[ $status -eq 0 ]] || { echo "Build for $arch failed (see .build/last-build.log)" >&2; exit 1; }
    BINS+=("$("${BUILD[@]}" --arch "$arch" --show-bin-path 2>/dev/null)/ClaudeBuddy")
  done
  BIN="$ROOT/.build/ClaudeBuddy-universal"
  lipo -create "${BINS[@]}" -output "$BIN"
fi

# The GitHub repository the update check asks for new releases (owner/name), from the origin
# remote; GitHub Actions says it directly. Left out when it isn't a GitHub repository.
REPO="${GITHUB_REPOSITORY:-}"
if [[ -z $REPO ]]; then
  REPO="$(git -C "$ROOT" remote get-url origin 2>/dev/null |
    sed -nE 's#^(git@|ssh://git@|https://)(www\.)?github\.com[:/]([^/]+/[^/]+)$#\3#p' | sed 's/\.git$//')" || true
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClaudeBuddy"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"   # redrawn by scripts/icon.sh
[[ -n $REPO ]] && plutil -insert ClaudeBuddyRepository -string "$REPO" "$APP/Contents/Info.plist"
# The hook and its install scripts, laid out as in a checkout so Setup & Health can run
# scripts/install-hooks.sh from here, and read hooks/events.txt.
mkdir -p "$APP/Contents/Resources/hooks" "$APP/Contents/Resources/scripts"
cp "$ROOT/hooks/claude-buddy-hook.sh" "$ROOT/hooks/events.txt" "$APP/Contents/Resources/hooks/"
cp "$ROOT/hooks/claude-buddy-statusline.sh" "$ROOT/hooks/claude-buddy-approve.sh" "$APP/Contents/Resources/hooks/"
for script in install-hooks.sh uninstall-hooks.sh lib-settings.sh lib-statusline.sh buddy-run; do
  cp "$ROOT/scripts/$script" "$APP/Contents/Resources/scripts/"
done
codesign --force --sign - "$APP" >/dev/null 2>&1
echo "Built $APP"

case "${1:-}" in
  --run)
    pkill -x ClaudeBuddy 2>/dev/null && sleep 0.5 || true
    open "$APP"
    echo "Launched Claude Buddy"
    ;;
  --install)
    # A stable home for the app, so "Launch at Login" keeps pointing at the same copy.
    DEST="$HOME/Applications/ClaudeBuddy.app"
    pkill -x ClaudeBuddy 2>/dev/null && sleep 0.5 || true
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    open "$DEST"
    echo "Installed and launched $DEST"
    ;;
esac
