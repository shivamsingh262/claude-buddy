#!/usr/bin/env bash
# Builds the app and redraws its icon, Resources/AppIcon.icns, from Mochi's drawing code
# (Sources/ClaudeBuddy/Debug/AppIcon.swift). build.sh copies the icon into the app, so build again
# afterwards to see it there.
#
#   scripts/icon.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICONSET="$ROOT/build/AppIcon.iconset"

"$ROOT/scripts/build.sh"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
"$ROOT/build/ClaudeBuddy.app/Contents/MacOS/ClaudeBuddy" --icon "$ICONSET"
iconutil --convert icns --output "$ROOT/Resources/AppIcon.icns" "$ICONSET"
echo "Wrote $ROOT/Resources/AppIcon.icns"
