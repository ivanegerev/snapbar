#!/bin/bash
# Renders every SnapBar window/panel to PNG (light + dark) and the website at
# desktop and phone widths, for design review. Usage: scripts/snapshots.sh <out-dir>
# Windows flash on screen for a second each while it runs.
#
# scripts/snapshots.sh detect <capture.png> [--redact] prints, as JSON, the private-info boxes
# SnapBar's own detector finds in a capture (percentages, top-left origin), for the site hero.
# --redact burns the bars into the file with SnapBar's Redact and prints the bars instead.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# A throwaway home, so the run never touches the real capture index or settings.
FAKE_HOME="$(mktemp -d)"
trap 'rm -rf "$FAKE_HOME"' EXIT
BIN="$FAKE_HOME/snapshot-bin"

SOURCES=$(ls "$ROOT"/Sources/SnapBar/*.swift | grep -v '/main.swift$')
if ! swiftc -O -o "$BIN" $SOURCES "$ROOT/scripts/snapshots/main.swift" 2> "$FAKE_HOME/swiftc.log"; then
    grep -E 'error' "$FAKE_HOME/swiftc.log" >&2
    exit 1
fi

if [ "${1:-}" = detect ]; then
    CFFIXED_USER_HOME="$FAKE_HOME" "$BIN" detect "${2:?usage: scripts/snapshots.sh detect <capture.png> [--redact]}" ${3:+"$3"}
    exit 0
fi

OUT="$(mkdir -p "${1:?usage: scripts/snapshots.sh <out-dir>}" && cd "$1" && pwd)"
mkdir -p "$FAKE_HOME/light" "$FAKE_HOME/dark"
CFFIXED_USER_HOME="$FAKE_HOME/light" "$BIN" "$OUT/app-light" light
CFFIXED_USER_HOME="$FAKE_HOME/dark" "$BIN" "$OUT/app-dark" dark

CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
if [ -x "$CHROME" ]; then
    mkdir -p "$OUT/site"
    for page in index buy thanks; do
        "$CHROME" --headless=new --hide-scrollbars --screenshot="$OUT/site/$page-desktop.png" --window-size=1440,5200 "file://$ROOT/docs/$page.html" 2>/dev/null
        "$CHROME" --headless=new --hide-scrollbars --screenshot="$OUT/site/$page-phone.png" --window-size=390,7600 "file://$ROOT/docs/$page.html" 2>/dev/null
        "$CHROME" --headless=new --hide-scrollbars --screenshot="$OUT/site/$page-phone-320.png" --window-size=320,8600 "file://$ROOT/docs/$page.html" 2>/dev/null
    done
fi
echo "snapshots in $OUT"
