#!/bin/bash
# ./build.sh [输出目录] 构建通用安装包。发布时设置 SIGN_UPDATES=1，另生成已签名的 appcast.xml。
set -euo pipefail
cd "$(dirname "$0")"
out="${1:-$PWD/dist}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
build="$(mktemp -d "${TMPDIR:-/tmp}/WindowPeek.XXXXXXXX")"
trap 'rm -rf -- "$build"' EXIT
plistValue() { /usr/libexec/PlistBuddy -c "Print :$1" Resources/Info.plist; }
plutil -lint Resources/Info.plist
product="$(plistValue CFBundleDisplayName)"
[[ -n "$product" && "$product" != */* && "$product" == "$(plistValue CFBundleName)" ]] || {
    echo "应用显示名无效或与应用名不一致。" >&2
    exit 1
}
app="$build/Install/$product.app"
mkdir -p "$app/Contents/"{MacOS,Resources,Frameworks} "$build/release"
version="$(plistValue CFBundleShortVersionString)"
account="$(plistValue CFBundleIdentifier)"
name="$product-$version.dmg"
# Sparkle 以临时文件名生成下载地址。已安装的旧版只为这个地址提供备用下载。
dmg="$build/release/WindowPeek-$version.dmg"
if [[ -e "$out/$name" || -e "$out/appcast.xml" ]]; then
    echo "该目录已有发布文件，请指定新目录。" >&2
    exit 1
fi
identity="${CODE_SIGN_IDENTITY:--}"
localSigning="${WINDOWPEEK_LOCAL_SIGNING:-0}"
if [[ "$localSigning" == 1 ]]; then
    pinned="$(cat Resources/SigningIdentity.txt)"
    identity="${CODE_SIGN_IDENTITY:-$pinned}"
    if [[ ! "$pinned" =~ ^[0-9A-F]{40}$ || "$identity" != "$pinned" || -n "${NOTARY_PROFILE:-}" ]]; then
        echo "固定签名证书不匹配或指定了不兼容的公证配置。" >&2
        exit 1
    fi
elif [[ "$localSigning" != 0 || ( "${SIGN_UPDATES:-0}" == 1 && "$identity" == "-" ) ]]; then
    echo "更新包必须使用固定证书或 Developer ID 签名。" >&2
    exit 1
fi
if [[ -n "${NOTARY_PROFILE:-}" && "$identity" == "-" ]]; then
    echo "公证需要 Developer ID Application 签名，请设置 CODE_SIGN_IDENTITY。" >&2
    exit 1
fi
if [[ -z "${NOTARY_PROFILE:-}" ]]; then
    echo "此安装包未经过 Apple 公证，从网上下载后首次打开可能被 macOS 拦截。" >&2
fi

url="$(awk -F'"' '/^[[:space:]]*url: / {print $2}' Package.swift)"
checksum="$(awk -F'"' '/^[[:space:]]*checksum: / {print $2}' Package.swift)"
[[ "$url" == https://github.com/sparkle-project/Sparkle/releases/download/* && "$checksum" =~ ^[0-9a-f]{64}$ ]]
if [[ -n "${SPARKLE_ARCHIVE:-}" ]]; then
    cp "$SPARKLE_ARCHIVE" "$build/Sparkle.zip"
else
    curl --proto '=https' --proto-redir '=https' --fail --silent --show-error --location --retry 2 "$url" -o "$build/Sparkle.zip"
fi
(cd "$build" && echo "$checksum  Sparkle.zip" | shasum -a 256 -c -)
ditto -xk "$build/Sparkle.zip" "$build/sparkle"
bin="$build/sparkle/bin"
if [[ "${SIGN_UPDATES:-0}" == 1 ]]; then
    # 私钥仅通过官方工具从独立的钥匙串账户获取，禁止构建时替换密钥。
    pub="$("$bin/generate_keys" --account "$account" -p)"
    if [[ "$pub" != "$(plistValue SUPublicEDKey)" ]]; then
        echo "更新公钥与本机密钥不匹配，停止发布。" >&2
        exit 1
    fi
fi

frameworks="$app/Contents/Frameworks"
fw="$frameworks/Sparkle.framework"
ditto "$build/sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$fw"
cp "$build/sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE"
cp Resources/Info.plist "$app/Contents/"
cp Resources/WindowPeek.icns LICENSE "$app/Contents/Resources/"
ditto Sources/WindowPeek/SettingsArt "$app/Contents/Resources/SettingsArt"
helperID="$account.FanHelper232"
helper="$app/Contents/MacOS/FanHelper232"
daemon="Resources/$helperID.plist"
plutil -lint "$daemon"
if [[ "$(plutil -extract Label raw "$daemon")" != "$helperID" ||
      "$(plutil -extract BundleProgram raw "$daemon")" != "Contents/MacOS/FanHelper232" ||
      "$(plutil -extract MachServices raw -expect dictionary "$daemon")" != "$helperID" ||
      "$(/usr/libexec/PlistBuddy -c "Print :MachServices:$helperID" "$daemon")" != true ]] ||
   plutil -type RunAtLoad "$daemon" &>/dev/null || plutil -type KeepAlive "$daemon" &>/dev/null; then
    echo "风扇服务的标识、路径或按需启动配置不正确。" >&2
    exit 1
fi
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$build/ModuleCache}"
for arch in arm64 x86_64; do
    xcrun swiftc -swift-version 5 -O -whole-module-optimization -module-name WindowPeek \
        -target "$arch-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
        -F "$frameworks" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
        Sources/WindowPeek/*.swift -o "$build/$arch"
    xcrun swiftc -swift-version 5 -O -whole-module-optimization -module-name FanHelper \
        -target "$arch-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
        -D FAN_HELPER -parse-as-library Sources/WindowPeek/{ThermalReader,FanControlCore,FanIPC}.swift \
        Helpers/FanHelper.swift -o "$build/FanHelper-$arch"
done
lipo -create "$build/arm64" "$build/x86_64" -output "$app/Contents/MacOS/WindowPeek"

# 临时签名仅检查编译，不分发特权服务。独立签名避免继承主程序的库验证例外。
if [[ "$identity" != "-" ]]; then
    mkdir -p "$app/Contents/Library/LaunchDaemons"
    install -m 644 "$daemon" "$app/Contents/Library/LaunchDaemons/"
    lipo -create "$build/FanHelper-arm64" "$build/FanHelper-x86_64" -output "$helper"
    if [[ "$localSigning" == 1 ]]; then
        timestamp=--timestamp=none
        helperRule="certificate leaf = H\"$pinned\""
    else
        timestamp=--timestamp
        helperRule="anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    fi
    codesign --force "$timestamp" --options runtime --sign "$identity" -i "$helperID" "$helper"
    codesign --verify --strict --all-architectures -R="identifier \"$helperID\" and $helperRule" "$helper"
    for arch in arm64 x86_64; do
        lipo "$helper" -verify_arch "$arch"
        entitlements="$(codesign -d --arch "$arch" --entitlements - "$helper" 2>/dev/null)"
        if [[ -n "$entitlements" ]]; then
            echo "风扇服务不应包含额外的签名授权。" >&2
            exit 1
        fi
    done
fi

if [[ "$identity" == "-" || "$localSigning" == 1 ]]; then
    # 两种本地签名都没有 Apple Team ID。保留经校验的原厂 Sparkle 签名。
    codesign --force --options runtime --timestamp=none --sign "$identity" --entitlements Resources/LocalBuild.entitlements "$app"
    if [[ "$localSigning" == 1 ]]; then
        codesign --verify --strict --all-architectures -R="identifier \"$account\" and certificate leaf = H\"$pinned\"" "$app"
    fi
else
    nested="$fw/Versions/B"
    for part in "$nested"/XPCServices/*.xpc "$nested/Autoupdate" "$nested/Updater.app" "$fw" "$app"; do
        codesign --force --timestamp --options runtime --sign "$identity" "$part"
    done
fi
codesign --verify --strict --deep --all-architectures "$app"
ln -s /Applications "$build/Install/Applications"
hdiutil create -volname "$product" -srcfolder "$build/Install" -format UDZO -fs HFS+ "$dmg"
if [[ "$identity" != "-" && "$localSigning" == 0 ]]; then
    codesign --timestamp --sign "$identity" -i "$account.dmg" "$dmg"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$dmg"
        xcrun stapler validate "$dmg"
    fi
fi
hdiutil verify "$dmg"

# 签名后不再改动 DMG。latest 指向更新清单，安装包始终指向固定版本。
if [[ "${SIGN_UPDATES:-0}" == 1 ]]; then
    feed="$(plistValue SUFeedURL)"
    repo="${feed%/releases/latest/download/appcast.xml}"
    "$bin/generate_appcast" --account "$account" --maximum-deltas 0 \
        --download-url-prefix "$repo/releases/download/v$version/" --link "$repo" "$build/release"
    appcast="$build/release/appcast.xml"
    "$bin/sign_update" --account "$account" --verify "$appcast"
    # 清单自身的签名不代表其中的安装包签名与最终 DMG 一致。本次仅发布一个完整包。
    dmgSignature="$(/usr/bin/xmllint --nonet --xpath '
        string(/rss/channel/item/enclosure[count(//enclosure) = 1]/@*[
            local-name() = "edSignature" and namespace-uri() = "http://www.andymatuschak.org/xml-namespaces/sparkle"
        ])' "$appcast")"
    if [[ -z "$dmgSignature" ]]; then
        echo "更新清单应包含唯一的 enclosure 及其 Sparkle 签名，停止发布。" >&2
        exit 1
    fi
    "$bin/sign_update" --account "$account" --verify "$dmg" "$dmgSignature"
    cp "$appcast" "$out/"
fi
# 不额外导出 .app，避免 Spotlight 搜到各个构建目录里的副本。
cp "$dmg" "$out/$name"
echo "$out/$name"
