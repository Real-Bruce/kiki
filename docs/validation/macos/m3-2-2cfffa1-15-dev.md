# M3.2-2cfffa1-15-dev · JPEG 与圆角

2026-12-15。在 Apple Silicon 的 macOS 27.0.1 上构建版本 `0.10.0 (15)`，源码为 `2cfffa1947c900a6f09c1e1b8c303babb0a76063`。从干净工作区运行 `DEVELOPER_DIR=/Library/Developer/CommandLineTools scripts/macos/verify.sh M3.2-2cfffa1-15-dev`。

试用包为 `dist/macos/M3.2-2cfffa1-15-dev/kiki.app`。主程序 1,830,832 字节，SHA-256 为 `01293ebd034e104c7d8f89068bd0aee14f27280fc70c4701b7e03bd31316c749`。应用标识为 `com.realbruce.kiki`，与 M3.1 的固定签名指定要求一致，双向严格校验通过。 [签名配置](signing.md)

## 功能

- 「设置 → 截图」提供默认保存格式。PNG 模式下圆角滑杆范围为 0–256 px，旁边有透明棋盘格预览。截图预览和成图把半径限制在短边一半。切换默认 JPEG 会立即清零并收起圆角行，切回 PNG 从「无」开始。
- 原生另存面板的格式菜单允许对当前截图临时选择 PNG 或 JPEG。后缀由格式匹配检查，按系统面板处理同名覆盖。PNG 和复制保留透明像素。临时另存 JPEG 将透明角及跨屏间隙合成白底，质量固定为 90%，后缀为 `.jpeg`。 [Apple 的文件类型配置](https://developer.apple.com/documentation/appkit/nssavepanel/allowedcontenttypes) · [Image I/O 的背景色规则](https://developer.apple.com/documentation/imageio/kcgimagedestinationbackgroundcolor)
- 成功写入才关闭编辑并记录目录。取消或写入失败保留选区、标注和文字草稿。旧版缺少格式和圆角字段的偏好使用 PNG 与 0 px。

## 自动验证

- Rust 默认与全特性各通过 63 项，格式和严格 Clippy 通过。Mac crate 的 Windows 目标依赖隔离检查通过。
- Command Line Tools 和 Xcode 的 Swift 无宿主测试各通过 41 项。核对 JPEG 文件头、90% 参考编码、透明区的白底和非透明区颜色。PNG alpha、混合倍率圆角几何、旧版偏好读取、JPEG 归零持久化和失败后保留草稿均有回归检查。非 PNG 数据的剪贴板调用由桥接层拒绝。
- Release 通过 arm64、最低 macOS 14.0、固定签名、系统依赖和调试夹具隔离检查。

日志保存在 `artifacts/macos/M3.2-2cfffa1-15-dev.log` 和 `artifacts/macos/M3.2-xcode-preflight.log`。

## 用户亲测

真实设置界面、另存面板、原生覆盖确认及跨应用粘贴待 [U3-1、U3-2、U3-2a](README.md#u3) 复测。
