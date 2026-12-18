# Windows 源码目录整理

2026-12-18，`macos` 分支，基线 `c96c507`。提交主题为 `refactor(windows): flatten feature modules under src`。延续[双平台应用工程目录迁移](apps-layout.md)，Windows 版本保持 v2.0.10。

## 目录与入口

[apps/windows/src](../../../apps/windows/src) 下只保留 [main.rs](../../../apps/windows/src/main.rs) 和九个功能目录。移除两层只转发模块的目录及对应的两个 `mod.rs`。40 个功能文件均移入对应目录，包含 [editor/long_capture.rs](../../../apps/windows/src/editor/long_capture.rs) 和同级 [editor/long_capture_mask.rs](../../../apps/windows/src/editor/long_capture_mask.rs)。目录职责见[开发说明](../../DEVELOPMENT.md)。

入口直接调用 `app::run()` 与 `app::show_error()`，保留 `diagnostics` 特性开关。跨功能引用从 `crate::` 开始，原先限制在 Windows 平台模块的接口改用 `pub(crate)`。共享库、macOS 应用、Cargo 清单、版本文件、资源、构建及发布脚本均未改动。

## 验证范围

Apple Silicon、macOS 27.3、Rust 1.88.0。Windows 目标为 `x86_64-pc-windows-msvc`。沿用[上轮 Windows 检查方法](apps-layout.md)，用临时 `RC` 脚本核对资源输入，未生成 Windows 资源。

- `cargo fmt --all -- --check` 通过。默认和全特性分别运行 `cargo check --workspace --all-targets --locked` 与 `cargo clippy --workspace --all-targets --locked -- -D warnings`，均通过。
- 设置仅对本机宿主构建依赖生效的 `CARGO_PROFILE_RELEASE_BUILD_OVERRIDE_STRIP=none`，运行 `cargo check --release --locked`、指定 `--no-default-features --bin kiki` 的打包入口及 `--features diagnostics`，均通过。
- 对照基线与新目录，用 Cargo 的测试依赖和编译参数执行 `rustc --test`，输出 Windows x64 COFF 目标文件与 Rust 中间表示（MIR）。从 `StaticTestName` 和 `TestDesc` 提取测试全名与跳过标记，按目录迁移对应关系比对。两套配置各有 54 项 Windows 测试，含原有 7 项按需运行的测试，迁移前后一致。未执行 Windows 测试。
- 初次从 `check` 配置导出 MIR 缺少依赖实现。改用完整测试依赖时，关闭调试信息触发宿主过程宏加载错误 E0463。恢复测试配置并设置 `CARGO_PROFILE_TEST_BUILD_OVERRIDE_STRIP=none` 后编译通过。首次比较使用了编译器缩写模块名，改为读取实际注册的完整测试名后比对通过。
- 在 `aarch64-apple-darwin` 运行 `kiki-core` 默认和全特性串行测试，各通过 49 项。文档本地路径和 Git 空白检查通过。

Windows SDK 资源编译、EXE 链接、原生测试运行、ZIP 打包和实机界面均待 Windows 环境复验。本轮没有重建 macOS 应用。
