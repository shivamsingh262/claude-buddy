#!/usr/bin/env bash
# Runs the test suite: the Swift tests (Swift Testing, which ships with the Command Line Tools),
# the install-hooks and buddy-run script tests, and the hook, status line bridge and approval hook script
# tests (what they send, and what they keep back). Extra arguments go to `swift test`, e.g. --filter SessionStore.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Same SDK, build backend and manifest caching as build.sh, for the same reasons (see there).
if [[ -z "${SDKROOT:-}" ]]; then
  SDKROOT="$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -1)"
  [[ -n "$SDKROOT" ]] || { echo "No macOS 26 SDK found; install full Xcode and run with SDKROOT=\$(xcrun --show-sdk-path)" >&2; exit 1; }
fi
export SDKROOT
# The Command Line Tools keep Testing.framework outside the SDK, where the native build system
# doesn't look; point the compiler, linker and test runner at it.
FRAMEWORKS=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
FLAGS=()
[[ -d $FRAMEWORKS/Testing.framework ]] &&
  FLAGS=(-Xswiftc -F -Xswiftc "$FRAMEWORKS" -Xlinker -F -Xlinker "$FRAMEWORKS" -Xlinker -rpath -Xlinker "$FRAMEWORKS")

swift test --package-path "$ROOT" --build-system native --manifest-cache none ${FLAGS[@]+"${FLAGS[@]}"} "$@" 2>&1 | grep -v "build-system native' has been deprecated"
"$ROOT/Tests/install-hooks/run.sh"
"$ROOT/Tests/hook/run.sh"
"$ROOT/Tests/statusline/run.sh"
"$ROOT/Tests/approve/run.sh"
"$ROOT/Tests/buddy-run/run.sh"
