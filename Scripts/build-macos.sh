#!/usr/bin/env bash
set -euo pipefail

# 说明：无参数构建 macOS Universal（Apple Silicon + Intel）版 AI 网关桌面端并打包 DMG 与 ZIP。
# 作用：在 GitHub Actions macos-latest 或本地 Mac 上自动完成单文件行数核验、JS 检查、单元测试与安装包产出。

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
DIST_DIR="$ROOT_DIR/dist"
APP_NAME="AI 网关"
EXEC_NAME="GatewayDesktopMac"
BUNDLE_ID="com.aicounttools.gatewaydesktop"
APP_VERSION="1.0.0"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
DMG_PATH="$DIST_DIR/AI-Gateway-macOS-Universal.dmg"
ZIP_PATH="$DIST_DIR/AI-Gateway-macOS-Universal.zip"

rm -rf "$BUILD_DIR" "$DIST_DIR"
mkdir -p "$BUILD_DIR" "$DIST_DIR"

echo "==> 1. 检查所有 Swift 源码单文件不超过 600 行"
while IFS= read -r file; do
  lines=$(wc -l < "$file")
  printf "  %-42s %4d 行\n" "${file#$ROOT_DIR/}" "$lines"
  if [ "$lines" -gt 600 ]; then
    echo "错误：$file 超过 600 行限制（$lines 行）" >&2
    exit 1
  fi
done < <(find "$ROOT_DIR/Sources" "$ROOT_DIR/Tests" -name "*.swift" | sort)

echo "==> 2. 检查内嵌 JS 脚本语法"
if command -v node >/dev/null 2>&1; then
  node -e '
    const fs = require("fs");
    const src = fs.readFileSync(process.argv[1], "utf8");
    const matches = [...src.matchAll(/#"""\r?\n([\s\S]*?)\r?\n"""#/g)];
    if (matches.length !== 2) {
      throw new Error("Expected 2 JS blocks in GatewayWebScripts.swift, found " + matches.length);
    }
    matches.forEach((m, i) => { new Function(m[1]); console.log("  JS block #" + (i + 1) + ": PASS"); });
  ' "$ROOT_DIR/Sources/GatewayWebScripts.swift"
fi

echo "==> 3. 编译并运行 macOS 离线单元测试"
swiftc \
  -O \
  -swift-version 5 \
  -parse-as-library \
  "$ROOT_DIR/Sources/GatewayHttpClient.swift" \
  "$ROOT_DIR/Sources/CertBundleBuilder.swift" \
  "$ROOT_DIR/Sources/CodexDiagnostics.swift" \
  "$ROOT_DIR/Sources/CodexConfigManager.swift" \
  "$ROOT_DIR/Tests/CodexConfigTests.swift" \
  -framework Foundation \
  -framework Security \
  -o "$BUILD_DIR/CodexConfigTests"
"$BUILD_DIR/CodexConfigTests"

echo "==> 4. 生成 AppIcon.icns 与菜单栏图标"
ICON_SRC="$ROOT_DIR/Assets/gateway-icon.png"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
for sz in 16 32 64 128 256; do
  sips -z "$sz" "$sz" "$ICON_SRC" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
done
cp "$ICONSET_DIR/icon_32x32.png" "$ICONSET_DIR/icon_16x16@2x.png"
cp "$ICONSET_DIR/icon_64x64.png" "$ICONSET_DIR/icon_32x32@2x.png"
cp "$ICONSET_DIR/icon_256x256.png" "$ICONSET_DIR/icon_128x128@2x.png"
rm -f "$ICONSET_DIR/icon_64x64.png"
sips -z 512 512 "$ICON_SRC" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
cp "$ICONSET_DIR/icon_256x256@2x.png" "$ICONSET_DIR/icon_512x512.png"
sips -z 1024 1024 "$ICON_SRC" --out "$ICONSET_DIR/icon_512x512@2x.png" >/dev/null
iconutil -c icns "$ICONSET_DIR" -o "$BUILD_DIR/AppIcon.icns"
sips -z 36 36 "$ICON_SRC" --out "$BUILD_DIR/menubar-icon.png" >/dev/null

echo "==> 5. 编译 arm64 + x86_64 通用二进制（Universal）"
SDK_PATH="$(xcrun --show-sdk-path)"
SWIFT_SOURCES=(
  "$ROOT_DIR/Sources/GatewayHttpClient.swift"
  "$ROOT_DIR/Sources/CertBundleBuilder.swift"
  "$ROOT_DIR/Sources/CodexDiagnostics.swift"
  "$ROOT_DIR/Sources/CodexConfigManager.swift"
  "$ROOT_DIR/Sources/GatewayWebScripts.swift"
  "$ROOT_DIR/Sources/GatewayBridgeController.swift"
  "$ROOT_DIR/Sources/GatewayWindowController.swift"
  "$ROOT_DIR/Sources/AppMain.swift"
)

for arch in arm64 x86_64; do
  echo "  -> 编译 ${arch}-apple-macos12.0"
  swiftc \
    -O \
    -swift-version 5 \
    -parse-as-library \
    -target "${arch}-apple-macos12.0" \
    -sdk "$SDK_PATH" \
    "${SWIFT_SOURCES[@]}" \
    -framework Foundation \
    -framework AppKit \
    -framework WebKit \
    -framework Security \
    -o "$BUILD_DIR/${EXEC_NAME}-${arch}"
done

lipo -create \
  "$BUILD_DIR/${EXEC_NAME}-arm64" \
  "$BUILD_DIR/${EXEC_NAME}-x86_64" \
  -output "$BUILD_DIR/${EXEC_NAME}"
lipo -info "$BUILD_DIR/${EXEC_NAME}"

echo "==> 6. 组装 ${APP_NAME}.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BUILD_DIR/${EXEC_NAME}" "$APP_BUNDLE/Contents/MacOS/${EXEC_NAME}"
chmod +x "$APP_BUNDLE/Contents/MacOS/${EXEC_NAME}"
cp "$BUILD_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$BUILD_DIR/menubar-icon.png" "$APP_BUNDLE/Contents/Resources/menubar-icon.png"

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>${EXEC_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>12.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
  </dict>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> 7. 打包 DMG 与 ZIP"
DMG_STAGING="$BUILD_DIR/dmg-staging"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"
hdiutil create \
  -volname "${APP_NAME}" \
  -srcfolder "$DMG_STAGING" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

(cd "$DIST_DIR" && ditto -c -k --sequesterRsrc --keepParent "${APP_NAME}.app" "$ZIP_PATH")

echo "==> 构建完成："
ls -lh "$DMG_PATH" "$ZIP_PATH"
