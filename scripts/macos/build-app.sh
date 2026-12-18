#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

if [[ $# != 1 || ! "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
    printf '用法：%s <阶段-提交短哈希-构建号>\n' "$0" >&2
    exit 2
fi

destination="$root/dist/macos/$1"
if [[ -e "$destination" ]]; then
    printf '交付目录已存在：%s\n' "$destination" >&2
    exit 2
fi

identity="$(macos_signing_identity)"

mkdir -p "$artifacts" "$root/dist/macos"
staging="$(mktemp -d "$root/dist/macos/.build.XXXXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
app="$staging/kiki.app"

# Xcode build settings cannot read the plain fingerprint file directly.
printf 'KIKI_SIGNING_IDENTITY = %s\n' "$identity" > "$staging/Signing.xcconfig"
mv -f "$staging/Signing.xcconfig" "$artifacts/Signing.xcconfig"

if has_xcode; then
    build_rust --release
    products="$artifacts/XcodeProducts"
    xcodebuild "${xcode_options[@]}" -scheme Kiki -configuration Release \
        "CONFIGURATION_BUILD_DIR=$products" build >&2
    ditto "$products/kiki.app" "$app"
else
    printf '使用 Command Line Tools 构建 SwiftUI 应用。\n' >&2
    build_rust --release
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$macos_app/Settings/Info.plist" "$app/Contents/Info.plist"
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

executable="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Contents/Info.plist")"
binary="$app/Contents/MacOS/$executable"
[[ "$(xcrun lipo -archs "$binary")" == arm64 ]]
build_version="$(xcrun vtool -show-build "$binary")"
printf '%s\n' "$build_version"
printf '%s\n' "$build_version" | awk '$1 == "minos" && $2 == "14.0" { valid=1 } END { exit !valid }'
requirement='identifier "com.realbruce.kiki" and anchor apple generic'
requirement+=" and certificate leaf = H\"$identity\""
codesign --verify --deep --strict -R "=$requirement" "$app"
printf '已验证固定开发签名和应用标识。\n'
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
