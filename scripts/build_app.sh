#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/build"
APP_NAME="SlimVid"
BRIDGE_NAME="SlimVidBridge"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
ICNS_PATH="$BUILD_DIR/AppIcon.icns"
CHROME_EXT_DIR="$PROJECT_DIR/chrome-extension"
CHROME_ICONS_DIR="$CHROME_EXT_DIR/icons"
INSTALL_PATH="/Applications/${APP_NAME}.app"
LAUNCH_AGENT_LABEL="com.nurkasym.slimvid.bridge"
LAUNCH_AGENT_PLIST="$HOME/Library/LaunchAgents/${LAUNCH_AGENT_LABEL}.plist"
APP_SUPPORT_DIR="$HOME/Library/Application Support/SlimVid"
TOKEN_FILE="$APP_SUPPORT_DIR/bridge.token"
BRIDGE_PORT="17842"

ICON_SOURCE="$PROJECT_DIR/Resources/AppIconSource.png"
README_ICON="$PROJECT_DIR/docs/icon.png"

echo "==> 1/6 Generating macOS (.icns), Chrome & README icons from AppIconSource.png..."
rm -rf "$ICONSET_DIR" "$ICNS_PATH"
mkdir -p "$BUILD_DIR" "$CHROME_ICONS_DIR"
swift "$PROJECT_DIR/scripts/generate_icon.swift" "$ICON_SOURCE" "$ICONSET_DIR" "$CHROME_ICONS_DIR" "$README_ICON"
/usr/bin/iconutil -c icns "$ICONSET_DIR" -o "$ICNS_PATH"

echo "==> 2/6 Building release arm64 binaries (SlimVid + SlimVidBridge)..."
cd "$PROJECT_DIR"
swift build -c release --arch arm64 --product "$APP_NAME"
swift build -c release --arch arm64 --product "$BRIDGE_NAME"
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
EXECUTABLE_PATH="$BIN_DIR/$APP_NAME"
BRIDGE_PATH="$BIN_DIR/$BRIDGE_NAME"

if [[ ! -x "$EXECUTABLE_PATH" || ! -x "$BRIDGE_PATH" ]]; then
    echo "Error: compiled executables not found in $BIN_DIR" >&2
    exit 1
fi

echo "==> 3/6 Assembling ${APP_NAME}.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$EXECUTABLE_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$BRIDGE_PATH" "$APP_BUNDLE/Contents/MacOS/$BRIDGE_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$BRIDGE_NAME"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ICNS_PATH" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
printf "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

echo "==> 4/6 Ad-hoc code signing ${APP_NAME}.app..."
/usr/bin/codesign --force --deep --sign - "$APP_BUNDLE"
/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> 5/6 Syncing local bridge auth token for Chrome extension..."
mkdir -p "$APP_SUPPORT_DIR"
if [[ ! -s "$TOKEN_FILE" ]]; then
    /usr/bin/openssl rand -hex 32 > "$TOKEN_FILE"
    chmod 600 "$TOKEN_FILE"
fi
BRIDGE_TOKEN="$(tr -d '[:space:]' < "$TOKEN_FILE")"
cat > "$CHROME_EXT_DIR/bridge_config.js" <<EOF
// Auto-generated locally by scripts/build_app.sh — pairs the Chrome extension with local SlimVidBridge.
globalThis.SLIMVID_BRIDGE_CONFIG = {
  baseUrl: "http://127.0.0.1:${BRIDGE_PORT}",
  token: "${BRIDGE_TOKEN}"
};
EOF

if [[ "${1:-}" != "--no-install" ]]; then
    echo "==> 6/6 Installing ${APP_NAME}.app & starting ${BRIDGE_NAME} LaunchAgent..."
    UID_NUM="$(id -u)"

    # Stop existing bridge LaunchAgent cleanly before replacing binary.
    launchctl bootout "gui/${UID_NUM}/${LAUNCH_AGENT_LABEL}" >/dev/null 2>&1 || true

    # Quit running GUI app cleanly if active.
    if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
        osascript -e "tell application \"$APP_NAME\" to quit" >/dev/null 2>&1 || true
        sleep 0.5
    fi

    rm -rf "$INSTALL_PATH"
    cp -R "$APP_BUNDLE" "$INSTALL_PATH"
    xattr -dr com.apple.quarantine "$INSTALL_PATH" 2>/dev/null || true
    touch "$INSTALL_PATH"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALL_PATH" >/dev/null 2>&1 || true

    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
    cat > "$LAUNCH_AGENT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LAUNCH_AGENT_LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${INSTALL_PATH}/Contents/MacOS/${BRIDGE_NAME}</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>SLIMVID_BRIDGE_PORT</key>
        <string>${BRIDGE_PORT}</string>
    </dict>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${HOME}/Library/Logs/SlimVidBridge.log</string>
    <key>StandardErrorPath</key>
    <string>${HOME}/Library/Logs/SlimVidBridge.log</string>
</dict>
</plist>
EOF

    launchctl bootstrap "gui/${UID_NUM}" "$LAUNCH_AGENT_PLIST"
    launchctl kickstart -k "gui/${UID_NUM}/${LAUNCH_AGENT_LABEL}" >/dev/null 2>&1 || true

    # Install macOS Finder Quick Action ("Быстрые действия → Сжать через SlimVid")
    QUICK_ACTION_SRC="$PROJECT_DIR/Resources/QuickAction/Сжать через SlimVid.workflow"
    QUICK_ACTION_DST="$HOME/Library/Services/Сжать через SlimVid.workflow"
    if [[ -d "$QUICK_ACTION_SRC" ]]; then
        mkdir -p "$HOME/Library/Services"
        rm -rf "$QUICK_ACTION_DST"
        cp -R "$QUICK_ACTION_SRC" "$QUICK_ACTION_DST"
        # Enable Finder Quick Action (FinderPreview + ContextMenu + ServicesMenu) in pbs.plist
        python3 - <<'PY'
import os, plistlib, subprocess
pbs_path = os.path.expanduser("~/Library/Preferences/pbs.plist")
data = {}
if os.path.exists(pbs_path):
    with open(pbs_path, "rb") as f:
        data = plistlib.load(f)
status = data.setdefault("NSServicesStatus", {})
key = "(null) - Сжать через SlimVid - runWorkflowAsService"
status[key] = {
    "enabled_context_menu": True,
    "enabled_services_menu": True,
    "presentation_modes": {
        "ContextMenu": True,
        "FinderPreview": True,
        "ServicesMenu": True,
        "TouchBar": True,
    },
}
with open(pbs_path, "wb") as f:
    plistlib.dump(data, f, fmt=plistlib.FMT_BINARY)
PY
        killall cfprefsd >/dev/null 2>&1 || true
        killall pbs >/dev/null 2>&1 || true
        /System/Library/CoreServices/pbs -flush >/dev/null 2>&1 || true
        /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
        echo "✅ Installed & enabled Finder Quick Action: $QUICK_ACTION_DST"
    fi

    echo "✅ Installed ${INSTALL_PATH}"
    echo "✅ Running LaunchAgent ${LAUNCH_AGENT_LABEL} on http://127.0.0.1:${BRIDGE_PORT}"
    echo "✅ Chrome extension ready at: ${CHROME_EXT_DIR}"
else
    echo "✅ Built cleanly at $APP_BUNDLE (install skipped)"
fi
