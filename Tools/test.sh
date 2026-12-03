#!/usr/bin/env bash
# Runs `swift test` with any arguments you give it, for example:
#
#   Tools/test.sh
#   COVE_MODS=all Tools/test.sh
#   Tools/test.sh --filter NotchGeometry
#
# Use it instead of plain `swift test` when you have only the Command Line
# Tools. With Swift 6.4 there, the build often fails to find Swift Testing's
# macros ("plugin for module 'TestingMacros' not found"), sometimes on one
# run and not the next. This script passes the folder that holds them.
# With Xcode, or with Command Line Tools that don't have that folder, it
# runs plain `swift test`.
set -euo pipefail
cd "$(dirname "$0")/.."

DEV_DIR="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
PLUGINS="$DEV_DIR/usr/lib/swift/host/plugins/testing"
SWIFT_BIN="$(command -v swift || true)"

# Only when the swift that runs is the Command Line Tools' own (the
# /usr/bin shim, or one inside that folder): another toolchain on PATH
# (swiftly, a downloaded one) must not get these macros.
if [[ "$DEV_DIR" == *CommandLineTools* && -f "$PLUGINS/libTestingMacros.dylib" ]] \
    && [[ "$SWIFT_BIN" == /usr/bin/swift || "$SWIFT_BIN" == "$DEV_DIR"/* ]]; then
    exec swift test -Xswiftc -plugin-path -Xswiftc "$PLUGINS" "$@"
fi
exec swift test "$@"
