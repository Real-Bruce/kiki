# U2-4a 普通截图透明文字框

基线为 `6298818`。按用户要求，普通截图复用[长截图文字框](u5-4b-text.md)，去掉磨砂背景和固定最小宽高。由原生排版结果决定细框尺寸。普通截图使用当前显示器的可用区域限制位置，长截图继续使用预览画布范围。成图字号、标注坐标与导出路径不变。

## 非界面检查

使用未显示的 AppKit 窗口和合成桌面，分别模拟 2 倍单屏、左侧 1 倍副屏与右侧 2 倍屏的跨屏选区。跨屏时在负坐标副屏开始输入。

- 新增用例在旧实现上复现空框过大、起点偏移、增删文字及换行时尺寸不随内容变化。日志为 `artifacts/macos/U2-4a-before.log`。
- 修复后两组用例通过。24 px 字号在两种选区中均为 12 点，空框小于 32 × 36 点。检查输入起点、透明的原生文本与滚动视图、输入中文、调至 40 px、换行、删减为单字及保留草稿。检查多行编辑框在可用区域内，单屏和跨屏输出分别为 200 × 200 和 400 × 200 px。
- Swift 应用严格类型检查、Rust 格式、两套严格 Clippy、默认和全特性各 92 项、Swift 无宿主和混合测试 73 项通过，含长截图文字框回归。预检日志为 `artifacts/macos/U2-4a-adaptive.log`。

未操作真实 GUI。浅深色背景、中文输入法和实际多屏交互待用户按 [U2-4a](README.md#u2) 亲测。

## 交付构建 0.18.2 (258)

在干净的 `553e1cdb65bd3ccfacd9f776071d4a1b68630aaa` 上执行 `DEVELOPER_DIR=/Library/Developer/CommandLineTools scripts/macos/verify.sh U2-4a-553e1cd-258-dev`。Rust 格式、两套严格 Clippy、默认和全特性各 92 项、Swift 无宿主及混合测试 73 项、Release 构建、包检查和 Mac 包的 Windows 依赖隔离检查通过。日志为 `artifacts/macos/U2-4a-553e1cd-258-dev.log`。

固定开发签名版 `dist/macos/U2-4a-553e1cd-258-dev/kiki.app` 仅含 arm64，最低 macOS 14.0。已在交付目录复核签名与版本，主程序 SHA-256 为 `30441fdab8375aa1aadbb6dfe82973196b96b9564cee506ae012e354b0eaf52b`，与构建记录一致。未发布。
