#!/bin/bash
# Renders every SnapBar window/panel to PNG (light + dark) and the website at
# desktop and phone widths, for design review. Usage: scripts/snapshots.sh <out-dir>
# Windows flash on screen for a second each while it runs.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mkdir -p "${1:?usage: scripts/snapshots.sh <out-dir>}" && cd "$1" && pwd)"
BIN="$OUT/.snapshot-bin"

SOURCES=$(ls "$ROOT"/Sources/SnapBar/*.swift | grep -v '/main.swift$')
swiftc -O -o "$BIN" $SOURCES "$ROOT/scripts/snapshots/main.swift" 2>&1 | grep -E 'error' && exit 1 || true
"$BIN" "$OUT/app-light" light
"$BIN" "$OUT/app-dark" dark
rm -f "$BIN"

CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
if [ -x "$CHROME" ]; then
    mkdir -p "$OUT/site"
    for page in index buy thanks; do
        "$CHROME" --headless=new --hide-scrollbars --screenshot="$OUT/site/$page-desktop.png" --window-size=1440,5200 "file://$ROOT/docs/$page.html" 2>/dev/null
        "$CHROME" --headless=new --hide-scrollbars --screenshot="$OUT/site/$page-phone.png" --window-size=390,7600 "file://$ROOT/docs/$page.html" 2>/dev/null
    done
fi
echo "snapshots in $OUT"
