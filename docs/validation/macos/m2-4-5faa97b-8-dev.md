# M2.4-5faa97b-8-dev · 文字图标与直接输入

2026-12-15，用户反馈文字图标在中文系统显示为「格式」，文字输入后还要额外确认。修复后工具栏用固定笔画绘制 T。输入时工具栏继续可用，单击编辑框外或切换工具自动结束当前文字编辑。回车换行，Esc 取消当段编辑。选词与组合按键由原生文字输入处理。[Apple 的文字输入接口](https://developer.apple.com/documentation/appkit/nstextinputclient)

工具栏复制和保存直接使用当前文字。保存也可用 **⌘S**。输出在快照中写入当前文字，保存取消或输出失败后可回到原输入框继续修改。移动、旋转和重编仍按 [U2-4](README.md#u2) 复验。

## 构建与自动验证

版本 `0.6.1 (8)`，源码 `5faa97bd2f9fdd231120b7b138efb8c5a66067d2`。用 Xcode 27.2 从干净工作区运行 `scripts/macos/verify.sh M2.4-5faa97b-8-dev`。产物为 `dist/macos/M2.4-5faa97b-8-dev/kiki.app`。主程序 1,262,096 字节，SHA-256 为 `3a2d75eb5568cfe5de8de5be67f36113f9ee2a95a53a161ad598e8c3e7e18234`。

- Rust 默认与全特性各 62 项、格式和严格 Clippy 通过。Xcode 与 Command Line Tools 无宿主测试各 20 项通过。
- 离屏检查确认中英文环境的 T 图标像素一致。验证点框外继续标注、直接切换工具、一段输入对应一次撤销、取消另存保留草稿及直接保存的 PNG 像素。新建和重编时直接输出的 PNG 与结束文字编辑后输出一致。
- 核对 `arm64`、最低部署版本 14.0、系统动态依赖、Debug 夹具隔离、应用标识 `com.realbruce.kiki` 和 [固定 Apple Development 签名](signing.md)。与 `M2.4-8202cf1-7-dev` 的指定要求一致，双向严格签名校验通过。

Xcode 日志位于 `artifacts/macos/M2.4-5faa97b-8-dev.log`，Command Line Tools 日志位于 `artifacts/macos/M2.4-text-clt-8.log`。

## U2-4 复验

先从菜单栏退出旧版，再打开修复版并按 **Control + 1**。确认工具栏显示 T 图形。框选后点击 T 并输入中文、英文和 emoji，直接点复制或按 **⌘S** 保存。再试点编辑框外、切换工具、撤销以及取消另存后继续输入。真实输入法和剪贴板行为待用户复验。

2026-12-15，用户回复「测试通过，继续任务」，并附上显示 T 图标、中文与多行文字的截图。记录为 U2-4 复验通过。
