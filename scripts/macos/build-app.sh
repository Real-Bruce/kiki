#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

if [[ $# -lt 1 || $# -gt 2 || ! "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ||
    ( $# == 2 && "$2" != --for-dmg ) ]]; then
    printf '用法：%s <构建目录名> [--for-dmg]\n' "$0" >&2
    exit 2
fi

destination="$root/dist/macos/$1"
if [[ -e "$destination" ]]; then
    printf '交付目录已存在：%s\n' "$destination" >&2
    exit 2
fi

version="$("$root/scripts/release-version.sh" --macos)"
build_number="$(git rev-list --count HEAD)"
if [[ "${2:-}" == --for-dmg ]]; then
    # 分发用中间包不读取本机开发证书。正式签名在封装 DMG 前进行。
    identity=-
else
    identity="$(macos_signing_identity)"
fi

mkdir -p "$artifacts" "$root/dist/macos"
staging="$(mktemp -d "$root/dist/macos/.build.XXXXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
app="$staging/kiki.app"

if [[ "$identity" != - ]]; then
    printf 'KIKI_SIGNING_IDENTITY = %s\nMARKETING_VERSION = %s\nCURRENT_PROJECT_VERSION = %s\n' \
        "$identity" "$version" "$build_number" > "$staging/Signing.xcconfig"
    mv -f "$staging/Signing.xcconfig" "$artifacts/Signing.xcconfig"
fi

build_rust --release
if [[ "$identity" != - ]] && has_xcode; then
    products="$artifacts/XcodeProducts"
    xcodebuild "${xcode_options[@]}" -scheme Kiki -configuration Release \
        "CONFIGURATION_BUILD_DIR=$products" build >&2
    ditto "$products/kiki.app" "$app"
else
    printf '使用 swiftc 构建 SwiftUI 应用。\n' >&2
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$macos_app/Settings/Info.plist" "$app/Contents/Info.plist"
    plutil -replace CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$build_number" "$app/Contents/Info.plist"
    cp "$macos_app/Settings/Kiki.icns" "$app/Contents/Resources/"
    cp LICENSE "$app/Contents/Resources/LICENSE.txt"
    link_flags=()
    for framework in "${frameworks[@]}"; do link_flags+=(-framework "$framework"); done
    xcrun swiftc -swift-version 5 -O -whole-module-optimization -warnings-as-errors \
        -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target arm64-apple-macosx14.0 \
        -I "$header_dir" -L "$CARGO_TARGET_DIR/$target/release" -lkiki_macos \
        "${link_flags[@]}" "$macos_app"/Kiki/*.swift "$macos_app"/Kiki/Bridge/*.swift -o "$app/Contents/MacOS/kiki"
    codesign --force --sign "$identity" "$app"
fi

if [[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" != "$version" ||
      "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" != "$build_number" ]]; then
    echo "应用版本或构建号不符，预期为 $version ($build_number)。" >&2
    exit 1
fi
executable="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Contents/Info.plist")"
binary="$app/Contents/MacOS/$executable"
if [[ "$(xcrun lipo -archs "$binary")" != arm64 ]]; then
    echo 'macOS 应用架构必须为 arm64。' >&2
    exit 1
fi
build_version="$(xcrun vtool -show-build "$binary")"
printf '%s\n' "$build_version"
printf '%s\n' "$build_version" | awk '$1 == "minos" && $2 == "14.0" { valid=1 } END { exit !valid }'
requirement='identifier "com.realbruce.kiki"'
if [[ "$identity" != - ]]; then
    requirement+=" and anchor apple generic and certificate leaf = H\"$identity\""
fi
codesign --verify --deep --strict -R "=$requirement" "$app"
printf '已验证签名、应用标识和版本 %s (%s)。\n' "$version" "$build_number"
dependencies="$(xcrun otool -L "$binary")"
printf '%s\n' "$dependencies"
printf '%s\n' "$dependencies" | awk 'NR > 1 && $1 !~ /^\/(System\/Library\/|usr\/lib\/)/ { invalid=1 } END { exit invalid }'
symbols="$(xcrun nm -gUj "$binary")"
printf '%s\n' "$symbols" | awk '/kiki_engine_begin_.*fixture/ { invalid=1 } END { exit invalid }'
find "$app/Contents" -type f | sort
shasum -a 256 "$binary"
git rev-parse HEAD
git status --short --untracked-files=normal
mkdir "$destination"
mv "$app" "$destination/kiki.app"
printf '%s\n' "$destination/kiki.app"
