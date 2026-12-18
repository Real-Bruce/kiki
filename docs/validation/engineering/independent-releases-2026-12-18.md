# 分平台标签与独立发布验证

2026-12-18，在 `codex/platform-releases` 上从 `92ae58b` 接续。Windows 2.0.10 的版本文件移至 [apps/windows/VERSION](../../../apps/windows/VERSION)，macOS 沿用 [apps/macos/VERSION](../../../apps/macos/VERSION) 的 0.16.2。本轮只在临时仓库创建测试标签，项目的联合标签 `v2.0.10` 仍指向 `5d1de3f`。[发布说明](../../RELEASING.md)

## 工作流与下载

- actionlint 1.7.12 检查 [Windows](../../../.github/workflows/release-windows.yml) 和 [macOS](../../../.github/workflows/release-macos.yml) 工作流通过。检查了 Bash 语法、标签过滤条件、只允许新建标签构建、构建只读和发布写入权限。
- [隔离测试](../../../scripts/tests/release.sh)为两端分别创建只含本平台版本文件的仓库。测试标签、版本和 main 提交历史检查，核对发布参数、两个附件、标题和标签正文。未公证警告仅在 Mac 临时签名时出现。
- 另从两份 YAML 取出实际检查及发布命令，以 Windows 测试安装包和真实 Mac DMG 复跑，使用本地命令替代 `gh`。核对上传路径、下载名称、正文和校验值。标签提交不在 main 历史、检出错误提交、平台或版本错误、旧式标签、无效或缺失版本文件、附件被改动、校验文件缺失或指向其他文件时均被拒绝。main 继续前进后仍可发布其历史中合法的标签。
- 只读查询 [v2.0.10](https://github.com/Real-Bruce/kiki/releases/tag/v2.0.10) 公开附件，核对两个 README 的安装包直链。当时的 `tag:windows-v` 和 `tag:macos-v` 搜索页均返回 HTTP 200，页面分别使用对应标签筛选条件。验证时两个列表均为空。

## Windows

在 Apple Silicon 上按[跨平台验证方式](apps-layout.md)运行 Rust 1.88.0 格式检查、默认及全特性工作区全目标类型检查、严格 Clippy，以及默认、打包和 diagnostics 三种 Release 类型检查。均通过。用资源编译器替身核对 2.0.10 版本、应用清单和图标输入。

PowerShell 7.7.1 检查两份脚本语法，旧式标签、错误平台、大小写不符和错误版本均被拒绝。在隔离目录以测试 PE 替代原生应用，直接读取 PE 版本，使用 NSIS 3.13 打包。调整测试替身的版本读取、NSIS 资源目录和图标路径后，安装包文件名、版本资源和 SHA-256 均核对通过。测试文件不作交付。Windows 原生编译、安装、覆盖与卸载待运行器验证。

## macOS

macOS 27.3 上用 Command Line Tools 执行 `scripts/macos/verify.sh platform-publish-237-dev`。格式与严格 Clippy、Rust 默认和全特性各 66 项、Swift 无宿主及混合测试 63 项、固定开发签名构建和平台依赖隔离均通过。用 `scripts/macos/build-app.sh platform-dmg-237 --for-dmg` 与 `scripts/macos/package-dmg.sh platform-dmg-237` 另行封装临时签名 DMG，输出 `notarized=false`。签名、映像完整性、只读挂载、应用与资源比对、卸载和校验通过。

| 提交前本地构建 0.16.2 (237) | SHA-256 |
| --- | --- |
| `dist/macos/platform-publish-237-dev/kiki.app/Contents/MacOS/kiki` | `43acee7d3722fc41bcfafaa35321c1c70e5be5366abf775e6fee07fdf6011ba2` |
| `dist/kiki-v0.16.2-macos-arm64.dmg` | `0cb875e501b4b76727d78383603e293be602eacfe7ebea205a525c53ef43b290` |

未使用正式分发凭据、提交 Apple 公证、操作真实界面、推送或触发远端 Actions。临时签名映像可能被系统拦截。安装和升级由用户按 [U6-1、U6-2](../macos/README.md#u6) 亲测。

## macOS 0.16.3 合并预检

在 `221d829` 上合入并行分支至 `d2bd9b1`。唯一冲突为进度页版本行，保留 Windows 的新路径和 macOS 的 0.16.3。逐项比对确认 `apps/macos` 和 `crates` 与修复分支一致，`apps/windows`、脚本和工作流与 `221d829` 一致。

- 运行 `DEVELOPER_DIR=/Library/Developer/CommandLineTools scripts/macos/verify.sh integration-0163-precheck`。Rust 默认及全特性各 67 项、Swift 63 项、格式、严格 Clippy、固定开发签名和依赖隔离通过，包含整屏覆盖层下的窗口命中、无修饰键的键码范围及功能键名称测试。
- 预检包为合并提交创建前的 `dist/macos/integration-0163-precheck/kiki.app`，0.16.3 (238)，主程序 SHA-256 为 `3a12c5d6df5d25d6b0ceb0f7dcae751dda6be7f864f0fb5ad97d443d6c9091a1`。正式标签构建号按合并后的 Git 历史计算。
- 两份工作流通过 actionlint，`scripts/tests/release.sh` 的两端隔离测试通过。沿用上文的 Windows 目标类型检查和严格 Clippy，均通过。未执行 Windows 原生安装或远端发布。
- [U0-4a 功能键](../macos/README.md#u0) 与 [U2-1 窗口选取](../macos/README.md#u2) 待用户实机复测。未代操作界面或注册真实热键。

## 发布后下载复核

2026-12-18，用户反馈两个 README 的平台版本列表为空。macOS 0.16.3 发布后复查，两个旧搜索页仍显示 `No releases found`。Windows 2.0.10 仍在联合标签下，搜索 `Windows` 还会匹配 macOS 发布正文。改为直连完整标签的发布页，另保留[全部版本](https://github.com/Real-Bruce/kiki/releases)入口。

按平台在公开 Release 附件中核对最新安装包。中英文 README 的发布页标题、安装包链接与附件清单相符。分别下载公开安装包和同名 `.sha256`，复算文件名及摘要均一致。未运行安装包。

| 发布页 | 安装包 | 公开附件 SHA-256 |
| --- | --- | --- |
| [Windows 2.0.10](https://github.com/Real-Bruce/kiki/releases/tag/v2.0.10) | `kiki-v2.0.10-windows-x64-setup.exe` | `b1f657b4ccb2689ec810d472a4ed20a6160a2315c49de1c30ced1817972a99fa` |
| [macOS 0.16.3](https://github.com/Real-Bruce/kiki/releases/tag/macos-v0.16.3) | `kiki-v0.16.3-macos-arm64.dmg` | `27e6a8591e7214cb7587e47d8b09588f31fe5e0b04e6ae43c0390625f6e50438` |

## 发布后自动更新下载入口

在 `0ce3da1` 的两份 README 上加入按平台划分的标记。两个工作流在 Release 成功后分别运行 [`update-readme`](../../RELEASING.md#自动更新下载入口)。

- 两份工作流通过 actionlint，`scripts/tests/release.sh` 的 Windows 和 macOS 独立发布检查均通过。
- Node.js 24.24.0 执行 `node --test scripts/tests/update-release-readme.test.mjs`，6 项通过。覆盖双语一次提交、临时签名提示、并发时保留另一平台及人工修改、重复执行、旧版晚到、附件和文档异常、写入失败。
- 临时 Git 仓库中用本地命令模拟 `gh api`，从脚本命令行入口验证版本与标签。用已保存的公开 Release 数据复核 macOS 0.16.3，两份 README 无需改动。模拟 Windows 2.0.11 首次独立发布，校验提交请求中的两个文件，均只有 Windows 下载行变化，重复运行未再请求提交。2.0.11 仅为测试数据。

未向远端写入、创建正式标签或重新打包。下一次使用新工作流发布时，核对 `main` 的自动提交、两份 README 的下载链接与实际发布页。
