# macOS 试用包的屏幕录制授权

macOS 通过代码签名中的指定要求（DR）判断新版能否沿用授权。临时签名把要求绑定到当前代码的哈希，即使应用标识相同，更新后仍可能要求授权。按用户要求，后续开发和试用版本统一使用同一 Apple Development 身份和 `com.realbruce.kiki`。[Apple 代码签名要求](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements) · [Apple 开发签名建议](https://developer.apple.com/forums/thread/751658)

## 一次性配置

1. 用户在 Xcode 的设置中登录 Apple 账户，选中团队，打开「管理证书」，点加号创建 Apple Development 证书。已有可用身份时可以直接复用。[Apple 证书管理指南](https://developer.apple.com/documentation/xcode/sharing-your-teams-signing-certificates)
2. 将用户选定的开发证书的 40 位 SHA-1 指纹单独写入仓库根目录下的 `.local/macos-signing-identity`。该文件已由 Git 忽略。构建脚本直接将指纹交给系统 `codesign`，私钥由钥匙串管理。
3. 首次构建或清理构建缓存后，用 `scripts/macos/verify.sh` 或 `scripts/macos/build-app.sh` 生成本机的 `artifacts/macos/Signing.xcconfig`。Xcode 的 Debug 和 Release 应用目标使用这份配置，并在构建时比对实际签名身份与原始指纹。无宿主测试可独立运行。
4. 交付脚本对 Xcode 和 Command Line Tools 两条构建路径的应用都执行严格签名、应用标识、Apple 签发链和叶证书指纹检查。配置缺失、指纹无效或签名校验失败时停止出包。

## 检查与复测

2026-12-14，用户反馈每次更新 kiki 后需要重新申请系统权限。用 `codesign -d -r-` 检查 M2.2 和 M2.3，两个应用标识相同，指定要求分别绑定到 `e6d78a48…` 和 `849c6a11…`。用一版的要求检查另一版，双向验证均返回 3。应用在用户开始截图时先预检权限，每次启动最多主动请求一次。

- 在隔离目录测试空值、`-`、多行及不存在的证书指纹，脚本均以非零状态退出，未交付应用。用系统自带应用的公开叶证书核对签名要求表达式，验证通过。对临时签名包附加证书要求时验证失败。
- 未配置证书时使用 Command Line Tools 运行 `scripts/macos/verify.sh signing-final-5`，默认与全特性 Rust 测试各 62 项、Swift 13 项、严格 Clippy 和 Release 包检查通过。主程序 SHA-256 与 [M2.3](m2-3-1482f39-5.md) 相同。日志在 `artifacts/macos/signing-final-5.log`。
- 首次检查时，本机可用代码签名身份为 0。用户创建 Apple Development 证书后，已补齐 Xcode 自带的 Apple WWDR G3 中间证书并固定本机指纹。首次 Xcode 构建在签名时报 `errSecInternalComponent`。用户确认密钥已存入钥匙串后，重试签署 M2.2 副本通过，签名与指定证书匹配。

## 2026-12-14 固定开发签名复测

两份试用包均位于 `dist/macos/<构建号>/kiki.app`，使用同一张 Apple Development 证书，应用标识为 `com.realbruce.kiki`，均为 arm64、最低 macOS 14.0。

| 构建号 | 来源 | 主程序 SHA-256 |
| --- | --- | --- |
| `M2.2-57b6414-4-dev` | `0.4.0 (4)`，核对[原包](m2-2-57b6414-4.md)哈希后用 `ditto` 复制并按固定指纹重签，927,856 字节 | `b9e7589f9057e04b57b6b971329485537f637417510edf1ab2a02fc04916e7d0` |
| `M2.3-8542541-5-dev` | `0.5.0 (5)`，从干净的源码提交 `8542541` 用 Xcode 27.2 构建 Release，1,161,024 字节 | `60d02672f257022422a33afdab0c2e1f162b8594fefebc2f7754857e3d10457f` |

运行 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer scripts/macos/verify.sh M2.3-8542541-5-dev`。Rust 格式、默认及全特性严格 Clippy 通过，两组测试各 62 项通过。Xcode 无宿主测试 13 项通过，Release 构建和包检查通过。日志位于 `artifacts/macos/M2.3-8542541-5-dev.log`。

两版均通过严格签名、应用标识、Apple 签发链及叶证书指纹校验。两者代码哈希不同，`codesign -d -r-` 提取的指定要求完全相同。将各自的要求通过 `codesign --verify --strict -R` 应用于另一版，双向验证均通过。用相同要求验证原临时签名版 M2.3 返回 3。指定错误证书指纹验证固定签名版 M2.2 也返回 3。

2026-12-14，用户反馈「测试通过，以后的版本构建都采用固定签名」，记录为 [U0-5](README.md#u0) 通过。上述 M2.2 与 M2.3 固定签名包之间的屏幕录制授权复用已获用户确认。

## 固定签名构建检查

在隔离目录检查缺失、空值、`-`、多行及非十六进制指纹，均在生成交付目录前停止。模拟 Xcode 选择临时签名或其他证书时，应用目标的构建脚本均拒绝继续。直接使用通用 Apple Development 名称曾导致 Xcode 要求选择团队。改为从本地指纹生成构建设置后，Xcode 27.2 直接构建 Debug 和 Command Line Tools 构建 Release 均通过指定证书校验。

2026-12-14，从干净的源码提交 `2c5d384` 运行 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer scripts/macos/verify.sh M2.3-2c5d384-5-dev`。Rust 格式、默认和全特性严格 Clippy 通过，两组 Rust 测试各 62 项通过。Swift 无宿主测试 13 项、Release 包检查和 Mac 包的 Windows 依赖隔离检查通过。日志位于 `artifacts/macos/M2.3-2c5d384-5-dev.log`。

交付包为 `dist/macos/M2.3-2c5d384-5-dev/kiki.app`，主程序 1,161,472 字节，SHA-256 为 `edf3872879864d01014cab1e0d9e7b298a03f036861a0689878dac31005fb7b4`。这份 Xcode Release 包、Xcode Debug 包和 Command Line Tools Release 包的指定要求均与用户通过 U0-5 的 `M2.3-8542541-5-dev` 相同，分别与该版执行 `codesign --verify --deep --strict -R` 双向校验，全部通过。本次仅调整构建流程，矩形与画笔仍待 [U2-3](README.md#u2) 亲测。
