# 打包与发布

[v2.0.10](https://github.com/Real-Bruce/kiki/releases/tag/v2.0.10) 是最后一次联合发布，包含 Windows 2.0.10 和 macOS 0.16.0。后续每个平台单独维护版本、标签和 Release。每份版本文件只写一行 `X.Y.Z`，每段为 0 至 65535 的十进制整数，不补前导零。

| 平台 | 版本文件 | 新标签 | 安装包 |
| --- | --- | --- | --- |
| [Windows 11 x64](../.github/workflows/release-windows.yml) | [apps/windows/VERSION](../apps/windows/VERSION) | `windows-vX.Y.Z` | `kiki-vX.Y.Z-windows-x64-setup.exe` |
| [macOS 14+ Apple Silicon](../.github/workflows/release-macos.yml) | [apps/macos/VERSION](../apps/macos/VERSION) | `macos-vX.Y.Z` | `kiki-vX.Y.Z-macos-arm64.dmg` |

Windows 按[已有规则](FEATURE_PLAN.md)递增版本，关于页、EXE 资源、应用清单、安装及卸载信息共用同一版本。macOS 随实际开发阶段更新，Xcode 和 swiftc 均将版本写入 `CFBundleShortVersionString`。括号内的内部构建号由 `git rev-list --count HEAD` 生成，复现时需完整 Git 历史。

## GitHub Actions

只有新建的平台标签会触发对应工作流。普通分支推送、旧格式 `vX.Y.Z`、移动标签和删除标签均不出包。[发布检查](../scripts/release-version.sh)核对标签前缀和该平台版本，确认标签指向检出的提交，且提交已进入 `origin/main`。即使 main 后续有新提交，仍打包标签指向的源码。整个流程只读取所选平台的版本文件。

[发布脚本](../scripts/publish-release.sh)复核标签和版本，校验安装包名称及 SHA-256，以附注标签的说明创建 `kiki Windows vX.Y.Z` 或 `kiki macOS vX.Y.Z`。每个 Release 只上传本平台安装包及同名的 `.sha256` 文件。GitHub 自动附带的源码归档与应用安装包无关。Windows 不再生成便携 ZIP。

构建任务只读仓库。`release` 和 `update-readme` 使用内置 `GITHUB_TOKEN` 的 `contents: write` 权限，分别用于创建 Release 和向 `main` 提交文档。仓库的 Actions 权限和分支规则需允许相应操作。

### 自动更新下载入口

发布成功后，`update-readme` [按完整标签读取 Release](https://docs.github.com/en/rest/releases/releases#get-a-release-by-tag-name)，确认正式发布页、安装包和同名校验文件均可用。[更新脚本](../scripts/update-release-readme.mjs)只改[英文 README](../README.md) 和[中文 README](../README.zh-CN.md) 中对应平台的版本号、安装包直链和发布页链接。macOS 还会根据本次公证结果保留或移除临时签名提示。首次独立发布 Windows 前，下载入口继续指向联合版 `v2.0.10`。

请保留两份 README 的 `<!-- release:windows -->` 与 `<!-- /release:windows -->` 标记，以及对应的 `macos` 标记。手写说明放在标记之外。脚本读取 `main` 上同一提交的两份文件，通过 [createCommitOnBranch](https://docs.github.com/en/graphql/reference/commits#createcommitonbranch) 一次提交。若期间 `main` 有新提交，脚本重新读取并合并修改，最多尝试三次。已有更新版本或内容相同时跳过提交。文档提交不会触发平台标签构建。

本地运行 [`scripts/tests/release.sh`](../scripts/tests/release.sh) 可检查平台隔离、标签与附件校验、发布说明和公证提示。需要 Bash、已配置提交身份的 Git 和 `sha256sum`。运行 [`node --test scripts/tests/update-release-readme.test.mjs`](../scripts/tests/update-release-readme.test.mjs) 可检查双语更新、并发提交和失败处理。两组测试均不连接 GitHub。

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
$tag = 'windows-v' + (Get-Content -LiteralPath apps/windows/VERSION -Raw).Trim()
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

仅更新本次要发布的平台版本。完成验收后，将含新工作流、源码及版本文件的提交合入 `main`。在仓库根目录用 Bash 执行以下步骤。将 `platform` 设为 `macos` 或 `windows`，对应平台的英文更新说明存入 UTF-8 文件 `artifacts/macos-notes.md` 或 `artifacts/windows-notes.md`。只推送要发布的平台标签。两个平台都要发版时，分别执行一次。

```bash
set -eu
git switch main
platform=macos
version="$(scripts/release-version.sh "--$platform")"
tag="$platform-v$version"
git tag -a "$tag" --cleanup=whitespace -F "artifacts/$platform-notes.md"
git tag --list "$tag" --format='%(contents)'
git push origin main
scripts/release-version.sh "--$platform" "$tag"
git push origin "refs/tags/$tag"
```

发布后检查 `update-readme` 的结果。若只有该任务失败，Release 已发布。修复权限或 `main` 上的 README 标记后，在 Actions 选择 **Re-run failed jobs**，无需重新打标签或创建 Release。修改发布源码时使用新版本和新标签。

自动提交成功后，在干净的本地 `main` 上运行 `git pull --ff-only origin main` 同步文档，再进行后续开发。抽查下载入口时，核对发布页的完整标签及安装包的 SHA-256。GitHub 的标签前缀搜索可能返回空页，单凭 HTTP 200 无法确认版本可见。
