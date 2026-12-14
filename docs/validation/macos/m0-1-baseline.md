# M0.1 · 环境与 Windows 基线

2026-12-14，基线 `6b9b099`（`codex/macos-design-review`）。接手时工作区干净。环境记录提交主题为 `docs(macos): record implementation toolchain baseline`。

| 检查 | 结果 |
| --- | --- |
| `uname -m`、`sw_vers` | `arm64`，macOS 27.0.1（26A434） |
| `xcode-select -p`、`xcrun --sdk macosx --show-sdk-path` | `/Library/Developer/CommandLineTools`，SDK 27.0 |
| `swiftc --version` | Apple Swift 6.4（swiftlang-6.4.0.34.1） |
| `xcodebuild -version` | 退出 1。系统仅发现 Command Line Tools，常用应用目录无完整 Xcode |
| `command -v rustup cargo rustc` | 原 PATH 无三项。已将工具链安装在 `artifacts/macos/toolchain`，没有修改 shell 配置 |
| `rustc -Vv`、`cargo -V`、`rustup target list --installed` | `rustc 1.88.0`（6b00bc388，LLVM 20.1.5），Cargo 1.88.0，已安装 `aarch64-apple-darwin`、`x86_64-pc-windows-msvc` |
| `cargo fmt --version`、`cargo clippy --version` | rustfmt 1.8.0，Clippy 0.1.88 |

Windows 基线为 `v2.0.10`。默认目标 `x86_64-pc-windows-msvc`，Windows 包与二进制均为 `kiki`，额外特性为 `diagnostics`，`VERSION` 及 Windows 资源由 `build.rs` 读取。打包使用 `scripts/Package-Windows.ps1`，发布工作流只监听现有 Windows 版本标签格式。`src/core` 静态核对到 49 个 `#[test]`。Windows 捕获、编辑及剪贴板包含需单独安排的桌面用例。此环境探测未运行 Windows 测试。

下一步使用 Apple 目标和 Command Line Tools 推进工程。完整 Xcode 的无宿主测试方案及增量链接需在可用 Xcode 上复核。
