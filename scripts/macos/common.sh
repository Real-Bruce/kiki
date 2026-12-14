#!/bin/bash

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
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

frameworks=(AppKit Carbon CoreFoundation CoreGraphics Foundation ImageIO ScreenCaptureKit)
cd "$root"

build_rust() {
    cargo build -p kiki-macos --target "$target" --locked "$@"
}

has_xcode() {
    xcodebuild -version >/dev/null 2>&1
}

xcode_options=(-project "$root/macos/Kiki.xcodeproj" -destination 'platform=macOS,arch=arm64'
    -derivedDataPath "$artifacts/DerivedData" ARCHS=arm64 MACOSX_DEPLOYMENT_TARGET=14.0)
