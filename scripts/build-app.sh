#!/bin/bash
# Builds SnapBar.app and the release zip into dist/. Usage: scripts/build-app.sh
# With a "Developer ID Application" identity it signs with the hardened runtime and, when the
# "snapbar-notary" notarytool profile exists, notarizes and staples. Otherwise it falls back,
# loudly, to the self-signed "SnapBar Dev Signing" identity (local builds only).
# Set ALLOW_ADHOC=1 to build without either identity (local testing only).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/SnapBar.app"
ZIP="$DIST/SnapBar.zip"
ENTITLEMENTS="$ROOT/Resources/SnapBar.entitlements"
NOTARY_PROFILE="snapbar-notary"

not_notarized() {
    echo "" >&2
    echo "!!! NOT NOTARIZED: $1" >&2
    echo "!!! Gatekeeper blocks this build on other Macs. Do not ship it as a release." >&2
    echo "" >&2
}

# Stable identity, so TCC grants survive rebuilds and updates. Ad-hoc signatures change
# with every build and leave updating users stuck in the Screen Recording prompt loop.
# grep and awk read all input, so pipefail can't trip on SIGPIPE.
IDENTITIES="$(security find-identity -p codesigning -v 2>/dev/null || true)"
# The SHA-1 hash, so two certificates with the same name can't make codesign ambiguous.
DEVID_HASH="$(echo "$IDENTITIES" | awk '/"Developer ID Application/ && !h { h = $2 } END { print h }')"
DEVID_NAME="$(echo "$IDENTITIES" | awk -F'"' '/"Developer ID Application/ && !n { n = $2 } END { print n }')"
if [ -n "$DEVID_HASH" ]; then
    SIGN_ID="$DEVID_HASH"
elif echo "$IDENTITIES" | grep "SnapBar Dev Signing" >/dev/null; then
    SIGN_ID="SnapBar Dev Signing"
elif [ "${ALLOW_ADHOC:-}" = 1 ]; then
    SIGN_ID="-"
else
    echo "error: no 'Developer ID Application' or 'SnapBar Dev Signing' codesigning identity found." >&2
    echo "       Ad-hoc builds break Screen Recording grants for updating users, so they must not ship." >&2
    echo "       For a local-only build, rerun with ALLOW_ADHOC=1." >&2
    exit 1
fi

echo "==> swift build -c release (universal: arm64 + x86_64)"
cd "$ROOT"
swift build -c release --arch arm64 --arch x86_64

echo "==> assembling bundle"
rm -rf "$APP" "$ZIP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/.build/apple/Products/Release/SnapBar" "$APP/Contents/MacOS/SnapBar"
strip -x "$APP/Contents/MacOS/SnapBar"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

if [ ! -f "$ROOT/Resources/SnapBar.icns" ]; then
    echo "==> generating app icon"
    ICONSET="$DIST/SnapBar.iconset"
    rm -rf "$ICONSET"
    swift "$ROOT/scripts/make-icon.swift" "$ICONSET"
    iconutil -c icns "$ICONSET" -o "$ROOT/Resources/SnapBar.icns"
    rm -rf "$ICONSET"
fi
cp "$ROOT/Resources/SnapBar.icns" "$APP/Contents/Resources/SnapBar.icns"

if [ -n "$DEVID_HASH" ]; then
    echo "==> codesigning ($DEVID_NAME, hardened runtime)"
    codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" \
        --sign "$SIGN_ID" --identifier com.ivanegerev.snapbar "$APP"
elif [ "$SIGN_ID" = "-" ]; then
    echo "==> codesigning (ad-hoc, ALLOW_ADHOC=1: local testing only, do not ship)"
    codesign --force --sign "$SIGN_ID" --identifier com.ivanegerev.snapbar "$APP"
else
    echo "==> codesigning ($SIGN_ID)"
    codesign --force --sign "$SIGN_ID" --identifier com.ivanegerev.snapbar "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"
lipo "$APP/Contents/MacOS/SnapBar" -verify_arch arm64 x86_64

echo "==> zipping"
ditto -c -k --keepParent "$APP" "$ZIP"

if [ -z "$DEVID_HASH" ]; then
    not_notarized "signed with '$SIGN_ID', not a Developer ID certificate."
# `history` fails when the profile is missing (or Apple can't be reached), without printing it.
elif ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    not_notarized "Developer ID signed, but notarytool profile '$NOTARY_PROFILE' is missing or Apple's notary service is unreachable. Create it with: xcrun notarytool store-credentials $NOTARY_PROFILE"
else
    echo "==> notarizing (waits for Apple)"
    NOTARY_OUT="$(xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 || true)"
    echo "$NOTARY_OUT"
    if ! echo "$NOTARY_OUT" | grep "status: Accepted" >/dev/null; then
        SUBMISSION="$(echo "$NOTARY_OUT" | awk '/^ *id:/ && !i { i = $2 } END { print i }')"
        echo "error: notarization was not accepted." >&2
        echo "       See why: xcrun notarytool log ${SUBMISSION:-<id>} --keychain-profile $NOTARY_PROFILE" >&2
        exit 1
    fi
    echo "==> stapling"
    xcrun stapler staple "$APP"
    xcrun stapler validate "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
    echo "==> re-zipping the stapled app"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
fi

echo "==> done: $APP"
echo "    release asset: $ZIP"
