#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

if [[ $# != 1 || ! "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
    printf '用法：%s <分发构建目录名>\n' "$0" >&2
    exit 2
fi
version="$("$root/scripts/release-version.sh" --macos)"
name="kiki-v$version-macos-arm64.dmg"
source_app="$root/dist/macos/$1/kiki.app"
codesign --verify --deep --strict -R '=identifier "com.realbruce.kiki"' "$source_app"
if [[ "$(plutil -extract CFBundleShortVersionString raw "$source_app/Contents/Info.plist")" != "$version" ]]; then
    echo "应用版本与 apps/macos/VERSION 中的 $version 不符，请重新构建应用。" >&2
    exit 1
fi

stage="$(mktemp -d "$root/dist/.dmg.XXXXXXXX")"
volume="$stage/volume"
mount="$stage/mounted"
app="$volume/kiki.app"
image="$stage/$name"
keychain="$stage/signing.keychain-db"
cleanup() {
    if [[ -e "$keychain" ]]; then security delete-keychain "$keychain"; fi
    if [[ -d "$mount/kiki.app" ]]; then hdiutil detach "$mount" || return 1; fi
    rm -rf -- "$stage"
}
trap cleanup EXIT
mkdir "$volume"
ditto "$source_app" "$app"
ln -s /Applications "$volume/Applications"
resources="$app/Contents/Resources"
rust_docs="$(rustc --print sysroot)/share/doc/rust"
printf '\n' >> "$resources/LICENSE.txt"
cat resources/MACOS_THIRD_PARTY_LICENSES.txt >> "$resources/LICENSE.txt"
cp "$rust_docs/COPYRIGHT-library.html" "$resources/"
ditto "$rust_docs/licenses" "$resources/licenses"

# 只有托管发布任务拿到完整的凭据时才上传公证。正式签名失败时禁止降级。
notarized=false
identity=-
if [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted &&
      -n "${MACOS_CERTIFICATE_P12_BASE64:-}" && -n "${MACOS_CERTIFICATE_PASSWORD:-}" &&
      -n "${MACOS_NOTARY_KEY_BASE64:-}" && -n "${MACOS_NOTARY_KEY_ID:-}" && -n "${MACOS_NOTARY_ISSUER_ID:-}" ]]; then
    password="$(openssl rand -hex 32)"
    printf '%s' "$MACOS_CERTIFICATE_P12_BASE64" | base64 -D > "$stage/developer.p12"
    printf '%s' "$MACOS_NOTARY_KEY_BASE64" | base64 -D > "$stage/notary.p8"
    security create-keychain -p "$password" "$keychain"
    security unlock-keychain -p "$password" "$keychain"
    security import "$stage/developer.p12" -k "$keychain" -P "$MACOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
    identity="$(security find-identity -v -p codesigning "$keychain" | awk '/"Developer ID Application:/ {print $2}')"
    if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
        echo '需要一张有效的 Developer ID Application 证书和配套私钥。' >&2
        exit 1
    fi
    sign=(--keychain "$keychain" --sign "$identity" --timestamp)
else
    echo '本次使用临时签名，未经 Apple 公证，macOS 可能阻止打开。'
    sign=(--sign -)
fi
codesign --force "${sign[@]}" --options runtime "$app"
codesign --verify --deep --strict -R '=identifier "com.realbruce.kiki"' "$app"

hdiutil create -volname kiki -srcfolder "$volume" -fs HFS+ -format UDZO "$image"
codesign "${sign[@]}" --identifier com.realbruce.kiki.dmg "$image"
if [[ "$identity" != - ]]; then
    xcrun notarytool submit "$image" --key "$stage/notary.p8" --key-id "$MACOS_NOTARY_KEY_ID" \
        --issuer "$MACOS_NOTARY_ISSUER_ID" --wait --timeout 30m --output-format plist > "$stage/result.plist"
    if [[ "$(plutil -extract status raw "$stage/result.plist")" != Accepted ]]; then
        echo 'Apple 公证未通过，停止发布。' >&2
        exit 1
    fi
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
    notarized=true
fi

codesign --verify --strict "$image"
hdiutil verify "$image"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" "$image"
if [[ "$(readlink "$mount/Applications")" != /Applications ]]; then
    echo '映像内的应用程序快捷方式无效。' >&2
    exit 1
fi
codesign --verify --deep --strict -R '=identifier "com.realbruce.kiki"' "$mount/kiki.app"
cmp "$app/Contents/MacOS/kiki" "$mount/kiki.app/Contents/MacOS/kiki"
shasum -a 256 "$mount/kiki.app/Contents/MacOS/kiki"
cmp "$app/Contents/Info.plist" "$mount/kiki.app/Contents/Info.plist"
cmp "$resources/LICENSE.txt" "$mount/kiki.app/Contents/Resources/LICENSE.txt"
if [[ ! -s "$mount/kiki.app/Contents/Resources/COPYRIGHT-library.html" || ! -s "$mount/kiki.app/Contents/Resources/Kiki.icns" ]]; then
    echo '映像内缺少标准库许可或应用图标。' >&2
    exit 1
fi
hdiutil detach "$mount"

(cd "$stage" && shasum -a 256 "$name" > "$name.sha256")
mv "$image" "$image.sha256" "$root/dist/"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then echo "notarized=$notarized" >> "$GITHUB_OUTPUT"; fi
printf '%s\n' "$root/dist/$name"
