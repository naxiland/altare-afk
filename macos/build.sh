#!/bin/bash
# 构建 macOS App：universal（arm64 + x86_64）与 Intel 单独版本
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/macos/Sources"
CORE="$ROOT/core/extract_accounts.py"
OUT="$ROOT/dist"
mkdir -p "$OUT"

# 版本号：改这一处即可，Info.plist 与 Release 一致
VERSION="${VERSION:-1.3.0}"

make_app() {
  local APP="$1" BIN="$2"
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Altare AFK</string>
  <key>CFBundleDisplayName</key><string>Altare AFK</string>
  <key>CFBundleIdentifier</key><string>com.altare.afk.app</string>
  <key>CFBundleExecutable</key><string>AltareAFK</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
  cp "$CORE" "$APP/Contents/Resources/"
  cp "$ROOT/macos/Resources/"* "$APP/Contents/Resources/"
  cp "$BIN" "$APP/Contents/MacOS/AltareAFK"
  chmod +x "$APP/Contents/MacOS/AltareAFK"
  # 使用固定签名身份，保证 App 更新后 TCC 授权（完全磁盘访问）不失效
  if security find-identity -v -p codesigning 2>/dev/null | grep -q "Altare AFK Developer"; then
    codesign --force --deep --sign "Altare AFK Developer" "$APP" 2>/dev/null || true
  else
    codesign --force --deep --sign - "$APP" 2>/dev/null || true
  fi
}

SOURCES=(
  "$SRC/Models.swift"
  "$SRC/ThemeStore.swift"
  "$SRC/Engine.swift"
  "$SRC/PanelStyle.swift"
  "$SRC/PanelRootView.swift"
  "$SRC/ContentView.swift"
  "$SRC/SMAppServiceProxy.swift"
  "$SRC/BadgeRenderer.swift"
  "$SRC/StatusBarController.swift"
  "$SRC/SettingsView.swift"
  "$SRC/AltareAFKApp.swift"
)

echo "==> 编译 arm64"
swiftc -O -parse-as-library -target arm64-apple-macosx13.0 "${SOURCES[@]}" -o "$OUT/altare_arm64"

echo "==> 编译 x86_64"
swiftc -O -parse-as-library -target x86_64-apple-macosx13.0 "${SOURCES[@]}" -o "$OUT/altare_x86_64"

echo "==> 生成 universal"
lipo -create -output "$OUT/altare_universal" "$OUT/altare_arm64" "$OUT/altare_x86_64"

make_app "$OUT/Altare AFK (Universal).app" "$OUT/altare_universal"
make_app "$OUT/Altare AFK (Intel).app" "$OUT/altare_x86_64"

# 打包为 zip，便于作为 Release 附件分发（保留 .app 目录结构）
if command -v ditto >/dev/null 2>&1; then
  ditto -c -k --sequesterRsrc --keepParent "$OUT/Altare AFK (Universal).app" "$OUT/Altare-AFK-Universal.zip"
  ditto -c -k --sequesterRsrc --keepParent "$OUT/Altare AFK (Intel).app" "$OUT/Altare-AFK-Intel.zip"
fi

echo "完成:"
echo "  $OUT/Altare AFK (Universal).app"
echo "  $OUT/Altare AFK (Intel).app"
echo "  $OUT/Altare-AFK-Universal.zip"
echo "  $OUT/Altare-AFK-Intel.zip"
