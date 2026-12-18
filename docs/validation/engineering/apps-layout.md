# 双平台应用工程目录迁移

2026-12-18，`macos` 分支，迁移前基线 `2d1fe4e`，迁移提交 `1be0219`。构建入口见[开发说明](../../DEVELOPMENT.md)，两套 macOS 签名包及复验见[构建报告](../macos/apps-1be0219-23-dev.md)。

## 迁移范围

- Windows 的 `src`、`build.rs` 和包清单位于 `apps/windows`。根工作区保留 Release 配置，默认成员为 Windows 包 `kiki`。构建脚本从仓库根目录读取版本和清单，并在此目录运行资源编译器，保持图标相对路径有效。
- Swift 工程移至 `apps/macos`。同步调整 Xcode 的头文件、静态库、许可证、签名配置、构建阶段脚本，以及命令行构建与测试使用的路径。
- 逐文件比对基线，原 `src` 与 `macos` 中除 Xcode 工程配置和共享构建设置外，60 个文件内容完全一致。两个 Rust 库、锁文件、版本、Windows 默认目标、打包脚本及发布工作流均未改动。

## 自动检查

Apple Silicon，Rust 1.88.0，2026-12-16 首轮为 macOS 27.0.1，12-18 复验为 macOS 27.3、Xcode 27.3、Swift 6.4.4。日志保存在本地 `artifacts/macos/apps-*.log`。

- `cargo metadata --locked --no-deps --format-version 1` 对比包名、依赖、特性、目标、默认成员和输出目录，均符合迁移预期。Windows 全特性依赖树只变更了应用包所在路径。Rust 格式、脚本语法、工程和 Info.plist 语法、文档本地路径检查通过。
- Apple 目标 `kiki-core` 和 `kiki-macos` 的默认及全特性严格 Clippy 通过。两组串行单测各通过 49 + 16 项，无失败或跳过。
- Xcode 首次在沙箱内无法连接测试服务。12-18 在沙箱外运行无宿主测试时，`mosaicMovementResizeAndGranularityUpdateTheRealEditor` 在两秒内未取到预览，61 项中 1 项失败。保持代码、断言和等待时间不变，单独重跑整套 61 项全部通过。保留 `apps-xcode-check.log`、`apps-xcode-retry.log` 和 `apps-xcode-retest.log`。

## Windows 检查边界

- 使用 `x86_64-pc-windows-msvc` 目标运行 `cargo check --workspace --all-targets --locked` 和相同范围的严格 Clippy，默认与 `--all-features` 均通过。Mac 没有 Windows SDK，本机临时的 `RC` 检查脚本验证工作目录、版本参数、生成的 manifest、资源文件与图标路径，未生成 Windows 资源。
- 迁移前后直接运行 `cargo check --release --locked` 都在加载宿主过程宏 `windows_implement` 和 `windows_interface` 时遇到 E0463。仅在检查进程中设 `CARGO_PROFILE_RELEASE_BUILD_OVERRIDE_STRIP=none`，保留目标程序的 Release 设置，默认入口、打包所用 `--bin kiki --no-default-features` 和 `--features diagnostics` 的类型检查均退出 0。
- Windows 原生资源编译、链接、单测、ZIP 打包和解压运行仍待 Windows 运行器验证。两端均未操作真实界面。
