#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
BUILD_DIR="$PROJECT_DIR/build"
DIST_DIR="$PROJECT_DIR/dist"
STAGE_DIR="$BUILD_DIR/release-stage"
APP_BUNDLE="$BUILD_DIR/Uranus.app"
MOD_CACHE="/tmp/uranus-module-cache"
VERSION="1.0.0"

mkdir -p "$BUILD_DIR" "$DIST_DIR" "$MOD_CACHE"
export CLANG_MODULE_CACHE_PATH="$MOD_CACHE"
export SWIFT_MODULECACHE_PATH="$MOD_CACHE"
export TMPDIR="/tmp"

cd "$PROJECT_DIR"
SDK_PATH="$(xcrun --show-sdk-path)"

SOURCES=(
  "$PROJECT_DIR/Sources/Uranus/HubDockLayout.swift"
  "$PROJECT_DIR/Sources/Uranus/HubDockMetadata.swift"
  "$PROJECT_DIR/Sources/Uranus/SessionHubDock.swift"
  "$PROJECT_DIR/Sources/Uranus/SessionHubView.swift"
  "$PROJECT_DIR/Sources/Uranus/Theme.swift"
  "$PROJECT_DIR/Sources/Uranus/Models.swift"
  "$PROJECT_DIR/Sources/Uranus/AgentIcons.swift"
  "$PROJECT_DIR/Sources/Uranus/ProcessEngine.swift"
  "$PROJECT_DIR/Sources/Uranus/SettingsAndLogsViews.swift"
  "$PROJECT_DIR/Sources/Uranus/UranusPanelView.swift"
  "$PROJECT_DIR/Sources/Uranus/StatusBarController.swift"
  "$PROJECT_DIR/Sources/Uranus/UranusApp.swift"
)

echo "==> Compiling arm64 slice..."
swiftc -O -parse-as-library -swift-version 5 \
  -target arm64-apple-macosx14.0 \
  -sdk "$SDK_PATH" \
  -module-cache-path "$MOD_CACHE" \
  -Xcc -fmodules-cache-path="$MOD_CACHE" \
  -framework AppKit -framework WebKit -framework SwiftUI -framework ServiceManagement -framework QuartzCore \
  "${SOURCES[@]}" \
  -o "$BUILD_DIR/Uranus-arm64"

echo "==> Compiling x86_64 slice (for Intel Mac compatibility)..."
if swiftc -O -parse-as-library -swift-version 5 \
  -target x86_64-apple-macosx14.0 \
  -sdk "$SDK_PATH" \
  -module-cache-path "$MOD_CACHE" \
  -Xcc -fmodules-cache-path="$MOD_CACHE" \
  -framework AppKit -framework WebKit -framework SwiftUI -framework ServiceManagement -framework QuartzCore \
  "${SOURCES[@]}" \
  -o "$BUILD_DIR/Uranus-x86_64"; then
  echo "==> Creating Universal Binary (arm64 + x86_64)..."
  lipo -create "$BUILD_DIR/Uranus-arm64" "$BUILD_DIR/Uranus-x86_64" -output "$BUILD_DIR/Uranus-bin"
  rm -f "$BUILD_DIR/Uranus-arm64" "$BUILD_DIR/Uranus-x86_64"
else
  echo "==> x86_64 slice skipped; using arm64 binary..."
  mv "$BUILD_DIR/Uranus-arm64" "$BUILD_DIR/Uranus-bin"
fi

echo "==> Generating AppIcon.icns..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
swift -sdk "$SDK_PATH" -module-cache-path "$MOD_CACHE" \
  "$PROJECT_DIR/scripts/make_icon.swift" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "==> Assembling Uranus.app..."
cp -R "$PROJECT_DIR/Sources/Uranus/SessionHub" "$APP_BUNDLE/Contents/Resources/"
mv "$BUILD_DIR/Uranus-bin" "$APP_BUNDLE/Contents/MacOS/Uranus"
chmod +x "$APP_BUNDLE/Contents/MacOS/Uranus"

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

echo "==> Fixing permissions & code signing (ad-hoc)..."
chmod -R a+rX "$APP_BUNDLE"
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Preparing release stage..."
rm -rf "$STAGE_DIR" "$DIST_DIR/Uranus-v${VERSION}-macOS.zip" "$DIST_DIR/Uranus-v${VERSION}-macOS.dmg"
mkdir -p "$STAGE_DIR"
cp -R "$APP_BUNDLE" "$STAGE_DIR/Uranus.app"
ln -s /Applications "$STAGE_DIR/Applications"

cat > "$STAGE_DIR/首次打开说明.txt" << 'EOF'
Uranus (天王星) · macOS 顶部状态栏 AI 启动器
=============================================

【安装方式】
1. 将 Uranus.app 拖入 Applications（应用程序）文件夹。
2. 双击启动，顶部菜单栏会出现倾斜星环小行星图标（不会占用 Dock 栏）。

【如果首次打开提示“无法验证开发者”或“已损坏”】
因为是内部自编译的本地应用，未经过 Apple 公证，macOS 下载隔离机制会拦截一次。
打开「终端」执行下面一行命令即可立即放行：

    xattr -cr /Applications/Uranus.app

（或者在「系统设置 → 隐私与安全性」最底部点击“仍要打开”。）

【自定义路径】
点击菜单栏图标 → 右下角「设置」图标，即可可视化修改任意 Agent 的脚本路径、应用路径或增删入口，无需手改文件。
EOF

echo "==> Creating ZIP archive..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$DIST_DIR/Uranus-v${VERSION}-macOS.zip"

echo "==> Creating DMG installer..."
if hdiutil create -volname "Uranus" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DIST_DIR/Uranus-v${VERSION}-macOS.dmg"; then
  echo "==> DMG created successfully."
else
  echo "==> DMG creation skipped in sandbox (will retry if needed)."
fi

echo "==> Verifying binary architectures & artifacts..."
file "$APP_BUNDLE/Contents/MacOS/Uranus"
ls -lh "$DIST_DIR"
