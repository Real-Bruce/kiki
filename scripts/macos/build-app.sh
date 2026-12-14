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

# Pin the local certificate by fingerprint so similarly named identities cannot be interchanged.
identity_file="$root/.local/macos-signing-identity"
identity=-
if [[ -e "$identity_file" || -L "$identity_file" ]]; then
    if [[ ! -f "$identity_file" || ! -r "$identity_file" ]]; then
        printf '无法读取本机签名配置 %s\n' "$identity_file" >&2
        exit 2
    fi
    identity="$(<"$identity_file")"
    if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
        printf '本机签名配置应只含一行 40 位证书 SHA-1 指纹。\n' >&2
        exit 2
    fi
    if ! security find-identity -v -p codesigning | awk -v id="$identity" \
        'toupper($2) == toupper(id) { found=1 } END { exit !found }'; then
        printf '钥匙串中找不到指定的有效代码签名身份，请检查开发证书及其私钥。\n' >&2
        exit 1
    fi
fi

mkdir -p "$artifacts" "$root/dist/macos"
staging="$(mktemp -d "$root/dist/macos/.build.XXXXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
app="$staging/kiki.app"

if has_xcode; then
    build_rust --release
    products="$artifacts/XcodeProducts"
    xcodebuild "${xcode_options[@]}" -scheme Kiki -configuration Release \
        "CONFIGURATION_BUILD_DIR=$products" build >&2
    ditto "$products/kiki.app" "$app"
    # Keep Xcode's own signature unless a local override was explicitly configured.
    if [[ "$identity" != - ]]; then
        codesign --force --sign "$identity" "$app"
    fi
else
    printf '使用 Command Line Tools 构建 SwiftUI 应用。\n' >&2
    build_rust --release
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp macos/Settings/Info.plist "$app/Contents/Info.plist"
    cp macos/Settings/Kiki.icns "$app/Contents/Resources/"
    cp LICENSE "$app/Contents/Resources/LICENSE.txt"
    link_flags=()
    for framework in "${frameworks[@]}"; do link_flags+=(-framework "$framework"); done
    xcrun swiftc -swift-version 5 -O -whole-module-optimization -warnings-as-errors \
        -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target arm64-apple-macosx14.0 \
        -I "$header_dir" -L "$CARGO_TARGET_DIR/$target/release" -lkiki_macos \
        "${link_flags[@]}" macos/Kiki/*.swift macos/Kiki/Bridge/*.swift -o "$app/Contents/MacOS/kiki"
    codesign --force --sign "$identity" "$app"
fi

executable="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Contents/Info.plist")"
binary="$app/Contents/MacOS/$executable"
[[ "$(xcrun lipo -archs "$binary")" == arm64 ]]
build_version="$(xcrun vtool -show-build "$binary")"
printf '%s\n' "$build_version"
printf '%s\n' "$build_version" | awk '$1 == "minos" && $2 == "14.0" { valid=1 } END { exit !valid }'
requirement='identifier "com.realbruce.kiki"'
if [[ "$identity" != - ]]; then
    requirement+=" and certificate leaf = H\"$identity\""
fi
codesign --verify --deep --strict -R "=$requirement" "$app"
signature="$(codesign -dv "$app" 2>&1)"
printf '%s\n' "$signature"
if [[ "$signature" == *"Signature=adhoc"* ]]; then
    printf '当前使用临时签名，更新后 macOS 可能再次请求屏幕录制权限。\n' >&2
fi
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
