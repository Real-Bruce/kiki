#!/bin/bash

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
macos_app="$root/apps/macos"
artifacts="$root/artifacts/macos"
target=aarch64-apple-darwin
header_dir="$root/crates/kiki-macos/include"
export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_TARGET_DIR="$artifacts/rust"
export CLANG_MODULE_CACHE_PATH="$artifacts/clang-cache"

if ! command -v cargo >/dev/null && [[ -x "$HOME/.cargo/bin/cargo" ]]; then
    export PATH="$HOME/.cargo/bin:$PATH"
fi
if ! command -v cargo >/dev/null && [[ -x "$artifacts/toolchain/cargo/bin/cargo" ]]; then
    export CARGO_HOME="$artifacts/toolchain/cargo"
    export RUSTUP_HOME="$artifacts/toolchain/rustup"
    export PATH="$CARGO_HOME/bin:$PATH"
fi

frameworks=(AppKit Carbon CoreFoundation CoreGraphics CoreMedia CoreVideo CoreText Foundation ImageIO ScreenCaptureKit)
cd "$root"

macos_signing_identity() {
    local file="$root/.local/macos-signing-identity" fingerprint
    if [[ ! -f "$file" || ! -r "$file" ]]; then
        printf '缺少可读的固定签名配置 %s，请按 docs/validation/macos/signing.md 配置开发证书。\n' "$file" >&2
        return 2
    fi
    fingerprint="$(<"$file")"
    if [[ ! "$fingerprint" =~ ^[[:xdigit:]]{40}$ ]]; then
        printf '本机签名配置应只含一行 40 位证书 SHA-1 指纹。\n' >&2
        return 2
    fi
    printf '%s\n' "$fingerprint" | tr '[:lower:]' '[:upper:]'
}

build_rust() {
    cargo build -p kiki-macos --target "$target" --locked "$@"
}

has_xcode() {
    xcodebuild -version >/dev/null 2>&1
}

xcode_options=(-project "$macos_app/Kiki.xcodeproj" -destination 'platform=macOS,arch=arm64'
    -derivedDataPath "$artifacts/DerivedData" ARCHS=arm64 MACOSX_DEPLOYMENT_TARGET=14.0)
