#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
BUILD_DIR="$PROJECT_DIR/build"
APP_BUNDLE="$BUILD_DIR/Uranus.app"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
MOD_CACHE="/tmp/uranus-module-cache"
mkdir -p "$BUILD_DIR" "$MOD_CACHE"
export CLANG_MODULE_CACHE_PATH="$MOD_CACHE"
export SWIFT_MODULECACHE_PATH="$MOD_CACHE"
export TMPDIR="/tmp"

cd "$PROJECT_DIR"

echo "==> Compiling Uranus (release)..."
SDK_PATH="$(xcrun --show-sdk-path)"
BIN_PATH="$BUILD_DIR/Uranus-bin"

swiftc \
  -O \
  -parse-as-library \
  -swift-version 5 \
  -target arm64-apple-macosx14.0 \
  -sdk "$SDK_PATH" \
  -module-cache-path "$MOD_CACHE" \
  -Xcc -fmodules-cache-path="$MOD_CACHE" \
  -framework AppKit -framework WebKit \
  -framework SwiftUI \
  -framework ServiceManagement \
  -framework QuartzCore \
  "$PROJECT_DIR/Sources/Uranus/HubDockLayout.swift" \
  "$PROJECT_DIR/Sources/Uranus/HubDockMetadata.swift" \
  "$PROJECT_DIR/Sources/Uranus/SessionHubDock.swift" \
  "$PROJECT_DIR/Sources/Uranus/SessionHubView.swift" \
  "$PROJECT_DIR/Sources/Uranus/Theme.swift" \
  "$PROJECT_DIR/Sources/Uranus/Models.swift" \
  "$PROJECT_DIR/Sources/Uranus/AgentIcons.swift" \
  "$PROJECT_DIR/Sources/Uranus/ProcessEngine.swift" \
  "$PROJECT_DIR/Sources/Uranus/SettingsAndLogsViews.swift" \
  "$PROJECT_DIR/Sources/Uranus/UranusPanelView.swift" \
  "$PROJECT_DIR/Sources/Uranus/StatusBarController.swift" \
  "$PROJECT_DIR/Sources/Uranus/UranusApp.swift" \
  -o "$BIN_PATH"

echo "==> Generating AppIcon.icns..."
rm -rf "$ICONSET_DIR" "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
swift \
  -sdk "$SDK_PATH" \
  -module-cache-path "$MOD_CACHE" \
  "$PROJECT_DIR/scripts/make_icon.swift" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "==> Assembling Uranus.app..."
cp -R "$PROJECT_DIR/Sources/Uranus/SessionHub" "$APP_BUNDLE/Contents/Resources/"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/Uranus"
chmod +x "$APP_BUNDLE/Contents/MacOS/Uranus"
rm -f "$BIN_PATH"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>Uranus</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.uranus.launcher</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Uranus</string>
    <key>CFBundleDisplayName</key>
    <string>Uranus</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
</dict>
</plist>
EOF

echo "==> Fixing permissions & code signing..."
chmod -R a+rX "$APP_BUNDLE"
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
SIGN_ID="${URANUS_SIGN_IDENTITY:-Hakimi Local Codesign}"
if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$SIGN_ID\""; then
  echo "    Using stable local certificate: $SIGN_ID"
  codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"
else
  echo "    Using ad-hoc signature (-)"
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

echo "==> Built successfully: $APP_BUNDLE"
