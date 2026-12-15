# M4.1-bffc65f-19-dev · 可编辑马赛克

在 Apple Silicon 的 macOS 27.0.1 上，从干净的源码提交 `bffc65f61ef1c8469b8191854af35ab02e31c508` 构建 `0.13.0 (19)`。命令为 `DEVELOPER_DIR=/Library/Developer/CommandLineTools scripts/macos/verify.sh M4.1-bffc65f-19-dev`。

试用包为 `dist/macos/M4.1-bffc65f-19-dev/kiki.app`。主程序为 arm64，最低系统 macOS 14.0，大小 2,133,568 字节，SHA-256 为 `9f67a2e4a81c95ce2280d4f9bcc99967396f878120f352bfaa2223126791e26c`。与 `0.12.0 (18)` 的固定签名指定要求一致，双向严格校验通过。 [签名配置](signing.md)

## 行为与验证

- 马赛克默认关闭。设置中的开关和颗粒大小独立持久化，恢复截图默认设置会关闭马赛克并把颗粒恢复到 12 px。读取旧版设置时沿用已有偏好，保存后写入版本 3。
- 使用现有编辑器的拖动、八点缩放、删除与撤销重做。参数条只显示颗粒滑杆和数值。滚轮每格调 1 px，触控板累积微调。
- 预览和导出使用同一像素网格，在冻结底图上取块内均值。重叠区域按对象顺序覆盖，普通标注在马赛克上方。预览重算期间临时以实色遮住当前区域，下一次重绘显示新颗粒。
- Rust 默认和全特性各通过 64 项，格式和严格 Clippy 通过。其中共享核心 49 项，Mac 原生逻辑 15 项。覆盖透明度加权、跨屏采样和释放行为。
- Command Line Tools 与 Xcode 27.2 无宿主测试各通过 51 项。用真实 SwiftUI 画布做浅色 1× 和深色 2× 离屏采样，核对颗粒和移动后的底图。PNG 像素用例验证了重叠均值、标注层级、透明屏幕间隙、裁剪和圆角。配置用例覆盖旧版本加载、颗粒持久化及恢复默认。
- Release 架构、固定签名、系统依赖及调试夹具隔离检查通过。共享核心及 Mac 包通过 Windows 目标类型检查。完整 Windows 应用的交叉检查因本机缺少 Windows SDK 的 `rc.exe` 停在资源编译前。

日志位于 `artifacts/macos/M4.1-bffc65f-19-dev.log`、`artifacts/macos/M4.1-xcode.log` 和 `artifacts/macos/M4.1-windows-check.log`。

## 用户验收

2026-12-15，用户在 U4-1 反馈拖动马赛克框时当前区域出现黑块。后续复测使用 [0.13.1 (20) 修复版](m4-1-8cf1eb6-20-dev.md)。
