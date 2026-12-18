# 打包与发布

两个平台独立维护版本。每份文件只写一行 `X.Y.Z`，每段为 0 至 65535 的十进制整数，不补前导零。

| 平台 | 版本文件 | 生效位置 |
| --- | --- | --- |
| Windows | 根目录 [VERSION](../VERSION) | 关于页、EXE 资源、应用清单、安装及卸载信息、安装包文件名、发布标签 |
| macOS | [apps/macos/VERSION](../apps/macos/VERSION) | Xcode 和 swiftc 生成的 `CFBundleShortVersionString`、关于页、DMG 文件名 |

Windows 版本按[已有规则](FEATURE_PLAN.md)递增。macOS 版本随实际开发阶段更新，括号内的内部构建号仍由 `git rev-list --count HEAD` 生成，复现时需完整 Git 历史。

## GitHub Actions

[发布工作流](../.github/workflows/release.yml)在推送新建的 `vX.Y.Z` 标签时启动。普通分支推送、移动标签和删除标签均不出包。Git 标签没有所属分支，因此[发布检查](../scripts/release-version.sh)核对标签指向的提交与检出的源码一致、提交可从 `origin/main` 到达、标签等于该提交的 `v<Windows 版本>`，并单独检查 macOS 版本文件。即使 main 后续有新提交，仍打包标签指向的源码。检查失败会阻止两端构建。

Windows x64 和 macOS arm64 任务并行运行。两端成功后，发布任务重新核对标签、两个版本和 SHA-256，沿用标签说明创建一个 GitHub Release。标题同时显示两端版本，例如 `Windows v2.0.10 · macOS v0.16.0`。只有发布任务有 `contents: write` 权限。仓库需要启用 Actions，并允许 `GITHUB_TOKEN` 创建 Release。

| Release 附件 | 内容 |
| --- | --- |
| `kiki-v<Windows 版本>-windows-x64-setup.exe` | Windows 11 x64 当前用户安装程序 |
| `kiki-v<macOS 版本>-macos-arm64.dmg` | macOS 14.0 起、Apple Silicon 只读磁盘映像 |
| 两个同名的 `.sha256` 文件 | 对应最终安装包的 SHA-256 |

Windows 不再生成便携 ZIP。GitHub 自动附带的源码归档与应用安装包无关。

### macOS 签名与公证

GitHub 托管运行器可通过以下五个 Actions Secrets 启用 Developer ID 签名和 Apple 公证。只在封装步骤传入。使用专门的分发证书，保留本机[开发签名](validation/macos/signing.md)供日常试用。请限制发布标签的创建权限，保护分发凭据。

| Secret | 内容 |
| --- | --- |
| `MACOS_CERTIFICATE_P12_BASE64` | 一张 Developer ID Application 证书及配套私钥导出的加密 P12，按 Base64 编码 |
| `MACOS_CERTIFICATE_PASSWORD` | P12 密码 |
| `MACOS_NOTARY_KEY_BASE64` | App Store Connect 团队 API 密钥的 P8 文件，按 Base64 编码 |
| `MACOS_NOTARY_KEY_ID` | 上述密钥的 Key ID |
| `MACOS_NOTARY_ISSUER_ID` | 签发该密钥的 Issuer ID |

- **凭据未配齐**时，应用和 DMG 使用临时签名。发布说明顶部会提示未经 Apple 公证，macOS 可能阻止打开。升级后可能需要重新授权屏幕录制。
- **凭据齐全**时，在临时钥匙串中导入证书，启用 Hardened Runtime 和安全时间戳，签署应用及映像。仅提交 DMG 给 Apple 公证，通过后附加并验证票据，再生成校验值。证书无效、签名失败、公证失败或超时均停止发布。密钥文件与临时钥匙串随任务清理。

参考 [GitHub 运行器的证书配置](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) 和 [Apple 公证流程](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)。

## 本地构建

从仓库根目录运行，输出在 `dist/`。修改源码或资源后需重新构建并复测，验证报告记录源码提交和包的 SHA-256。

### Windows

在[开发环境](DEVELOPMENT.md)上安装 [NSIS 3.13](https://community.chocolatey.org/packages/nsis/3.13.0)。使用 PowerShell 7 执行以下命令。

```powershell
choco install nsis --version=3.13.0 --yes
$tag = 'v' + (Get-Content -LiteralPath VERSION -Raw).Trim()
./scripts/Package-Windows.ps1 -Tag $tag
```

[打包脚本](../scripts/Package-Windows.ps1)按锁文件构建 Release，核对应用和安装程序的产品版本。NSIS 只用于生成安装程序。应用、快速说明和[合并许可](THIRD_PARTY_LICENSES.md)安装在 `%LOCALAPPDATA%\Programs\kiki`。从托盘退出后可覆盖安装。卸载从系统「已安装的应用」进入，保留 `%LOCALAPPDATA%\kiki` 中的设置。CI 在干净运行器做[静默安装、覆盖安装和卸载检查](../scripts/windows/Test-Installer.ps1)。干净 Windows 11 系统的启动和实际操作另行验收。

### macOS

用 Apple Silicon Mac 和所需的 [Rust、Apple 开发工具](DEVELOPMENT.md)构建本地临时签名候选包。每次使用新的中间目录名。

```bash
build="dmg-$(git rev-parse --short HEAD)-$(date +%s)"
scripts/macos/build-app.sh "$build" --for-dmg
scripts/macos/package-dmg.sh "$build"
(cd dist && shasum -a 256 -c "kiki-v$(../scripts/release-version.sh --macos)-macos-arm64.dmg.sha256")
```

`--for-dmg` 通过 swiftc 和 Rust 构建分发中间包，不写入本机 Xcode 签名配置。封装脚本在副本上补齐许可证和签名，生成含 `kiki.app` 和「应用程序」快捷方式的映像，只读挂载核对内容后卸载。日常开发仍用 `scripts/macos/verify.sh <构建目录名>`。安装和升级由用户按 [U6](validation/macos/README.md#u6) 亲测。

## 发布顺序

先按各平台的实际进度更新对应版本文件，完成相应验收，将包含工作流、两端源码和版本变更的提交合入并推送到 `main`。再从已核对的提交创建未使用的附注标签，英文更新说明可保存在 UTF-8 的 `artifacts/release-notes.md`。只改 Mac 版本文件不会触发发布。两端同时发布仍需一个未使用的 Windows 版本标签，不移动旧版。仅在确认公开发布后推送新标签。

```bash
tag="v$(scripts/release-version.sh)"
git tag -a "$tag" --cleanup=whitespace -F artifacts/release-notes.md
git tag --list "$tag" --format='%(contents)'
git push origin "refs/tags/$tag"
```

失败时先查看对应任务。若只涉及环境或凭据，可在修复后重跑原工作流。修改发布源码时使用新版本和新标签。
