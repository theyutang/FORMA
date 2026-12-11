#!/usr/bin/env bash
set -euo pipefail

# Build, sign with Apple Development certificate, and install FORMA.app into /Applications/FORMA.app.
# Keeps code-signing identity and install path consistent so macOS TCC permissions persist across updates.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="${TMPDIR:-/tmp}/FORMA-release-build"
INSTALL_PATH="/Applications/FORMA.app"

TEAM_ID="${FORMA_DEVELOPMENT_TEAM:-}"
SIGN_IDENTITY="${FORMA_CODE_SIGN_IDENTITY:-}"

if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | grep -m1 'Apple Development:' | sed -E 's/.*"([^"]+)".*/\1/' || true)"
fi

if [[ -z "$SIGN_IDENTITY" ]]; then
    echo "ERROR: No 'Apple Development' code signing identity found in keychain." >&2
    exit 1
fi

if [[ -z "$TEAM_ID" ]]; then
    TEAM_ID="$(security find-certificate -c "$SIGN_IDENTITY" -p | openssl x509 -noout -subject -nameopt RFC2253 | sed -E 's/.*OU=([^,]+).*/\1/' || true)"
fi

if [[ -z "$TEAM_ID" ]]; then
    echo "ERROR: Failed to extract Apple Team ID from certificate '$SIGN_IDENTITY'." >&2
    exit 1
fi

echo "==> Building Release FORMA.app (Team: $TEAM_ID, Identity: $SIGN_IDENTITY)"
xcodebuild \
    -project "$ROOT_DIR/FORMA.xcodeproj" \
    -scheme FORMA \
    -configuration Release \
    -derivedDataPath "$DERIVED_DATA" \
    DEVELOPMENT_TEAM="$TEAM_ID" \
    CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
    build | tail -n 12

BUILT_APP="$DERIVED_DATA/Build/Products/Release/FORMA.app"
if [[ ! -d "$BUILT_APP" ]]; then
    echo "ERROR: Built app not found at $BUILT_APP" >&2
    exit 1
fi

echo "==> Stopping existing FORMA instances & removing stale .build/FORMA.app copies"
pkill -x FORMA || true
sleep 0.5
rm -rf "$ROOT_DIR/.build/FORMA.app"

echo "==> Installing signed FORMA.app into $INSTALL_PATH"
rm -rf "$INSTALL_PATH"
ditto "$BUILT_APP" "$INSTALL_PATH"

echo "==> Verifying deep strict code signature"
codesign --verify --deep --strict "$INSTALL_PATH"

echo "==> Launching $INSTALL_PATH"
open "$INSTALL_PATH"
sleep 1.5
pgrep -fl "/Applications/FORMA.app/Contents/MacOS/FORMA" || true
echo "==> Done! ($INSTALL_PATH ready)"
