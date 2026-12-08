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

# 拷贝 SwiftPM 生成的资源 bundle（含 String Catalog 等）到 app Resources
if compgen -G "$BUILD_DIR/QieXuXing_QieXuXing.bundle/*" > /dev/null 2>&1; then
  cp -R "$BUILD_DIR/QieXuXing_QieXuXing.bundle" "$APP/Contents/Resources/"
fi

echo "✓ 完成：$APP"
echo "  运行：open $APP"
