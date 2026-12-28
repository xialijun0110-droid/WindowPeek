#!/bin/bash
# 使用系统自带的 Swift 工具链构建通用应用及可拖放安装的磁盘映像。
set -euo pipefail
cd "$(dirname "$0")"
out="${1:-$PWD/dist}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
build="$(mktemp -d "${TMPDIR:-/tmp}/WindowPeek.XXXXXXXX")"
app="$build/Install/WindowPeek.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
dmg="$out/WindowPeek-$version.dmg"
if [[ -e "$dmg" ]]; then echo "输出文件已存在，请指定新目录 $dmg" >&2; exit 1; fi
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$build/ModuleCache}"

for arch in arm64 x86_64; do
    xcrun swiftc -swift-version 5 -O -whole-module-optimization -module-name WindowPeek \
        -target "$arch-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
        Sources/WindowPeek/*.swift -o "$build/$arch"
done
lipo -create "$build/arm64" "$build/x86_64" -output "$app/Contents/MacOS/WindowPeek"
cp Resources/Info.plist "$app/Contents/"
cp Resources/WindowPeek.icns LICENSE "$app/Contents/Resources/"
plutil -lint "$app/Contents/Info.plist"
codesign --force --options runtime --sign "${CODE_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict --deep "$app"
ln -s /Applications "$build/Install/Applications"
hdiutil create -volname WindowPeek -srcfolder "$build/Install" -format UDZO -fs HFS+ "$dmg"
hdiutil verify "$dmg"
ditto "$app" "$out/WindowPeek.app"
echo "$dmg"
