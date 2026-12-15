# M3.1-81ffdc7-14-dev · 成图与色彩

2026-12-15。在 Apple Silicon 的 macOS 27.0.1 上构建版本 `0.9.0 (14)`，源码为 `81ffdc777d6f09214f86277b1d9e1a6eda9f5863`。从干净工作区运行 `DEVELOPER_DIR=/Library/Developer/CommandLineTools scripts/macos/verify.sh M3.1-81ffdc7-14-dev`。

试用包为 `dist/macos/M3.1-81ffdc7-14-dev/kiki.app`。主程序 1,713,120 字节，SHA-256 为 `bcf84547353e1608e12d4c70e0d8e322f3a351d517dda7fccee75307c5ad1ff9`。应用标识为 `com.realbruce.kiki`。与 `M2.6-dba2334-13-dev` 的固定签名指定要求一致，双向严格校验通过。 [签名配置](signing.md)

## 实现与阶段范围

- 复制和另存取得同一类不可变成图。Rust 按源行距裁剪，保留透明屏幕间隙，在临时快照中合成标注和文字草稿，最后裁圆角。Image I/O 把预乘的 BGRA8 合成图编码为直通 alpha 的 PNG。
- 捕获向系统请求 SDR。Core Graphics 把返回的 Display P3 等带配置文件的 SDR 画面转换到 sRGB。遇到 HDR 传递函数、扩展范围、HDR 亮度元数据或无法确认的帧格式时，整次采集受控结束并提示重试。HDR 亮度元数据查询动态加载，Release 主程序没有该可选 API 的强链接引用。 [Apple 的 ScreenCaptureKit 色彩说明](https://developer.apple.com/videos/play/wwdc2024/10088/)
- 本版的圆角已进入成图与像素测试，界面默认仍以 0 px 成图。JPEG 和圆角设置排在 M3.2，贴图窗口在 M3.3 直接接收成图，马赛克在 M4 接入按源像素进行的裁剪阶段。 [开发计划](../../MACOS_DEVELOPMENT_PLAN.md#m3)

## 自动验证

- Rust 默认与全特性各 63 项，格式和严格 Clippy 通过。合成 Display P3 夹具含行尾填充和半透明像素，验证转换后的 sRGB 通道。PQ 夹具验证拒绝及释放已缓存的部分桌面。
- Swift 无宿主测试在 Command Line Tools 和完整 Xcode 各通过 37 项。独立解码验证 79 px 圆角、1 px 成图、159 px 奇数短边、4096/4097 px 图宽、标注裁角和跨屏透明间隙。回归核对文字草稿、保存失败重试和错误后重新发起采集。
- Release 包通过 arm64、最低 macOS 14.0、固定签名、系统依赖和调试夹具隔离检查。Mac crate 的 Windows 目标依赖隔离检查通过。共享圆角修改后，对 Windows 应用执行带全特性的 x64 交叉类型检查，资源编译用 `RC=/usr/bin/true` 跳过。Windows 原生运行待验。

日志保存在 `artifacts/macos/M3.1-81ffdc7-14-dev.log` 和 `artifacts/macos/M3.1-xcode-preflight.log`。

## 用户亲测

待按 [U3-0a、U3-0b](README.md#u3) 验证真实另存、跨应用粘贴与可用的 P3/HDR 显示环境。macOS 14 实机环境待验。
