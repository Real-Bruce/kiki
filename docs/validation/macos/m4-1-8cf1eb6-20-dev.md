# M4.1-8cf1eb6-20-dev · 修复马赛克拖动黑块

在 Apple Silicon 的 macOS 27.0.1 上，从干净的源码提交 `8cf1eb6b5f8bdcee09631a1394dad1e6b95ee98c` 构建 `0.13.1 (20)`。命令为 `DEVELOPER_DIR=/Library/Developer/CommandLineTools scripts/macos/verify.sh M4.1-8cf1eb6-20-dev`。

试用包为 `dist/macos/M4.1-8cf1eb6-20-dev/kiki.app`。主程序为 arm64，最低系统 macOS 14.0，大小 2,136,496 字节，SHA-256 为 `28ae32fd13914dc7b8c6a850e15356ba4f209f5ad1edc3bd127c9ad504f6afac`。与 `0.13.0 (19)` 的固定签名指定要求一致，双向严格校验通过。 [签名配置](signing.md)

## 原因与修复

`0.13.0 (19)` 会在指针更新几何时清除已有预览，等后台渲染出当前预览前用黑色填充。因此连续拖动时，黑色可持续多帧。修复后拖动期间从冻结底图取样并缓存轻量马赛克图，按当前框选边界裁剪。松手后后台精算颗粒，显示与正式成图使用同一计算路径的结果。

## 验证

- 在原实现上加入离屏回归，拖绘、移动和缩放时的三处采样均复现黑块。修复后这三处在精确预览返回前已显示从底图取样的像素块，移动前的位置恢复原始像素。
- Command Line Tools 与 Xcode 的 Swift 无宿主测试各通过 52 项，包含原有的精确预览、重叠、跨屏透明缝隙和 PNG 像素用例。Rust 默认与全特性各通过 64 项，格式和严格 Clippy 通过。
- Release 架构、系统依赖、调试夹具隔离及 Mac 包的 Windows 目标类型检查通过。
- 2026-12-15，用户确认 [U4-1](README.md#u4) 的拖动黑块问题已修复。其他操作和显示环境未另列。

日志为 `artifacts/macos/M4.1-drag-reproduction-xcode.log`、`artifacts/macos/M4.1-drag-fix-xcode.log` 和 `artifacts/macos/M4.1-8cf1eb6-20-dev.log`。
