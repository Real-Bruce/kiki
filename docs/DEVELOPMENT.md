# 开发与验证

在仓库根目录运行构建命令。[Cargo 工作区](../Cargo.toml)默认构建 [Windows 应用](../apps/windows/Cargo.toml)，统一管理 `Cargo.lock` 和 Release 配置。两端共享 [kiki-core](../crates/kiki-core)。

## macOS 环境与构建

Apple Silicon、macOS 14.0 起。先按[固定签名说明](validation/macos/signing.md)配置本机开发证书。运行 `scripts/macos/verify.sh <构建目录名>` 执行非界面验证并出包，仅构建时运行 `scripts/macos/build-app.sh <构建目录名>`。每次使用新目录名，签名应用位于 `dist/macos/<构建目录名>/kiki.app`。脚本支持完整 Xcode 和 Command Line Tools，详见[自动验证](MACOS_DEVELOPMENT_PLAN.md#checks)。

## Windows 环境与构建

Windows 11 x64、MSVC Build Tools、Windows SDK、PowerShell 7。Rust 1.88.0 和 x86_64-pc-windows-msvc 目标由仓库配置固定；使用 Cargo.lock，不随意升级依赖。

```powershell
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
cargo test --workspace --locked
cargo test --workspace --all-features --locked
cargo build --release --locked
```

程序位于 target/x86_64-pc-windows-msvc/release/kiki.exe。Windows 安装包使用 NSIS 3.13 构建。两端打包与签名见 [发布说明](RELEASING.md)，交互说明见 [使用说明](USAGE.md)。

原生集成测试访问热键、注册表、窗口和原子文件操作，受限沙箱可能拒绝这些调用。区分环境失败与产品失败，在有权限的桌面会话复测并保留原结果。若受限 TEMP 导致 Rust 归档重命名失败，可将当前构建进程的 TEMP/TMP 指向仓库内忽略的 artifacts/build-tmp。

按功能查找设计、源码和验证入口见 [模块索引](modules/README.md)。

## 模块与约束

| 路径 | 职责 |
| --- | --- |
| [apps/windows](../apps/windows) | Windows 应用包与资源编译脚本，版本来自 [apps/windows/VERSION](../apps/windows/VERSION)，功能模块直接放在 [src](../apps/windows/src) 下 |
| apps/macos | Xcode 工程、SwiftUI 界面、无宿主测试与应用资源，版本从 [apps/macos/VERSION](../apps/macos/VERSION) 注入 [Info.plist](../apps/macos/Settings/Info.plist) |
| crates/kiki-core/src | 平台无关的坐标、图像、选区、标注、配置及会话模型 |
| crates/kiki-macos | macOS 系统交互和供 Swift 调用的 Rust 静态库与头文件 |
| resources | 编译和分发使用的图标、清单、许可原文 |
| scripts | Windows 打包、区域验证和性能采样，macOS 构建与验证脚本在 scripts/macos |
| docs | 使用、开发、规格、进度及验证说明 |

代码与 Git 规则见 [AGENTS.md](../AGENTS.md)。界面变化必须运行实际程序检查，并核对最终成图，不能只跑单元测试。

### Windows 源码目录

[main.rs](../apps/windows/src/main.rs) 声明下列模块，调用 `app::run()` 启动应用，启动失败时调用 `app::show_error()`。每个目录以 `mod.rs` 为入口，子模块文件和测试与入口同级。跨模块引用从包内根路径开始，例如 `crate::ui::palette`。

| 子目录 | 职责 |
| --- | --- |
| app | 应用生命周期、托盘消息路由、单实例、COM 运行环境、系统热键和自启 |
| capture | 桌面与区域帧采集、显示器枚举、可见窗口识别及捕获测试 |
| editor | 截图编辑窗口、选区绘制、工具条、取色、文字输入、长截图及编辑验收测试 |
| pinned | 贴图窗口、操作与绘制 |
| settings | 设置窗口、布局、恢复默认对话框、偏好同步与配置存储 |
| output | 后台输出、剪贴板、保存、成图合成与 WIC 编码 |
| graphics | 多种窗口共用的图形设备与标注绘制 |
| ui | 共用菜单、参数控件、文本查看器、主题色与图标 |
| diagnostics | 仅诊断特性启用的探针与性能采样 |

编辑画布、设置和贴图共用 [graphics/device.rs](../apps/windows/src/graphics/device.rs)。长截图的采集与遮罩分别位于 [editor/long_capture.rs](../apps/windows/src/editor/long_capture.rs) 和 [editor/long_capture_mask.rs](../apps/windows/src/editor/long_capture_mask.rs)。[目录整理验证](validation/engineering/windows-layout-2026-12-18.md)

## 普通启动参数

- --settings：打开设置；已有实例时转发请求。
- --capture：开始截图。
- --capture-screen：选择鼠标所在屏幕。
- --theme=light / --theme=dark：指定启动主题。

应用保持单实例；测试前确认运行进程的实际路径，避免把旧版窗口误判为新构建。

## 诊断构建

建议使用独立输出目录，避免覆盖普通发行程序：

```powershell
cargo build --release --locked --features diagnostics --target-dir target/diagnostics
./target/diagnostics/x86_64-pc-windows-msvc/release/kiki.exe --settings --config-dir artifacts/dev-config --accessible-capture
```

--config-dir 隔离应用配置，但不隔离单实例锁、系统热键或系统开机启动项。不要在测试时修改用户实际自启设置。--accessible-capture 使诊断画布可被自动化枚举，普通构建保留 ToolWindow 样式。

| 诊断参数 | 用途 |
| --- | --- |
| --probe <目录> | 真实桌面和中心裁剪 PNG、捕获耗时 |
| --stress <目录> | 100 次捕获释放与资源采样 |
| --cancel-stress <目录> | 100 次取消及同进程恢复 |
| --annotation-probe <目录> | 测试底图及桌面裁剪的标注合成 |
| --trace-window-targets <文件> | 窗口类别、样式和边界；不记录标题或输入 |
| --pin-demo / --pin-4k-demo | 两张测试图 / 四张可见 4K 测试图 |
| --pin-stress <目录> | 100 轮四张独立 4K 图资源采样 |
| --pin-sample <目录> | 可见贴图有界资源采样 |
| --tray-menu | 托盘菜单预览，选择后退出 |

仅显式启用探针。真实桌面图可能包含个人信息，原始结果放忽略的 artifacts，不能直接作为公开测试数据。诊断结果不等同于完整用户流程通过。

## 性能与验收

scripts/Measure-Startup.ps1 采集 30 次进程启动到热键/托盘就绪；Measure-Performance.ps1 采集首次截图、重复生命周期与闲置 CPU；Measure-Idle.ps1 读取指定进程的外部闲置指标。

每次报告说明源码版本、构建模式、机器、显示器和采样方法。应用内时延不能混称物理键盘全链路时延，不通过清空工作集优化指标。

当前待验项见 [PROGRESS.md](PROGRESS.md)，环境矩阵见 [实施清单](IMPLEMENTATION_PLAN.md)，历史性能证据见 [P7](validation/engineering/P7.md)，历史文档与构建复核见 [DOCS_REFRESH](validation/engineering/DOCS_REFRESH.md)。
