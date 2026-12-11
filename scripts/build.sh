#!/bin/bash
# Build Ferry.app  —  usage: ./scripts/build.sh
# Needs: Xcode Command Line Tools (swift), and vendor/mihomo (downloaded automatically if missing).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="1.0.0"
MIHOMO_VERSION="v1.19.34"
APP="dist/Ferry.app"

# 1. core binary (universal: Apple Silicon + Intel)
if [ ! -x vendor/mihomo ]; then
  echo "==> 下载 mihomo ${MIHOMO_VERSION}"
  mkdir -p vendor
  base="https://github.com/MetaCubeX/mihomo/releases/download/${MIHOMO_VERSION}"
  curl -fL --retry 2 -o vendor/arm.gz   "${base}/mihomo-darwin-arm64-${MIHOMO_VERSION}.gz"
  curl -fL --retry 2 -o vendor/amd.gz   "${base}/mihomo-darwin-amd64-compatible-${MIHOMO_VERSION}.gz"
  gunzip -f vendor/arm.gz vendor/amd.gz
  lipo -create vendor/arm vendor/amd -output vendor/mihomo
  rm -f vendor/arm vendor/amd
  chmod +x vendor/mihomo
fi

# 2. compile
echo "==> 编译"
# Universal (Apple Silicon + Intel) in one go when the toolchain supports it; otherwise native only.
if swift build -c release --arch arm64 --arch x86_64; then
  BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Ferry"
else
  echo "（当前编译器不支持一次编译两种架构，改为只编译本机架构）"
  swift build -c release
  BIN="$(swift build -c release --show-bin-path)/Ferry"
fi
if [ ! -f "$BIN" ]; then
  BIN="$(find .build -type f -name Ferry -perm -u+x -newer Package.swift | head -1)"
fi
[ -f "$BIN" ] || { echo "找不到编译结果"; exit 1; }
lipo -info "$BIN"

# 3. bundle
echo "==> 打包"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Ferry"
cp vendor/mihomo "$APP/Contents/Resources/mihomo"

if [ ! -f build/AppIcon.icns ]; then
  mkdir -p build
  swift scripts/make-icon.swift build/icon-1024.png
  rm -rf build/AppIcon.iconset && mkdir -p build/AppIcon.iconset
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon-1024.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
    d=$((s * 2))
    sips -z $d $d build/icon-1024.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.ferry.app</string>
  <key>CFBundleName</key><string>Ferry</string>
  <key>CFBundleDisplayName</key><string>Ferry</string>
  <key>CFBundleExecutable</key><string>Ferry</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Ferry ${VERSION} · core: mihomo ${MIHOMO_VERSION} (GPL-3.0)</string>
</dict>
</plist>
PLIST

# 4. ad-hoc sign (no Apple developer account needed)
echo "==> 签名"
# 内核的签名标识符必须带点（com.ferry.core）。macOS 27 起，标识符不带点的本地签名程序
# 读系统连接表只能拿到空表头，内核就认不出连接是哪个应用发起的，按应用设的规则全部失效。
codesign --force --sign - --identifier com.ferry.core "$APP/Contents/Resources/mihomo"
codesign --force --sign - "$APP"
codesign --verify --verbose=1 "$APP"

# 5. zip
( cd dist && rm -f "Ferry-${VERSION}.zip" && ditto -c -k --keepParent Ferry.app "Ferry-${VERSION}.zip" )
echo "==> 完成：$APP  以及  dist/Ferry-${VERSION}.zip"
