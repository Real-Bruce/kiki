# macOS 试用包的屏幕录制授权

macOS 通过代码签名中的指定要求（DR）判断新版能否沿用授权。临时签名把要求绑定到当前代码的哈希，即使应用标识相同，更新后仍可能要求授权。连续试用推荐使用同一 Apple Development 身份和 `com.realbruce.kiki`。[Apple 代码签名要求](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements) · [Apple 开发签名建议](https://developer.apple.com/forums/thread/751658)

## 一次性配置

1. 用户在 Xcode 的设置中登录 Apple 账户，选中团队，打开「管理证书」，点加号创建 Apple Development 证书。已有可用身份时可以直接复用。[Apple 证书管理指南](https://developer.apple.com/documentation/xcode/sharing-your-teams-signing-certificates)
2. 将用户选定的开发证书的 40 位 SHA-1 指纹单独写入仓库根目录下的 `.local/macos-signing-identity`。该文件已由 Git 忽略。构建脚本直接将指纹交给系统 `codesign`，私钥由钥匙串管理。
3. 用 `scripts/macos/verify.sh` 或 `scripts/macos/build-app.sh` 构建。配置后，Xcode 和 Command Line Tools 两条路径都在交付前按指纹签名，并校验签名、应用标识和签名证书。配置错误或证书不可用时会停止交付。未配置时沿用原有签名方式，检测到临时签名时会提示。直接从 Xcode 运行使用工程自身的签名设置。

## 检查与复测

2026-12-14，用户反馈每次更新 kiki 后需要重新申请系统权限。用 `codesign -d -r-` 检查 M2.2 和 M2.3，两个应用标识相同，指定要求分别绑定到 `e6d78a48…` 和 `849c6a11…`。用一版的要求检查另一版，双向验证均返回 3。应用在用户开始截图时先预检权限，每次启动最多主动请求一次。

- 在隔离目录测试空值、`-`、多行及不存在的证书指纹，脚本均以非零状态退出，未交付应用。用系统自带应用的公开叶证书核对签名要求表达式，验证通过。对临时签名包附加证书要求时验证失败。
- 未配置证书时使用 Command Line Tools 运行 `scripts/macos/verify.sh signing-final-5`，默认与全特性 Rust 测试各 62 项、Swift 13 项、严格 Clippy 和 Release 包检查通过。主程序 SHA-256 与 [M2.3](m2-3-1482f39-5.md) 相同。日志在 `artifacts/macos/signing-final-5.log`。
- 首次检查时，本机可用代码签名身份为 0。用户创建 Apple Development 证书后，已补齐 Xcode 自带的 Apple WWDR G3 中间证书并固定本机指纹。首次 Xcode 构建在签名时报 `errSecInternalComponent`。用户确认密钥已存入钥匙串后，重试签署 M2.2 副本通过，签名与指定证书匹配。
