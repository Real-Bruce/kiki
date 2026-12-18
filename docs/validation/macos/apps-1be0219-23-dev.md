# 应用目录迁移后的 macOS 签名构建

2026-12-18，从 `macos` 分支干净的源码提交 `1be0219f0b7912d0cba467ba80f343a0229ddced` 构建。环境为 Apple Silicon、macOS 27.3、Swift 6.4.4、Xcode 27.3、Rust 1.88.0。应用版本沿用 `0.16.0 (23)`。[目录迁移和 Windows 验证](../engineering/apps-layout.md)

## 构建与验证

从仓库根目录执行以下命令。复验时为每个新包选用未占用的目录名。

```bash
DEVELOPER_DIR=/Library/Developer/CommandLineTools scripts/macos/verify.sh apps-1be0219-23-dev
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer scripts/macos/verify.sh apps-1be0219-23-xcode
```

| Release 包 | 主程序字节数 | 主程序 SHA-256 |
| --- | ---: | --- |
| `dist/macos/apps-1be0219-23-dev/kiki.app` | 2,436,608 | `f081fc15f592d1e7f92fd3826478cf6cffa45bf2444cc80a52b79b8bce401843` |
| `dist/macos/apps-1be0219-23-xcode/kiki.app` | 2,695,632 | `a2ddbc3551b226bbb4f9a126f59837e463ea9a3092d8899d87864aef51c47beb` |

- 两条路径最终均退出 0。Rust 格式、默认及全特性严格 Clippy、两组各 65 项 Rust 测试和每条路径 61 项 Swift 无宿主及混合测试通过，无跳过。两个包均只包含 arm64，最低系统为 macOS 14.0，系统依赖、调试夹具隔离、应用标识 `com.realbruce.kiki` 和固定 Apple Development 签名检查通过。
- 两个包的图标与许可证均与仓库原件逐字节一致。沙箱内额外核对签名时遇到 `CSSMERR_TP_NOT_TRUSTED`。通过本机系统服务重新检查，两个包的指定要求均与 [M4.4 旧包](m4-4-ea294f0-23-dev.md)一致，分别交换要求运行 `codesign --verify --deep --strict -R` 均通过。保留旧包。
- 预检时 Xcode、正式构建时 Command Line Tools 各有一次马赛克用例超时，`CaptureTests.swift` 第 1075 行在两秒等待后未取到预览。命令行首轮 61 项有 1 项失败，脚本退出 1，未交付失败包。未改测试、超时或应用逻辑，两套均在完整重跑中通过。原因尚未确认。命令行首轮及重试日志为 `artifacts/macos/apps-1be0219-23-dev.log` 和 `apps-1be0219-23-dev-retry.log`，Xcode 日志为同目录 `apps-1be0219-23-xcode.log`。

## 亲测与下一步

交付命令行版。此次仅调整工程布局，未启动应用或验证真实授权。新包可按 [U0-1、U0-3](README.md#u0) 检查启动和热键，按 [U1-1](README.md#u1) 检查框选、箭头及复制。尚无新包亲测反馈。后续开发仍按[当前进度](../../PROGRESS.md#mac-status)推进。
