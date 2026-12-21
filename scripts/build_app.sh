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
UPSCALER_DIR="$APP_SUPPORT_DIR/upscaler"
UPSCALER_MODELS_DIR="$UPSCALER_DIR/models"
TOKEN_FILE="$APP_SUPPORT_DIR/bridge.token"
BRIDGE_PORT="17842"
UPSCAYL_BIN_URL="https://github.com/upscayl/upscayl-ncnn/releases/download/20251207-174704/upscayl-bin-20251207-174704-macos.zip"
UPSCAYL_MODELS_BASE="https://raw.githubusercontent.com/upscayl/upscayl/main/resources/models"

ICON_SOURCE="$PROJECT_DIR/Resources/AppIconSource.png"
README_ICON="$PROJECT_DIR/docs/icon.png"

echo "==> 0/6 Ensuring local AI upscaler (upscayl-bin + UltraSharp/DigitalArt models)..."
mkdir -p "$UPSCALER_MODELS_DIR"
if [[ ! -x "$UPSCALER_DIR/upscayl-bin" ]]; then
    echo "    Downloading upscayl-bin (universal macOS Metal/Vulkan)..."
    TMP_ZIP="$(mktemp /tmp/slimvid-upscayl.XXXXXX.zip)"
    curl -sL "$UPSCAYL_BIN_URL" -o "$TMP_ZIP"
    unzip -o -j "$TMP_ZIP" "*/upscayl-bin" -d "$UPSCALER_DIR" >/dev/null
    chmod +x "$UPSCALER_DIR/upscayl-bin"
    xattr -dr com.apple.quarantine "$UPSCALER_DIR/upscayl-bin" 2>/dev/null || true
    rm -f "$TMP_ZIP"
fi
for model_file in ultrasharp-4x.bin ultrasharp-4x.param digital-art-4x.bin digital-art-4x.param; do
    if [[ ! -s "$UPSCALER_MODELS_DIR/$model_file" ]]; then
        echo "    Downloading model: $model_file..."
        curl -sL "$UPSCAYL_MODELS_BASE/$model_file" -o "$UPSCALER_MODELS_DIR/$model_file"
    fi
done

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

echo "==> 3/6 Assembling ${APP_NAME}.app + isolated ${BRIDGE_NAME}.app helper bundle..."
rm -rf "$APP_BUNDLE"
HELPER_APP="$APP_BUNDLE/Contents/Helpers/${BRIDGE_NAME}.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
mkdir -p "$HELPER_APP/Contents/MacOS" "$HELPER_APP/Contents/Resources"

cp "$EXECUTABLE_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ICNS_PATH" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
printf "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

# Separate helper bundle ID (com.nurkasym.slimvid.bridge + LSUIElement) prevents LaunchServices
# from colliding with SlimVid.app's GUI launch & Finder NSServices port!
cp "$BRIDGE_PATH" "$HELPER_APP/Contents/MacOS/$BRIDGE_NAME"
chmod +x "$HELPER_APP/Contents/MacOS/$BRIDGE_NAME"
cp "$ICNS_PATH" "$HELPER_APP/Contents/Resources/AppIcon.icns"
printf "APPL????" > "$HELPER_APP/Contents/PkgInfo"
cat > "$HELPER_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleDisplayName</key>
    <string>SlimVidBridge</string>
    <key>CFBundleExecutable</key>
    <string>${BRIDGE_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${LAUNCH_AGENT_LABEL}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${BRIDGE_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.4.0</string>
    <key>CFBundleVersion</key>
    <string>5</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> 4/6 Ad-hoc code signing ${APP_NAME}.app..."
/usr/bin/codesign --force --sign - "$HELPER_APP"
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
        <string>${INSTALL_PATH}/Contents/Helpers/${BRIDGE_NAME}.app/Contents/MacOS/${BRIDGE_NAME}</string>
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

    # Remove legacy Quick Action workflow so SlimVid appears cleanly at the top level of Finder's right-click menu
    rm -rf "$HOME/Library/Services/Сжать через SlimVid.workflow"

    # Enable native SlimVid.app NSServices entry at top level of Finder right-click menu (ContextMenu + ServicesMenu)
    python3 - <<'PY'
import os, plistlib
pbs_path = os.path.expanduser("~/Library/Preferences/pbs.plist")
data = {}
if os.path.exists(pbs_path):
    with open(pbs_path, "rb") as f:
        data = plistlib.load(f)
status = data.setdefault("NSServicesStatus", {})
status.pop("(null) - Сжать через SlimVid - runWorkflowAsService", None)
status["com.nurkasym.slimvid - Сжать через SlimVid - compressVideos"] = {
    "enabled_context_menu": True,
    "enabled_services_menu": True,
    "presentation_modes": {
        "ContextMenu": True,
        "ServicesMenu": True,
    },
}
status["com.nurkasym.slimvid - Улучшить фото (SlimVid) - upscaleImages"] = {
    "enabled_context_menu": True,
    "enabled_services_menu": True,
    "presentation_modes": {
        "ContextMenu": True,
        "ServicesMenu": True,
    },
}
status["com.nurkasym.slimvid - Вырезать фон (SlimVid) - removeImageBackground"] = {
    "enabled_context_menu": True,
    "enabled_services_menu": True,
    "presentation_modes": {
        "ContextMenu": True,
        "ServicesMenu": True,
    },
}
with open(pbs_path, "wb") as f:
    plistlib.dump(data, f, fmt=plistlib.FMT_BINARY)
PY
    killall cfprefsd >/dev/null 2>&1 || true
    killall pbs >/dev/null 2>&1 || true
    sleep 0.3
    /System/Library/CoreServices/pbs -flush >/dev/null 2>&1 || true
    /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
    killall Finder >/dev/null 2>&1 || true
    echo "✅ Enabled top-level Finder context menus: Сжать через SlimVid, Улучшить фото, Вырезать фон"

    echo "✅ Installed ${INSTALL_PATH}"
    echo "✅ Running LaunchAgent ${LAUNCH_AGENT_LABEL} on http://127.0.0.1:${BRIDGE_PORT}"
    echo "✅ Chrome extension ready at: ${CHROME_EXT_DIR}"
else
    echo "✅ Built cleanly at $APP_BUNDLE (install skipped)"
fi
