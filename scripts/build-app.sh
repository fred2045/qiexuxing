#!/usr/bin/env bash
# 把 SwiftPM 构建产物打包成 .app（菜单栏常驻应用）。
# 用法：bash scripts/build-app.sh [debug|release]
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUILD_DIR=".build/$CONFIG"
APP="$ROOT/QieXuXing.app"

echo "▶ 构建 ($CONFIG)..."
swift build --disable-sandbox -c "$CONFIG"

BIN="$BUILD_DIR/QieXuXing"
if [[ ! -f "$BIN" ]]; then
  echo "✗ 找不到可执行文件 $BIN"
  exit 1
fi

echo "▶ 打包 $APP ..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/QieXuXing"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"

# App 图标（.icns）：由 design/icons/AppIcon.iconset 生成，若存在则打进 bundle。
if [[ -f "$ROOT/design/icons/app-icon.icns" ]]; then
  cp "$ROOT/design/icons/app-icon.icns" "$APP/Contents/Resources/AppIcon.icns"
  # Info.plist 里 CFBundleIconFile 指向 AppIcon（不含扩展名）。
  /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$APP/Contents/Info.plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi

# 状态栏图标：直接拷到主 Resources，代码用 Bundle.main 加载。
# 不依赖 SwiftPM 的资源子 bundle（Bundle.module 在命令行打包的 app 里解析不到）。
for icon in statusbar-working statusbar-resting; do
  for suffix in "" "@2x"; do
    src="$ROOT/design/icons/${icon}${suffix}.png"
    [[ -f "$src" ]] && cp "$src" "$APP/Contents/Resources/"
  done
done

# 拷贝 SwiftPM 生成的资源 bundle（含 String Catalog 等）到 app Resources
if compgen -G "$BUILD_DIR/QieXuXing_QieXuXing.bundle/*" > /dev/null 2>&1; then
  cp -R "$BUILD_DIR/QieXuXing_QieXuXing.bundle" "$APP/Contents/Resources/"
fi

# 把 xcstrings 编译成 .lproj/Localizable.strings：运行时的 localizedString
# 不读 xcstrings 源文件，没有这一步语言切换不会生效。
python3 "$ROOT/scripts/compile-xcstrings.py" \
  "$ROOT/Sources/QieXuXing/Resources/Localizable.xcstrings" \
  "$APP/Contents/Resources"

# 固定 identifier 签名：SwiftPM 产物的默认签名 identifier 是 "QieXuXing-<哈希>"，
# 哈希随二进制每次变化，导致 macOS 的 TCC 隐私授权（如 Documents 弹窗）无法
# 记住"上次允许过"，每次重打包重启都重新弹窗。这里用固定 bundle id 做 ad-hoc
# 签名，让身份稳定下来，授权得以持久化。
echo "▶ 固定 identifier 签名 (dev.fred.qiexuxing)..."
codesign --force --sign - \
  --identifier "dev.fred.qiexuxing" \
  --options runtime \
  "$APP" >/dev/null 2>&1 || true
codesign --force --sign - \
  --identifier "dev.fred.qiexuxing" \
  "$APP/Contents/MacOS/QieXuXing" >/dev/null 2>&1 || true

echo "✓ 完成：$APP"
echo "  运行：open $APP"
