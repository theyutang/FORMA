#!/usr/bin/env bash
set -euo pipefail

CONFIG="${1:-debug}"
if [[ "$CONFIG" != "debug" && "$CONFIG" != "release" ]]; then
    echo "Usage: $0 [debug|release]" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

echo "[FORMA] Building FormaApp ($CONFIG)..."
swift build --package-path "$ROOT_DIR" -c "$CONFIG" --product FormaApp

BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c "$CONFIG" --show-bin-path)"
EXECUTABLE_SRC="$BIN_DIR/FormaApp"
if [[ ! -x "$EXECUTABLE_SRC" ]]; then
    echo "[FORMA] Error: built executable not found at $EXECUTABLE_SRC" >&2
    exit 1
fi

APP_BUNDLE="$ROOT_DIR/.build/FORMA.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE_SRC" "$MACOS_DIR/FORMA"
chmod +x "$MACOS_DIR/FORMA"

ICON_SRC="$ROOT_DIR/Resources/AppIcon.icns"
ICON_PLIST_ENTRY=""
if [[ -f "$ICON_SRC" ]]; then
    cp "$ICON_SRC" "$RESOURCES_DIR/AppIcon.icns"
    ICON_PLIST_ENTRY=$'    <key>CFBundleIconFile</key>\n    <string>AppIcon</string>\n'
fi

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>FORMA</string>
    <key>CFBundleExecutable</key>
    <string>FORMA</string>
${ICON_PLIST_ENTRY}    <key>CFBundleIdentifier</key>
    <string>com.forma.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>FORMA</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>FORMA 需要系统音频捕获权限，用于对单个正在发声的应用独立调节音量或静音，不会录制或保存任何音频内容。</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

if command -v codesign >/dev/null 2>&1; then
    RESOLVED_IDENTITY="${FORMA_CODESIGN_IDENTITY:-}"
    RESOLVED_LABEL="$RESOLVED_IDENTITY"

    if [[ -z "$RESOLVED_IDENTITY" ]] && command -v security >/dev/null 2>&1; then
        IDENTITIES_OUTPUT="$(security find-identity -v -p codesigning 2>/dev/null || true)"
        FORMA_DEV_LINE="$(printf '%s\n' "$IDENTITIES_OUTPUT" | grep '"FORMA Dev' | head -n 1 || true)"
        APPLE_DEV_LINE="$(printf '%s\n' "$IDENTITIES_OUTPUT" | grep '"Apple Development' | head -n 1 || true)"

        if [[ -n "$FORMA_DEV_LINE" ]]; then
            RESOLVED_IDENTITY="$(printf '%s' "$FORMA_DEV_LINE" | awk '{print $2}')"
            RESOLVED_LABEL="$(printf '%s' "$FORMA_DEV_LINE" | sed -E 's/.*"([^"]+)".*/\1/')"
        elif [[ -n "$APPLE_DEV_LINE" ]]; then
            RESOLVED_IDENTITY="$(printf '%s' "$APPLE_DEV_LINE" | awk '{print $2}')"
            RESOLVED_LABEL="$(printf '%s' "$APPLE_DEV_LINE" | sed -E 's/.*"([^"]+)".*/\1/')"
        fi
    fi

    if [[ -n "$RESOLVED_IDENTITY" ]] && codesign --force --sign "$RESOLVED_IDENTITY" "$APP_BUNDLE" >/dev/null 2>&1; then
        echo "[FORMA] Signed with certificate: $RESOLVED_LABEL (TCC permissions persist across rebuilds)"
    else
        codesign --force --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
        echo "[FORMA] Signed with ad-hoc identity (-)."
        echo "[FORMA] Tip: For stable TCC permissions and privileged Helper support, use ./Scripts/install-release-app.sh (signed Release build in /Applications/FORMA.app)."
        echo "[FORMA] Tip: If Accessibility hotkeys stop responding after an ad-hoc rebuild, quit FORMA and remove/re-add it via '-' and '+' in System Settings -> Privacy & Security -> Accessibility."
    fi
fi

echo "[FORMA] Built app bundle: $APP_BUNDLE"
echo "[FORMA] Launch with: open \"$APP_BUNDLE\""
