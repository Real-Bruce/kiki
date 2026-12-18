# kiki

轻量的原生截图、标注与置顶贴图工具，支持 **Windows 11 x64** 和 **macOS 14 及以上版本的 Apple Silicon 设备**。框选画面、添加标注，再复制、保存或贴在其他窗口上方。

[English](README.md) · **简体中文**

[下载 Windows 版](#windows) · [下载 macOS 版](#macos) · [界面截图](#界面截图) · [文档索引](docs/README.md) · [版本变更](docs/CHANGELOG.md)

![kiki 全工具截图工具条](docs/screenshots/upgrade-v2/toolbar-light.png)

## Windows 版功能

- **截图：** 区域、可见窗口和当前屏幕截图。
- **标注：** 可编辑的矩形、箭头、画笔、文字、马赛克及顺序编号，支持撤销与重做，文字可移动和旋转。
- **取色：** 读取冻结图像原始像素，在 HEX / RGB 之间切换，复制颜色编码后继续取色。
- **长截图：** 在单屏固定区域内手动纵向滚动，拼接后继续标注并输出完整长图。
- **复制、保存与贴图：** 复制到剪贴板、保存 PNG / JPEG，或生成多张置顶贴图。贴图可拖动、缩放，复制与保存仍保持原图尺寸。
- **个性设置：** 选择工具条显示的工具，调整物理像素标注参数和圆角，配置全局热键，使用浅色、深色或跟随系统主题。

应用界面目前使用**简体中文**。矩形、箭头、画笔和文字默认开启；马赛克、编号、长截图和取色默认关闭，可在「设置 → 截图」中开启。

## 下载与使用

Windows 和 macOS 独立发布。[查看全部版本](https://github.com/Real-Bruce/kiki/releases)

### Windows

<!-- release:windows -->
[下载 Windows 2.0.10（EXE）](https://github.com/Real-Bruce/kiki/releases/download/v2.0.10/kiki-v2.0.10-windows-x64-setup.exe) · [发布说明与 SHA-256 校验文件](https://github.com/Real-Bruce/kiki/releases/tag/v2.0.10)
<!-- /release:windows -->

在 **Windows 11 x64** 上运行 `kiki-vX.Y.Z-windows-x64-setup.exe`，安装后从开始菜单打开。升级前请先从托盘退出旧版。

### macOS

<!-- release:macos -->
[下载 macOS 0.16.3（DMG）](https://github.com/Real-Bruce/kiki/releases/download/macos-v0.16.3/kiki-v0.16.3-macos-arm64.dmg) · [发布说明与 SHA-256 校验文件](https://github.com/Real-Bruce/kiki/releases/tag/macos-v0.16.3)

此版本使用临时签名，未经 Apple 公证，系统可能阻止打开。
<!-- /release:macos -->

在 **macOS 14 及以上的 Apple Silicon 设备**上打开 DMG，将 kiki 拖入「应用程序」，推出映像后启动。按 **Control + 1** 截图。Mac 版长截图仍在开发中。

### Windows 快捷键

1. 按默认快捷键 **Ctrl+Alt+A**，或从托盘菜单选择「开始截图」；快捷键可以在设置中修改。
2. 拖动框选，或单击高亮窗口，再通过工具条添加标注。
3. 按 **Enter** 复制、**Ctrl+S** 保存、**Ctrl+P** 贴图。**Esc** 先取消当前操作，无活动操作时取消截图。

文字输入时 **Enter** 换行，**Ctrl+Enter** 完成输入。非文字输入时使用 **Ctrl+Z / Ctrl+Y** 撤销或重做。

贴图支持拖动、滚轮缩放、**Ctrl+0** 恢复原比例和 **Esc** 关闭。复制与贴图不会自动保存文件。关闭设置后仍驻留托盘，退出请使用托盘菜单。

设置保存在 `%LOCALAPPDATA%\kiki`，不跟随 EXE 目录。更多编辑、参数及输出操作见[完整使用说明](docs/USAGE.md)。

长截图限单屏纵向手动滚动；进入时会丢弃当前标注、文字草稿及撤销/重做记录，失败或取消也不恢复。Codex 内置浏览器 Daily 页面存在已记录的拼接漏段问题。HDR → SDR 尚未完成，真实多屏与混合 DPI 验证仍不完整。完整范围见[当前限制与验证状态](docs/PROGRESS.md)。

## 界面截图

### 通用

管理开机启动，打开设置文件夹。

![通用设置](docs/screenshots/settings-refinement-v2.0.1/general-light.jpg)

### 快捷键

自定义截图热键，查看贴图快捷键。

![快捷键设置](docs/screenshots/settings-refinement-v2.0.1/shortcuts-light.jpg)

### 截图

选择工具条显示的工具，调整默认标注样式。

![截图设置：默认标注样式与圆角滑杆](docs/screenshots/corner-balanced-v2.0.4/corners-light.png)

### 贴图

将截图置顶显示，拖动、缩放或一次关闭所有贴图。

![贴图设置](docs/screenshots/settings-refinement-v2.0.1/pinned-light.jpg)

### 外观

跟随系统主题，或选择浅色与深色模式。

![外观设置](docs/screenshots/settings-refinement-v2.0.1/appearance-light.jpg)

## 开发

[Windows 应用](apps/windows)是 Cargo 工作区的默认成员。[macOS 应用](apps/macos)使用独立的[构建与测试脚本](docs/MACOS_DEVELOPMENT_PLAN.md#checks)。两端共用 [kiki-core](crates/kiki-core)。以下 Windows 命令从仓库根目录运行。

需要 Windows 11 x64、MSVC Build Tools、Windows SDK 和 PowerShell 7。生成安装程序需要 NSIS 3.13。仓库固定 **Rust 1.88.0**、**2024 edition** 并提交 `Cargo.lock`。使用 Win32、Direct2D、DirectWrite 实现原生 UI，使用 WIC 编码图片。

```powershell
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
cargo test --workspace --locked -- --test-threads=1
cargo test --workspace --all-features --locked -- --test-threads=1
cargo build --release --locked
./scripts/Package-Windows.ps1
```

程序输出到 `target/x86_64-pc-windows-msvc/release/kiki.exe`，两端安装包与 SHA-256 校验文件在 `dist/`。Windows 版本来自 [apps/windows/VERSION](apps/windows/VERSION)，macOS 版本来自 [apps/macos/VERSION](apps/macos/VERSION)。

设计、开发与验证资料按[功能模块](docs/modules/README.md)组织。修改前阅读[开发与诊断](docs/DEVELOPMENT.md)、[打包与发布](docs/RELEASING.md)和 [AGENTS.md](AGENTS.md)。工程文档使用简体中文。报告问题时请提供 Windows 版本、屏幕分辨率与缩放、复现步骤及预期结果。

## 许可

本项目采用 [MIT 开源协议](LICENSE)。

第三方组件保留各自的许可证。许可原文随两端应用提供。 [第三方许可说明](docs/THIRD_PARTY_LICENSES.md)
