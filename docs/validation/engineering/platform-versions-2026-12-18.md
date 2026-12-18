# 分平台版本验证

2026-12-18，`macos` 分支，基线 `fac16d6`。Windows 沿用根 [VERSION](https://github.com/Real-Bruce/kiki/blob/d15a235cf6fc6e2c3289357af5a53a78cf01c34e/VERSION) 的 2.0.10。Mac 版 [apps/macos/VERSION](../../../apps/macos/VERSION) 使用 [M4.4](../macos/m4-4-ea294f0-23-dev.md) 已通过复测的 0.16.0。内部构建号继续按 Git 历史计数。上轮 2.0.10 (229) 的[验证记录](installers-2026-12-18.md)保留作历史追溯。

## 自动检查

- Apple Silicon、macOS 27.3、Rust 1.88.0。使用 Command Line Tools 运行 `scripts/macos/verify.sh split-precheck-230`，格式、严格 Clippy、默认和全特性 Rust 测试各 65 项、Swift 无宿主和混合测试 61 项通过。固定开发签名包为 0.16.0 (230)。
- 沿用[Windows 检查方法](apps-layout.md)，默认和全特性工作区全目标类型检查、严格 Clippy、默认及打包与 diagnostics 的 Release 类型检查通过。未执行 Windows 原生编译、安装或卸载。
- Bash 语法和 actionlint 1.7.12 检查通过。隔离 Git 仓库运行工作流实际准备和发布命令，使用替身记录 `gh` 参数。核对两个版本输出、上传路径、四个附件、双版本标题、标签说明和临时签名提示。单独修改任一版本不改变另一平台的读数。非 main 历史提交、错误标签、缺失或无效的 Mac 版本文件、产物缺失或损坏均阻止发布。
- 初次模拟时发现 macOS 自带 Bash 3.2 在开启 `set -e` 后仍会越过单独的失败条件，版本不符直到检查附件才停止。改为显式报错退出，复测确认错误版本在读取附件前被拒绝。传入上轮 2.0.10 的 Xcode 版本或旧应用，也会拒绝构建或封装。

未推送项目标签、运行远端 Actions、提交 Apple 公证或代操作真实界面。用户安装与升级验证见 [U6-1、U6-2](../macos/README.md#u6)。

## 提交后复核

从干净的 `d15a235` 构建。Xcode 开发包和 swiftc 分发包均为 **0.16.0 (231)**，目标为 macOS 14.0 起的 Apple Silicon。根目录 `VERSION`、Windows 源码和打包脚本与 `fac16d6` 一致。

- `scripts/macos/build-app.sh release-d15a235-231-dev` 生成固定开发签名的 `dist/macos/release-d15a235-231-dev/kiki.app`。主程序 SHA-256 为 `c807c272e924219d06979a70e8c058b8ecc20843aad1990195888ed2433714b5`。
- 依次运行 `scripts/macos/build-app.sh dmg-d15a235-231 --for-dmg` 和 `scripts/macos/package-dmg.sh dmg-d15a235-231`。未提供分发凭据，输出 `notarized=false`。临时签名的 `dist/kiki-v0.16.0-macos-arm64.dmg` 共 895229 字节，SHA-256 为 `5791e7d1c6d1ffb567980d6a02aad631d591d8a369652930c22ed4314052d660`，同名校验文件复核通过。
- 映像完整性验证、只读挂载、应用与资源核对、应用程序目录链接检查和卸载通过。映像内主程序 SHA-256 为 `47170ef8982c2be2d928bff1e2d9a5f92ad37e5d2e00f35f97b4dd08042bcce4`。沙箱内独立复核开发证书时出现 `CSSMERR_TP_NOT_TRUSTED`，使用系统钥匙串重新执行 `codesign --verify --strict`，开发包深度验证和 DMG 验证均通过。
- 用该 DMG 和 Windows 测试安装包复跑隔离发布模拟。标题为 `Windows v2.0.10 · macOS v0.16.0`，说明含未公证风险提示。两份校验文件均通过，篡改或移除附件后发布被阻止。
