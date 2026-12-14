#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

if [[ $# != 1 ]]; then
    printf '用法：%s <阶段-提交短哈希-构建号>\n' "$0" >&2
    exit 2
fi

failures=0
run() {
    local title="$1" result=0
    shift
    printf '\n[%s]\n' "$title"
    "$@" || result=$?
    printf '[%s] 退出码 %s\n' "$title" "$result"
    if (( result != 0 )); then failures=$((failures + 1)); fi
}

packages=(-p kiki-macos)
if [[ -f crates/kiki-core/Cargo.toml ]]; then packages+=(-p kiki-core); fi
run 'Rust 格式' cargo fmt --all -- --check
run 'Rust 默认 Clippy' cargo clippy "${packages[@]}" --target "$target" --all-targets --locked -- -D warnings
run 'Rust 全特性 Clippy' cargo clippy "${packages[@]}" --target "$target" --all-targets --all-features --locked -- -D warnings
run 'Rust 默认测试' cargo test "${packages[@]}" --target "$target" --locked -- --test-threads=1
run 'Rust 全特性测试' cargo test "${packages[@]}" --target "$target" --all-features --locked -- --test-threads=1
run 'Rust Debug 库' build_rust
if has_xcode; then
    run 'Swift 无宿主及混合测试' xcodebuild "${xcode_options[@]}" -scheme KikiLogicTests -configuration Debug test
else
    link_flags=()
    for framework in "${frameworks[@]}"; do link_flags+=(-Xlinker -framework -Xlinker "$framework"); done
    testing_plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
    # Include the linked Rust archive in SwiftPM's incremental build arguments.
    archive="$CARGO_TARGET_DIR/$target/debug/libkiki_macos.a"
    archive_hash=missing
    if [[ -f "$archive" ]]; then
        archive_hash="$(shasum -a 256 "$archive" | awk '{print substr($1, 1, 16)}')"
    fi
    run 'Swift 无宿主及混合测试（Command Line Tools）' xcrun swift test --package-path "$root/macos" \
        --scratch-path "$artifacts/SwiftPM" --cache-path "$artifacts/SwiftPM/cache" \
        --config-path "$artifacts/SwiftPM/config" --security-path "$artifacts/SwiftPM/security" \
        --triple arm64-apple-macosx14.0 --disable-xctest \
        -Xswiftc -plugin-path -Xswiftc "$testing_plugins" \
        -Xswiftc "-DKIKI_RUST_ARCHIVE_$archive_hash" \
        -Xswiftc -I -Xswiftc "$header_dir" -Xcc -DKIKI_DEBUG \
        -Xlinker "-L$CARGO_TARGET_DIR/$target/debug" -Xlinker -lkiki_macos "${link_flags[@]}"
fi
if (( failures == 0 )); then
    run 'Release 应用及包检查' "$root/scripts/macos/build-app.sh" "$1"
fi
run '补充 Windows 依赖隔离（仅 Mac 包）' cargo check -p kiki-macos --target x86_64-pc-windows-msvc --all-features --locked
printf '\n完整 Windows 验证需原生 Windows 运行器。\n'
(( failures == 0 ))
