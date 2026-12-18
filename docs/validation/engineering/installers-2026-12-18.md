# 双平台安装包与发布工作流验证

2026-12-18，`macos` 分支，基线 `4996580`，实现提交主题为 `ci(release): build Windows and macOS installers from one version tag`。沿用 [VERSION](https://github.com/Real-Bruce/kiki/blob/69113f6cb4517bfbbdda0cfaed93f937e15a019e/VERSION) 的 2.0.10 做本地验证。没有更改版本、创建项目标签或发布 Release。[打包说明](../../RELEASING.md)

## 标签检查与发布

- Apple Silicon、macOS 27.3。actionlint 1.7.12 检查 [release.yml](https://github.com/Real-Bruce/kiki/blob/69113f6cb4517bfbbdda0cfaed93f937e15a019e/.github/workflows/release.yml) 通过。Bash 语法与 Info.plist 校验通过。
- 在隔离 Git 仓库中运行工作流的准备和发布命令，用替身记录 `gh` 参数。带说明的标签在 main 顶端及 main 继续前进后均通过。未合入 main、检出提交与标签不符、标签与文件版本不符均被拒绝。验证了 CRLF、65535 上界、超界、前导零、缺项、多行和预发布后缀。
- 使用本地 DMG、测试安装程序及各自校验文件，核对仅向一次 `gh release create` 传递四个附件，保留标签说明。分别模拟有无公证的发布正文，未公证时显示风险提示。安装程序被改动或缺失时校验失败，未调用发布命令。未在 GitHub 触发线上工作流。

## Windows

- 在 Mac 上使用 Rust 1.88.0 对 `x86_64-pc-windows-msvc` 运行默认及全特性工作区全目标 `cargo check` 与严格 Clippy，以及默认、打包、diagnostics 三个 Release 类型检查，均通过。沿用[目录迁移检查方法](apps-layout.md)，只校验资源编译输入，宿主构建依赖设 `CARGO_PROFILE_RELEASE_BUILD_OVERRIDE_STRIP=none`。
- PowerShell 7.7.1 解析两份脚本通过，错误标签和本地运行安装测试均被拒绝。用 makensis 3.13、UTF-8 和警告视为错误的设置，在含中文和空格的路径下编译 NSIS 脚本，生成带 2.0.10 版本资源的安装测试文件。
- 在隔离目录执行打包脚本，以该 PE 测试文件替代 Windows 应用构建，直接读取 PE 版本字符串，并将 makensis 的 Windows 开关转换为本机写法。许可合并、NSIS 编译、版本核对及 SHA-256 复算通过。测试文件只在忽略目录，不作交付。
- Windows SDK、原生应用编译链接、真实安装程序和静默安装、覆盖安装、卸载尚待 Windows 运行器核实。Windows 11 实机启动与升级保留设置待验。

## macOS

- Rust 格式、默认及全特性严格 Clippy、两组 Rust 测试各 65 项、Swift 无宿主及混合测试 61 项通过。SwiftPM 首次在沙箱内遇到 `sandbox_apply: Operation not permitted`，在沙箱外重跑通过。Xcode 首次在沙箱内无法访问开发证书，沙箱外重试通过。Command Line Tools 与 Xcode 27.3 均构建了固定开发签名的 2.0.10 (228)，确认应用标识、最低 14.0、arm64 和签名。
- 使用 `--for-dmg` 和 `package-dmg.sh` 生成临时签名候选，校验应用和映像签名、映像完整性、只读挂载、应用程序快捷方式、主程序、版本、许可、图标、卸载与 SHA-256。输出 `notarized=false`。本机 hdiutil 提示部分命令已弃用，仍执行成功。
- 未使用 Developer ID 或提交 Apple 公证。安装、实际升级与系统权限由用户按 [U6-1、U6-2](../macos/README.md#u6) 亲测。未操作 GUI 或采集新性能数据。

## 提交后复核

从干净的 `69113f6` 构建 **2.0.10 (229)**。本节所在提交仅更新报告和进度。Xcode 的旧版本配置被拒绝，使用构建脚本自动更新后，固定开发签名校验通过。再次使用 actionlint 检查并用最终 DMG 模拟发布，均通过。

| 产物 | SHA-256 |
| --- | --- |
| `dist/kiki-v2.0.10-macos-arm64.dmg`，895,226 字节，临时签名 | `a9adbfbbefe34b96eb3b7bcd5958c5b5a2cfd6d2430aec4fc752ebffaa2635c7` |
| 映像内 `kiki.app/Contents/MacOS/kiki` | `e645b7dedc9060cea6a782edefb6577389bded8b47703054fe192969e140ae60` |
| `dist/macos/release-69113f6-229-dev/kiki.app/Contents/MacOS/kiki`，固定开发签名 | `640617512c5b13946d933861649d6bb60b97d78ebe51800c55d90529a4c975b8` |

本次构建使用 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`，日志保存在忽略目录 `artifacts/release-check/`。以下命令在新的输出目录复现，重新封装后的 DMG 哈希会变化。

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
scripts/macos/build-app.sh dmg-69113f6-229 --for-dmg
scripts/macos/package-dmg.sh dmg-69113f6-229
(cd dist && sha256sum --check --strict kiki-v2.0.10-macos-arm64.dmg.sha256)
scripts/macos/build-app.sh release-69113f6-229-dev
```
