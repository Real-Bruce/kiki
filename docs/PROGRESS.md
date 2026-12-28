# 当前进度

Windows 版本为 **2.0.10**（[apps/windows/VERSION](../apps/windows/VERSION)），macOS 开发版本为 **0.18.2**（[apps/macos/VERSION](../apps/macos/VERSION)，统一普通截图与长截图的文字框）。Windows 旧版便携包的验收结果仍按原记录保留。[按模块阅读](README.md) · [实施历史](IMPLEMENTATION_HISTORY.md) · [验证记录](validation/README.md)

## 分平台发布 · 2026-12-18

[联合版 v2.0.10](https://github.com/Real-Bruce/kiki/releases/tag/v2.0.10) 保留在 `5d1de3f`，提供 Windows 2.0.10 和 macOS 0.16.0。此前的[安装包验证](validation/engineering/installers-2026-12-18.md)和[分平台版本验证](validation/engineering/platform-versions-2026-12-18.md)记录当时的构建和验收范围。

提交 `221d829` 已将 Windows 版本文件移至应用目录。新工作流根据 `windows-vX.Y.Z` 或 `macos-vX.Y.Z` 单独构建并发布对应平台，安装包附独立校验文件。

首个独立发布标签为 `macos-v0.16.3`。本轮在 `codex/platform-releases` 合入 `codex/macos-window-selection` 至 `d2bd9b1`，保留窗口选取和单键截图修复，按用户要求合入本地 `main`。合并预检通过，见[验证记录](validation/engineering/independent-releases-2026-12-18.md#macos-0163-合并预检)。Windows 继续使用联合版，无新增标签。

[macOS 0.16.3](https://github.com/Real-Bruce/kiki/releases/tag/macos-v0.16.3) 已从 `ccf5754` 独立发布。发布页注明使用临时签名，未经 Apple 公证。正式签名公证及 [U6-1、U6-2](validation/macos/README.md#u6) 实机安装与升级待验。Windows 原生安装测试留待 Windows 标签触发。

提交 `0ce3da1` 修复了中英文 README 的发布页空列表问题。Windows 2.0.10 和 macOS 0.16.3 均直连实际发布页及对应安装包。已[核对公开附件和 SHA-256](validation/engineering/independent-releases-2026-12-18.md#发布后下载复核)。

两端发布流程已加入 [`update-readme`](RELEASING.md#自动更新下载入口)。正式发布成功后自动向 `main` 提交中英文 README，只更新本平台的版本、下载入口、发布页及适用的公证提示。[本地测试和离线模拟通过](validation/engineering/independent-releases-2026-12-18.md#发布后自动更新下载入口)。本轮未变更应用版本或创建标签，待下一次平台发布确认 Actions 实际写入结果。

<a id="mac-status"></a>

## macOS 版开发交接 · 2026-12-28

**macOS 0.18.2 发布准备**　基于 `b3c0adb` 整理[中文更新记录](CHANGELOG.md)和英文附注标签 `macos-v0.18.2`。本地发布脚本两平台模拟及 README 自动更新 6 项测试通过。按用户要求合入本地 `main`，由用户先推送 `main`，再推送 macOS 标签。GitHub 构建、发布和下载链接更新待核对。Windows 版本不变，U2-4a、U5 与 U6 亲测状态按原记录保留。

**U2-4a 普通截图文字框**　按用户要求与长截图共用透明自适应文字框，移除普通截图的磨砂背景和固定最小宽高。[0.18.2 (258) 自动验证及签名检查通过](validation/macos/u2-4a-text.md)，源码 `553e1cd`，开发包 `dist/macos/U2-4a-553e1cd-258-dev/kiki.app`。待用户亲测 [U2-4a](validation/macos/README.md#u2)。

**U5-4b 长截图文字输入框**　用户反馈小窗内的输入框过大且灰底遮挡正文。改用透明背景和贴合文字的细边框，随输入、删除、换行和字号调整大小。预览按画布比例显示，原图字号不变。[0.18.1 (256) 自动验证及签名检查通过](validation/macos/u5-4b-text.md)，源码 `ebdc33e`，开发包 `dist/macos/U5-4b-ebdc33e-256-dev/kiki.app`。待用户亲测 [U5-4b](validation/macos/README.md#u5)。

**U5-4a 长截图预览窗口**　用户反馈完成后的整屏遮罩妨碍操作。改为关闭遮罩并用独立窗口等比显示长图，可移动、缩放、按需全屏。缩放保留浏览进度与编辑历史。[0.18.0 (254) 自动验证及签名检查通过](validation/macos/u5-4a-window.md)，源码 `1f37215`，开发包 `dist/macos/U5-4a-1f37215-254-dev/kiki.app`。下一步请用户复测 [U5-4、U5-4a](validation/macos/README.md#u5)。

**U5-2 滚动几次后提示无法对齐**　用户反馈滚动过程中无法继续拼接。0.17.1 改为暂时失配时保留采集，滚回重叠区域可继续，优化队列积压与轻微文字重绘匹配。[0.17.1 (252) 自动验证和固定签名检查通过](validation/macos/u5-2-recovery.md)，源码 `da5f180`，试用包 `dist/macos/U5-2-da5f180-252-dev/kiki.app`。下一步待用户在原页面复测 [U5-2、U5-2a](validation/macos/README.md#u5)。

**M5 已交付用户亲测**　[0.17.0 (250) 自动验证及构建通过](validation/macos/m5-5-limits.md#build-250)。源码 `ab73b0a`，固定签名开发包 `dist/macos/M5-ab73b0a-250-dev/kiki.app`。默认关闭，在截图设置中开启。真实屏幕流、接缝、触控板及成图操作待 [U5-1 至 U5-5](validation/macos/README.md#u5)。下一步按反馈复测，并推进 M6 性能、包检查与发布准备。未发布。

**M5.5 上限与取消重开**　已实现精确到限停流和取消后有界等待。通过 [12 MiB 长图、分配失败与 100 轮模拟验证](validation/macos/m5-5-limits.md)，已备好 [U5 测试材料](validation/macos/u5-numbered.txt)。源码 `f245d05`，交付前复跑有四项异步测试超时，构建 249 未出包。改用完成状态等待后 68 项通过，已重建为 250。

**M5.4 静态长图编辑**　已接入默认关闭的长截图工具、完成后定位与标注、整图输出。Rust 两套各 82 项、Swift 68 项通过，含 256 种工具组合。[非界面验证](validation/macos/m5-4-editor.md)。源码 `409321e`。

**M5.3 实时采集**　已接入 SCStream、后台拼接、有界帧队列、目标检查和独立预览窗口。[自动验证](validation/macos/m5-3-stream.md)通过，源码 `bc2b73a`，真实流和界面待验。

**M5.2 长截图状态转换**　已完成 Swift 与 Rust 的入口状态、单屏重选及 Shift 参考框校验。进入即丢弃普通文档和草稿，取消及首帧失败不恢复。源码 `1200f08`，[0.16.3 (245) 非界面验证及构建通过](validation/macos/m5-2-setup.md)。Rust 默认及全特性各 78 项、Swift 65 项通过。工具条入口在 M5.4 接入。

**M5.1 长截图离线帧匹配**　已实现无方向输入的接缝匹配和回滚识别。默认与全特性 Rust 各 75 项、Release 长截图专项 16 项、Windows 目标类型检查及严格 Clippy 通过。[离线验证](validation/macos/m5-1-offline.md)，实现提交 `d4b1d8e`。

**U0-4a 单键截图**　按反馈移除功能键菜单，保留原录入方式。允许单独注册和读取 F1–F12，普通按键仍需组合。[0.16.3 (238) 自动验证及构建通过](validation/macos/u0-4a-d5e5b67-238-dev.md)，源码 `d5e5b67`，待用户亲测。

**U0-4a 功能键（0.16.2）**　用户反馈 macOS 27、0.16.0 中 Control + F1 / F8 无法正常设置，功能键显示为键码。已统一 F1–F12 名称，允许直接选取 Control 组合，注册失败保留原绑定并提示检查冲突。[0.16.2 (236) 构建与验证](validation/macos/u0-4a-f7f979f-236-dev.md)，源码 `f7f979f`，完整重跑通过，待用户亲测。

**U2-1 窗口选取回归**　用户反馈悬停无法识别窗口，单击也无法选中，原构建号未提供。本机 Quartz 元数据中有覆盖整屏的 20 层窗口。已按指针所在屏幕跳过覆盖整屏的非普通层，保留局部面板遮挡。新增负坐标副屏用例修复前失败、修复后通过。[0.16.1 (234) 构建与自动验证通过](validation/macos/u2-1-a5f2377-234-dev.md)，源码 `a5f2377`，待用户复测 U2-1。

**M4.4 动态工具条已通过用户复测。** 用户上次复测的固定签名版为 `0.16.0 (23)`。 [构建与验证](validation/macos/m4-4-ea294f0-23-dev.md) · [开发计划](MACOS_DEVELOPMENT_PLAN.md)

两端从 `main` 按[各自的平台标签](RELEASING.md)发布。原 `macos` 分支保留在联合版基线。

2026-12-18 在 `macos` 分支提交 `1be0219`，将应用工程移至 [apps/windows](../apps/windows) 和 [apps/macos](../apps/macos)。根 Cargo 工作区默认构建 Windows，保留两端脚本入口、版本和输出目录。Windows 目标类型检查与严格 Clippy 通过，原生编译和 ZIP 待 Windows 环境验证。[迁移与检查记录](validation/engineering/apps-layout.md)

从该提交用 Command Line Tools 和 Xcode 分别构建 `0.16.0 (23)`，两份应用均通过固定签名检查。Rust 默认和全特性各 65 项通过，Swift 两套各 61 项通过。马赛克预览用例在两套环境各超时一次，重跑通过，保留间歇性失败记录。交付包为 `dist/macos/apps-1be0219-23-dev/kiki.app`，新包未做界面验收。[构建与验证](validation/macos/apps-1be0219-23-dev.md)

**试用包录屏授权**　用户已通过 [U0-5](validation/macos/README.md#u0)，确认从 M2.2 换到 M2.3 可沿用录屏授权。按用户要求，后续 macOS 开发与试用包统一使用本机固定的 Apple Development 证书与 `com.realbruce.kiki`。签名配置缺失、签名失败或身份不符时停止出包。[配置与检查](validation/macos/signing.md)

| 阶段 | 代码 | 自动验证 | 用户亲测 | 交接 |
| --- | --- | --- | --- | --- |
| M0.1 环境与基线 | 已完成 | 工具链探测通过，完整 Xcode 缺失 | 未交付 | Rust 1.88.0 与 Swift 6.4 可用。[探测记录](validation/macos/m0-1-baseline.md) |
| M0.2–M0.4 工程、桥接与原生截图 | 已实现 | Rust 6 项、Swift 5 项、Release 包检查通过。完整 Xcode 与 Windows 检查待补 | 用户通过 | `0.1.0 (1)`，源码 `0897241`。[构建与验证](validation/macos/m0-0897241-1.md) |
| M1.1 共享核心 | 已实现 | 原 49 项测试清单一致，默认及全特性均通过，Windows 目标类型检查通过 | 随 M1 交付 | `kiki-core` 独立。[迁移核对](validation/macos/m1-1-core.md) |
| M1.2–M1.4 框选、箭头与输出 | 已实现 | Rust 57 项、Swift 6 项、Release 包检查通过 | 用户通过 | `0.2.0 (2)`，源码 `9e7d4ae`。当前屏框选与调整、箭头及撤销重做、剪贴板 PNG 和另存 PNG。[构建与验证](validation/macos/m1-9e7d4ae-2.md) |
| M2.1 窗口和屏幕选取 | 已实现 | Rust 59 项、Swift 8 项、Release 包检查通过 | 用户通过 U2-1 | `0.3.0 (3)`，源码 `8f22d83`。[构建与验证](validation/macos/m2-1-8f22d83-3.md) |
| M2.2 跨屏框选与成图 | 已实现 | Rust 62 项、Swift 10 项、Release 包检查通过 | 用户通过 U2-2 | `0.4.0 (4)`，源码 `57b6414`。[构建与验证](validation/macos/m2-2-57b6414-4.md) |
| M2.3 矩形与画笔 | 线宽滑杆修复 | Rust 62 项、Swift 13 项、浅深离屏对照及固定签名检查通过 | 用户通过 U2-3 复验 | `0.5.1 (6)`，源码 `33a9b13`。[修复与构建记录](validation/macos/m2-3-33a9b13-6-dev.md) |
| M2.4 中文文字 | 固定 T 图标，直接复制保存，点框外或切换工具自动结束编辑 | Rust 62 项、Swift 20 项、像素与固定签名检查通过 | 用户通过 U2-4 复验 | `0.6.1 (8)`，源码 `5faa97b`。[修复与验证](validation/macos/m2-4-5faa97b-8-dev.md) |
| M2.5 设置与持久化 | 截图页与外观页的工具条预览居中。T 工具提供色板、字号滑杆与 px 读数 | Rust 62 项、Swift 30 项和固定签名检查通过 | 截图页与文字参数待 U2-5a、U2-5c 复测。主题预览待 U2-5d 复测 | `0.7.2 (11)`，源码 `e0232f4`。[主题预览修复](validation/macos/m2-5-e0232f4-11-dev.md) · [截图页与文字参数](validation/macos/m2-5-31ab469-10-dev.md) |
| M2.6 样式与主题 | 截图参数条提供滑杆与只读 px 值。设置的矩形、箭头、画笔和文字各使用独立滑杆 | Rust 62 项、Swift 33 项、设置独立写入与重读、PNG 像素及固定签名检查通过 | 用户确认两处滑杆修复复测通过 | `0.8.1 (13)`，源码 `dba2334`。[修复与验证](validation/macos/m2-6-dba2334-13-dev.md) |
| M3.1 成图与色彩 | 裁剪、标注、圆角和 PNG 编码分阶段处理。复制和保存共用不可变成图，贴图可复用。Display P3 转为 sRGB，无法可靠转换为 SDR 时结束本次采集 | Rust 63 项、Swift 37 项、PNG 边缘像素与固定签名检查通过 | 用户确认复测通过，外接屏环境未另列 | `0.9.0 (14)`，源码 `81ffdc7`。[构建与验证](validation/macos/m3-1-81ffdc7-14-dev.md) |
| M3.2 JPEG 与圆角 | 原生面板支持 PNG/JPEG，JPEG 采用 90% 品质、白底和 `.jpeg` 扩展名。设置提供默认格式和圆角预览。临时选择 JPEG 保留本次圆角和默认偏好 | Rust 63 项、Swift 41 项、PNG/JPEG 像素和固定签名检查通过 | 用户确认复测通过 | `0.10.0 (15)`，源码 `2cfffa1`。[构建与验证](validation/macos/m3-2-2cfffa1-15-dev.md) |
| M3.3 悬浮贴图 | 独立浮窗支持多张、拖动、滚轮与捏合、恢复比例、复制、保存与关闭。已修正浮窗初始化闪退 | Rust 63 项、Swift 44 项、原生浮窗构造与关闭、贴图像素和固定签名通过 | 用户确认两个创建入口的闪退修复复测通过。U3-3 其余操作及 U3-3a、U3-3b 环境未另列 | `0.11.1 (17)`，源码 `88a75b5`。[修复与验证](validation/macos/m3-3-88a75b5-17-dev.md) |
| M3.4 启动与帮助 | 登录启动默认关闭并回读系统状态。补齐贴图页、批量关闭、操作帮助及退出任务清理 | Rust 63 项，Swift 47 项，配置迁移、模拟登录项、退出任务及固定签名检查通过 | 用户确认复测通过。实际注销再登录环境未另列 | `0.12.0 (18)`，源码 `2a17a26`。[构建与验证](validation/macos/m3-4-2a17a26-18-dev.md) |
| M4.1 马赛克 | 默认关闭，可在截图设置开启。拖绘、移动和缩放时显示即时马赛克，松手后刷新精确预览。滑杆与滚轮调整颗粒 | Rust 64 项、Swift 52 项、拖动过程与静止预览像素、PNG 和固定签名检查通过 | 用户确认 U4-1 的拖动黑块修复。其他场景未另列 | `0.13.1 (20)`，源码 `8cf1eb6`。[修复与验证](validation/macos/m4-1-8cf1eb6-20-dev.md) |
| M4.2 连续编号 | 默认关闭。单击插入、拖动移动，删除后连续重排，撤销恢复位置和序号。滚轮及滑杆调整直径 | Rust 64 项、Swift 55 项、浅深色离屏预览、PNG/JPEG 像素和固定签名通过 | 用户确认复测通过 | `0.14.0 (21)`，源码 `24c952d`。[构建与验证](validation/macos/m4-2-24c952d-21-dev.md) |
| M4.3 取色 | 默认关闭。读取冻结底图的原始像素，Shift 切换 HEX/RGB，单击复制后可继续取色 | Rust 65 项、Swift 57 项、密度和透明间隙、Shift、复制失败重试及固定签名检查通过 | 用户确认 U4-3 复测通过，外接屏环境未另列 | `0.15.0 (22)`，源码 `3d346cc`。[构建与验证](validation/macos/m4-3-3d346cc-22-dev.md) |
| M4.4 动态工具条 | 七项可选工具跟随设置，窄屏收入「更多」。撤销、贴图、保存、复制和取消保留在主工具条，两处设置预览居中 | Rust 65 项、Swift 61 项、128 种组合、布局边界、菜单键盘逻辑、浅深离屏渲染和固定签名检查通过 | 用户确认复测通过，窄屏环境未另列 | `0.16.0 (23)`，源码 `ea294f0`。[构建与验证](validation/macos/m4-4-ea294f0-23-dev.md) |
| M5 单屏手动长截图 | 默认关闭，支持 Shift 参考框、实时预览、静态编辑和整图输出 | Rust 两套各 87 项、Swift 68 项、256 种工具组合、100 轮模拟取消重开和固定签名检查通过 | 待用户验证 U5 | `0.17.0 (250)`，源码 `ab73b0a`。[构建与验证](validation/macos/m5-5-limits.md#build-250) |

已确认 SwiftUI 界面、Rust 系统交互，最低 macOS 14.0，仅支持 Apple Silicon。默认截图键为 Control + 1（⌃1）。开发与试用交付独立的 `kiki.app`，正式分发使用 DMG，后续再考虑 Homebrew Cask。

本机为 arm64、macOS 27.3，默认工具链为 Command Line Tools。完整 Xcode 27.3 已安装，可在构建进程设置 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` 使用 Swift 6.4.4 和 SDK 27.3。固定版 Rust 安装在仓库忽略的构建目录。

2026-12-16 清理了旧版试用包、预检包及编译缓存。本机在 `dist/macos/` 保留 `M4.4-ea294f0-23-dev/kiki.app`，旧报告中的包路径用于追溯当时的构建。设计资料集中在[设计索引](design/README.md)，保留定稿、功能草图及 macOS 浅深色设计源文件。

## Windows 当前状态与下一步

2026-12-18 在 `macos` 分支进一步简化 [Windows 源码目录](../apps/windows/src)。九个功能目录直接位于 `src` 下，长截图与遮罩源码并排放在 `editor`。保留 Windows 版本 v2.0.10、构建命令与打包入口。默认和全特性检查、严格 Clippy、测试清单比对通过，原生链接、运行与 ZIP 待 Windows 环境复验。提交主题为 `refactor(windows): flatten feature modules under src`。[目录与验证记录](validation/engineering/windows-layout-2026-12-18.md)

F01–F12 已实现并按下表记录放行；已实现能力不因环境待验而重新搭建。v1.0.11 完成贴图菜单和悬停工具条优化，已在单屏 125% 下验证浅深界面、缩放及保存，并完成正式 ZIP 的解压启动与框选贴图。详见 [贴图界面验证](validation/pinned/pinned-ui-v1.0.11.md)。

1. v2.0.9 圆角锯齿经用户反馈已基本解决。v2.0.10 调整默认 JPEG 的圆角行为，默认与全特性串行测试各 96 项通过、7 项跳过，用户确认真机通过。[默认 JPEG 验证记录](validation/settings/jpeg-corner-v2.0.10.md)
2. 用 v1.0.24 在附件中的 IDE 预览复测框内外滚动，并在多图 README 中继续复验短选区配合 Shift 参考框跨越留白的拼接效果。Codex 内置浏览器 Daily 漏段仍待独立定位。 [实时遮罩实拍](validation/long-capture/long-capture-v1.0.24.md) · [参考框验证](validation/long-capture/long-capture-v1.0.23.md) · [多图排查](validation/long-capture/multi-image-v1.0.22.md) · [Daily 失败样本](validation/long-capture/long-capture-v1.0.3.md)
3. 补验普通框选后直接保存和复制至外部应用，以及贴图复制按钮；本次已补验框选后贴图和贴图保存。
4. 按下方环境遗留补齐实机矩阵；维护者指定任务优先于这些待验项。

## v2.0.10 默认 JPEG 与圆角设置

- 默认 JPEG 重置圆角为 0 px 并收起圆角行，切回 PNG 后从 0 px 开始调整。旧 JPEG 配置在加载时迁移。
- 实现提交为 `f40bc3d`。按用户要求快进合入本地 main 并添加附注标签 `v2.0.10`。[默认 JPEG 验证记录](validation/settings/jpeg-corner-v2.0.10.md)

## v2.0.9 圆角预览

- 以实际像素覆盖面积混合边线和遮罩，再合成到桌面底图。缓存按半径、位图尺寸及主题复用。已检查离屏 79 px 圆弧像素、拼接和 Release ZIP。
- 本地提交主题为 `fix(capture): composite rounded preview edges once`，验证样张、计时及实机待验范围见[圆角选框边缘](validation/capture/rounded-preview-v2.0.9.md)。

## v2.0.8 圆角边缘

- 圆角选框改用单层主题色描边。最终输出按圆弧覆盖像素的面积计算透明度，重点验证 79 px 圆角接直边及奇数短边的极小选区。
- 实现位于 `codex/rounded-edge-antialiasing`，提交主题为 `fix(capture): smooth rounded selection and output edges`。Release 候选 ZIP、前后对照 PNG、计时和用户验收步骤见[圆角验证记录](validation/output/rounded-edge-v2.0.8.md)。

## v2.0.7 设置文字排版

- 六页卡片左右留白由 20 DIP 调整为宽窗口 32 DIP、窄窗口 24 DIP，上下留白为 28 DIP，卡片间距为 20 DIP。页面标题与卡片正文左对齐，侧栏品牌和导航增加边缘留白。
- 分组标题布局步长为 44 DIP；普通设置行高 44 DIP，参数行高 48 DIP，标签与控件、读数按同一中心线对齐。窄窗口色板与文字分行，辅助段落字号为 13 DIP；关于页标题与说明间隔 6 DIP、主题间隔 20 DIP。
- 保留 v2.0.6 最窄工具条内收规则、42 DIP 工具行距及已有功能。格式、严格 Clippy、默认／全特性串行测试（各 90 通过、7 跳过）及 Release 打包通过；实现提交主题 `fix(settings): improve spacing and text alignment`，结果和便携包信息统一记录于[验证报告](validation/settings/settings-typography-v2.0.7.md)。界面检查由用户人工执行，本轮无新实机截图或视觉通过结论；既有多屏、混合 DPI、HDR、长截图等遗留不变。

## v2.0.6 工具开关包含关系

- 按工具全关时实际绘制的最窄工具条宽度定位八个开关行，在条内左右各留 24 DIP，工具显隐时列表固定居中，修正 v2.0.5 只按整行控件缩进的不足。
- 实现提交 `854374d`，主题为 `fix(settings): contain switches within the narrowest toolbar preview`。[检查与交付](validation/settings/toolbar-contained-v2.0.6.md)保留；当时按用户要求，真机效果由用户复验。

## 2026-11-24 至 2026-11-25 界面设计评审

用户选定 B 版分组排版、暖灰松绿主题和 A 版圆角细线图标。马赛克使用规整像素块，长截图使用双向下折线。选定图稿和实施记录见[整体升级方案](design/redesign/UPGRADE_PLAN.md)。

## v1.0.24 长截图实时遮罩

- 在原选区内滚动时，框内正文和框外遮罩下的同一页面同步移动。Windows 合成半透明遮罩，采集期间无需逐帧重画桌面背景。
- 最终版在 Windows 11 单屏 200% 下验证。滚轮让框外行号与框内正文一起上移 39 px，普通及 Shift 入口在浅深主题下均通过，导出 PNG 与原文档逐像素核对一致。实拍及便携包记录见[验证报告](validation/long-capture/long-capture-v1.0.24.md)。
- Edge 本地网页滚动两格，固定的 756 × 600 px 选区导出 756 × 1000 px，全部像素与源网页一致。实现提交为 `8b89758`，便携 ZIP 已解压校验。
- 本地 `main` 已快进合入截至 `f916b46` 的长截图修改与验收记录，版本标签为 `v1.0.24`。

## v1.0.23 长截图参考框

- 先框定输出，按住 Shift 启动长截图，再框出包含原选区的同一滚动正文。参考框提高匹配高度，预览和导出取原选区扫过的内容。原选区的连续像素失去重叠或参考帧无法对齐时，保留已拼接内容。
- 默认和全特性串行测试各 87 项通过、7 项按需运行，另行通过 4 项 Release 原生用例。已检查参考框提示、长图预览、PNG 像素及候选 ZIP。 [验证详情](validation/long-capture/long-capture-v1.0.23.md)
- 本地提交主题为 `fix(capture): use a selected reference area across blank seams`。候选包待 IDE 原场景复验。

## v1.0.22 长截图接缝判断

- 纯色重叠不参与有效接缝的唯一性判断。逐像素匹配可以用两处隔开的宽边界对齐低纹理区域，无法确定偏移时保留已拼接内容。
- 默认和全特性串行套件各 86 项通过、6 项按需运行。另行通过 3 项 Release 原生采集、回滚和 PNG 验证，便携 ZIP 已解压核对。 [接受条件与实测范围](validation/long-capture/long-capture-v1.0.22.md)
- 实现提交为 `4b96b50`。用户已在 IDE 场景复测，问题仍存在。桌面在运的解压版 EXE 已与候选包核对一致。

## 2026-11-18 设计与验证资料清理

- [设计索引](design/README.md)保留四张批准的基线图及九组浅深功能草图。移除旧设置稿、历史公开截图和 v1.0.5–v1.0.8 的 12 张通过样张。报告仍可查阅原图，失败对照帧及性能记录保留。清理前的受控文件可在 Git 提交 `8d970ea` 查阅。
- 清理本机旧版验收的独立 Cargo 缓存和解压副本。已核对 83 份 Markdown 中的 745 个本地路径引用，以及 13 个指向清理前提交的文件引用。文档维护提交主题为 `docs: prune superseded designs and verification assets`。下一步仍见上方待验清单。

## v1.0.21 按工具显示马赛克颗粒大小

- 「样式调整」中的马赛克颗粒大小随马赛克工具启用或隐藏，隐藏时保留已保存值。
- 设置专项 8 项通过，默认与全特性串行测试各 84 项通过、6 项跳过。便携包已解压核对，用户确认 v1.0.21 验证通过。 [验证记录](validation/settings/settings-mosaic-parameter-v1.0.21.md)
- 应用实现提交为 `de9b070`，验收随本地 `main` 的 `v1.0.21` 标签记录。

## v1.0.20 截图设置按工具显示尺寸

- 移除工具条预览右侧的展开箭头，仍可点击整行展开工具复选框。「样式调整」中的三项线宽和文字字号随对应工具显示。
- 设置专项 8 项通过，默认与全特性串行测试各 84 项通过、6 项跳过。便携包已解压核对，界面实机待用户复测。 [验证记录](validation/settings/settings-capture-tool-parameters-v1.0.20.md)
- 本地提交主题为 `fix(settings): show size controls for enabled tools`。

## v1.0.19 截图设置排版与交互

- 截图页的工具条预览整行可以直接展开或收起工具复选框。标注尺寸和圆角滑杆常驻，参数标签和范围在左侧，像素读数统一右对齐。圆角预览旁的两行说明调整为居中排列。
- 格式检查、严格 Clippy、默认与全特性串行测试和便携 ZIP 核对通过。用户负责界面复测。 [验证记录](validation/settings/settings-capture-layout-v1.0.19.md)
- 本地提交主题为 `fix(settings): edit tools from the toolbar preview`。

## v1.0.18 截图设置分组折叠

- 工具自定义、标注尺寸和圆角分组可以独立展开，重新打开设置窗口时默认收起。工具开关实时更新原有预览，操作提示、标注颜色和保存格式保持可直接操作。编号开启时仍显示独立的编号直径设置。
- 格式、严格 Clippy、默认及全特性串行测试通过，两套均为 83 项通过、6 项跳过。正式便携 ZIP 已解压核对。用户接手界面和实际导出验收。 [验证记录](validation/settings/settings-capture-sections-v1.0.18.md)
- 本地提交主题为 `fix(settings): group capture controls into disclosures`。下一步为用户使用便携包复测，公开截图待验收后更新。

## v1.0.17 便携包许可合并

- 便携 ZIP 仅含 `kiki.exe`、`README.txt` 和 `LICENSE.txt`。合并许可包含项目 MIT、第三方依赖许可、Rust 标准库版权声明和工具链许可文本。
- 正式 Release 构建、ZIP 解压清单、许可内容、EXE 版本和 SHA-256 核对通过。桌面已有 kiki 实例，解压包独立启动待补验。 [打包验证](validation/engineering/package-v1.0.17.md)
- 本地提交主题为 `chore(package): consolidate portable ZIP licenses`。

## v1.0.16 关于页帮助间距

- 根据 v1.0.15 的浅深实拍反馈，改用 DirectWrite 的实际文字布局计算帮助段落高度。标题与正文间距为 4 DIP，段落组间距为 16 DIP。
- 944 和 660 DIP 客户区宽度的布局回归通过，默认与全特性测试各通过 83 项、跳过 6 项。便携 ZIP 已解压核对，修订后的窗口效果待用户人工核对。 [功能验证](validation/settings/settings-about-spacing-v1.0.16.md)
- 本地提交主题为 `fix(settings): use measured About help spacing`，便携包标签为 `v1.0.16`。后续事项见本页开头。

## v1.0.15 关于页与设置文件入口

- 关于页直接显示产品、版本及分组操作帮助。移除两处弹窗按钮，第三方许可原文随便携 ZIP 提供。「打开设置文件夹」移至通用页「设置文件」。
- 自动检查覆盖自定义快捷键、快捷键不可用时的帮助、文件夹按钮的页面可见性及六页绘制回归。实际窗口排版和资源管理器打开效果由用户人工核对。 [功能验证](validation/settings/settings-about-v1.0.15.md)
- 用户随后确认浅深色界面通过，并提供关于页段落间距不齐的实拍。该问题在 v1.0.16 修订。
- 本地提交主题为 `fix(settings): show help inline on the about page`，供人工核对的便携包标签为 `v1.0.15`。后续事项见本页开头。

## v1.0.14 截图设置滑杆

- 去除「设置 → 截图」七项像素参数的数值输入框，右侧显示当前像素值。滑杆支持拖动和悬停滚轮微调，读数区域滚轮浏览页面。
- 单屏 125% 浅深界面、配置写入与真实贴图成图已检查。默认和全特性串行测试各 82 项通过、6 项跳过。Release ZIP 完成解压、版本及校验值核对，独立启动待现有旧版退出后补验。 [验证记录](validation/settings/settings-sliders-v1.0.14.md)
- 本地提交主题为 `fix(settings): replace numeric inputs with slider readouts`，补丁标签为 `v1.0.14`。后续继续处理上方待验项。

## v1.0.13 设置页截图残影

- 从「通用 → 开始截图」隐藏设置窗口时临时禁用该窗口的 DWM 过渡，等隐藏画面提交后再开始捕获。隐藏或捕获失败时沿用恢复设置并提示重试的流程。
- 用户人工复测浅色、深色均通过，两段录屏的框选预览无残影。单屏浅色 Release diagnostics 保存的 750 × 417 PNG 无残影。正式 ZIP 解压启动后，从通用页成功进入截图。82 项全特性串行测试通过，6 项按原标记跳过。[验证记录](validation/settings/settings-capture-v1.0.13.md)
- 本地提交主题为 `fix(settings): prevent window fade in screenshots`，补丁标签为 `v1.0.13`。

## v1.0.12 本地版本

- 用户要求合入 `main` 并新增标签；在已合入的目录整理基础上递增补丁版本至 1.0.12，保留旧标签。应用逻辑沿用 `68f8216`，版本与打包验证见 [目录整理记录](validation/engineering/windows-modules-2026-11-17.md)。
- 本地提交主题为 `chore(release): prepare v1.0.12 platform refactor`，带英文说明标签为 `v1.0.12`；不推送或发布远端。

## 最近维护：Windows 源码按功能分目录

- 按用户要求将 Windows 实现归入 `app`、`capture`、`editor`、`pinned`、`settings`、`output`、`graphics`、`ui`、`diagnostics`，入口只保留模块声明和启动／报错导出。同步迁移测试、资源相对路径及模块文档链接，功能逻辑与界面保持原样。
- 格式、全特性严格 Clippy 和正常桌面权限下的默认／全特性测试通过（各 82 通过、6 跳过）；首次沙箱测试的 4 项权限失败保留在 [目录整理验证](validation/engineering/windows-modules-2026-11-17.md)。Release 构建及交付情况见同一记录。
- 本次为内部结构整理，版本保持 v1.0.11，不新增发布标签；提交主题为 `refactor(windows): group platform modules by feature`。既有 GUI、多屏、HDR、长截图漏段和性能待验项继续保留，下一步仍按上方列表推进。
- 用户复测包：基于 `68f8216` 运行正式打包脚本，更新 `dist/kiki-v1.0.11-windows-x64.zip`；旧包已备份，17 个文件、版本及哈希核对通过，等待用户人工验证。补充记录提交主题为 `docs(build): record latest ZIP for manual verification`。
- 2026-11-17 按用户要求将 `codex/pinned-ui-polish` 快进合入本地 `main`，包含贴图优化、目录重构和最新打包记录，合入目标为 `3bdc7e9`。未推送远端，既有 `v1.0.11` 标签仍指向 `e67a502`；合并没有产生源码差异，沿用对应构建与测试结果。

## 最近维护：v1.0.11 贴图界面

- 贴图与托盘共用原生菜单样式；复制、保存和关闭复用截图工具条的矢量轮廓，按钮绘制与命中使用同一布局。
- 严格 Clippy、82 项串行测试、浅深 GUI 和正式 ZIP 烟雾验证通过。4K 隐藏贴图资源采样及待验项见 [验收记录](validation/pinned/pinned-ui-v1.0.11.md)。
- 在 `codex/pinned-ui-polish` 以 `fix(pinned): unify context menu and toolbar styling` 提交，本地版本标签为 `v1.0.11`。

## v1.0.10 开源发布

- 已将 `codex/docs-module-guide` 快进合入 `main`，包含双语 README、当前截图、模块文档和 MIT 协议；用户已确认接受历史中的姓名及个人邮箱公开，保留既有身份和提交历史。
- 按用户本次发布要求递增补丁版本至 1.0.10，使用带英文更新说明的 `v1.0.10` 标签；v1.0.9 或更早标签保持不变。已合并的文档分支清理后只保留 `main`，远端推送由用户执行。
- 被测源码为 `e24ee1d`。格式、全特性 Clippy、默认及全特性测试通过（各 82 通过、6 跳过）；保留首次沙箱中 4 项原生权限失败及正常桌面权限下的通过记录。真实 Release ZIP 含 MIT 原文，17 个条目解压核验及 SHA-256 校验通过，未覆盖旧 ZIP。
- 放行提交仅补充报告与进度，本地提交主题：`docs(release): record v1.0.10 validation`。本次未单独启动解压 EXE、运行新一轮手动 GUI 或性能测试，也未执行远端工作流。
- 本次应用功能代码未变，既有 GUI、多屏、混合 DPI、HDR 和长截图漏段待验／缺陷继续保留。

## 开源前检查与 MIT

- 检查当前受控文件、103 个历史提交及当前／历史图片，未发现入库密钥或明显工作资料；发现 Git 作者／标签邮箱、本机路径和测试环境信息。被忽略的 IDE、日志和浏览器测试资料含本地信息，不能直接随整个目录分发。详情与范围限制见 [检查报告](validation/engineering/open-source-audit-2026-11-13.md)，本次未改写历史或删除旧证据。
- 增加 MIT 协议及 Cargo 许可声明，更新双语 README、快速说明和打包脚本，未来 ZIP 将包含 `LICENSE`。增加 `.idea` 忽略规则，保留本地 IDE 文件。
- 已删除 14 个合入 `main` 且未被工作树占用的旧分支，保留 `main` 和当前文档工作分支；标签及远端引用未变。
- Cargo 元数据与隔离打包烟雾检查通过；打包检查复用已有 EXE，未重新构建、运行 GUI 或替换既有 ZIP。应用版本仍为 v1.0.9。本地提交主题：`chore: prepare MIT licensing and record open-source audit`。
- 后续用户已明确接受历史中的姓名和个人邮箱公开；本机路径等检查结果继续保留在报告中，未做历史改写。

## README 截图展示

- 中英文 README 均直接展示全部六张界面图：顶部截图工具条，以及通用、快捷键、截图、贴图、外观五个面板。移除“查看”链接表格和截图来源、日期、配置解释等过程性介绍，使用功能标题与简短说明。
- 图片引用与本地链接检查见 [文档检查补充](validation/engineering/docs-organization-2026-11-13.md#readme-截图展示修订)。仅更新 Markdown，版本保持 v1.0.9；本地提交主题：`docs: display all screenshots in bilingual readmes`。

## 文档模块整理与双语介绍

- 设计、开发和验证资料通过九个功能/工程模块关联；验收报告及其图片移入模块子目录，历史测试结论保留。阶段流水移入实施历史，当前页保留状态与缺项。
- README 改为英文主版，中文介绍位于 `../README.zh-CN.md`；两版均链接最新界面和五个设置面板。收录 2026-11-13 用户提供的六张原始 PNG，旧三张公开截图归档并注明历史来源。
- 修正文档中把规划时版本写成当前版本、遗漏撤销按钮、已删除版本同步脚本等过时表述。默认热键仍是 Ctrl+Alt+A，新四工具默认关闭。
- 验证与来源见 [本次文档检查](validation/engineering/docs-organization-2026-11-13.md)。本地提交主题：`docs: organize module guides and refresh bilingual readme`。未运行新一轮应用或性能验收。

## v1.0.9 设置界面整理

- 通用页补齐从框选到复制粘贴、保存和贴图的操作提示。截图页先显示工具开关和预览，数值范围紧贴对应参数，恢复截图默认设置移至页尾。快捷键框用边框和焦点状态提示可编辑。
- 单屏 125% 下查看了浅深设置窗口，实测工具开关、圆角滑杆、取消恢复及配置重启读取。默认与全特性测试各通过 82 项、跳过 6 项，Windows x64 ZIP 已解压核验。桌面操作中止后，手动截图输出链路待补。 [验收记录](validation/settings/settings-usability-v1.0.9.md)
- 本地提交主题为 `fix(settings): simplify layout and first-use guidance`。其他 DPI、多屏和 HDR 继续按既有记录补验。

## 已确认功能状态

用户于 2026-11-10 确认功能方案及验收文档。此表为唯一当前功能状态入口；各版本报告保存当时证据，不建立第二份竞争状态表。

[开发说明](FEATURE_PLAN.md) · [验收计划](ACCEPTANCE_PLAN.md) · [模板](validation/FEATURE_ACCEPTANCE_TEMPLATE.md)

| ID | 功能／目标版本 | 前置阶段 | 草图 | 状态 | 验收报告 | 实现提交／标签 |
| --- | --- | --- | --- | --- | --- | --- |
| F01 | 直接编辑与截图边缘 / v0.3.0 | v0.2.2 | S01 | 已按用户确认本地放行，环境回归待补 | [F01](validation/capture/F01-v0.3.0.md) | `840fdd4`／`v0.3.0` |
| F02 | 独立线宽与滚轮 / v0.4.0 | F01 | S02、S03 | 随 F03 合入主分支，滚轮和双向同步人工通过，环境回归待补 | [F02](validation/annotation/F02-v0.4.0.md) | `6fe4e7c`／独立标签待验收 |
| F03 | 连续字号 / v0.5.0 | F02 | S01–S03 | 已按用户确认合入并本地放行，实机矩阵待补 | [F03](validation/annotation/F03-v0.5.0.md) | `8773b38`／`v0.5.0` |
| F04 | 截图圆角 / v0.6.1 | F03 | S03 | 按用户要求本地放行，首次进入布局原生回归通过，实机矩阵待补 | [F04](validation/output/F04-v0.6.0.md) | `32aa569`／`v0.6.1` |
| F05 | PNG/JPEG / v0.7.0 | F04 | S03 | 按用户要求本地放行，浅深模式保存人工通过，贴图与环境矩阵待补 | [F05](validation/output/F05-v0.7.0.md) | `c0d87c9`／`v0.7.0` |
| F06 | 恢复截图默认 / v0.7.1 | F05 | S03 | 已完成，浅深界面与原生回归通过，补验项见报告 | [F06](validation/settings/F06-v0.7.1.md) | `900c4ba`／`v0.7.1` |
| F07 | 工具显示开关 / v0.8.0 | F06 | S03、S09 | 已完成，浅深界面、重启、输出及原生回归通过，补验项见报告 | [F07](validation/capture/F07-v0.8.0.md) | `2ffef72`／`v0.8.0` |
| F07 修订 | 工具条实时预览 / v0.8.1 | F07 | S03、S09 | 按用户要求本地放行，浅深主题与窄设置窗口实测通过 | [修订验收](validation/capture/F07-v0.8.1.md) | `c9fc767`／`v0.8.1` |
| F08 | 马赛克 / v0.9.0 | F07 | S02–S04 | 按用户要求合入主分支并标记本地版本，跨环境及百轮资源待验 | [F08](validation/annotation/F08-v0.9.0.md) | `faff207`、`989e9cd`／`v0.9.0` |
| F09 | 顺序标识 / v0.10.0 | F08 | S05 | 按用户要求本地放行。编号历史、参数和输出自动通过，实机多 DPI、整进程重启及外部应用粘贴显示待补 | [F09](validation/annotation/F09-v0.10.0.md) | `0300e86`／`v0.10.0` |
| F10 | 取色 / v0.11.0 | F09 | S06 | 按用户要求本地放行。Shift、剪贴板往返及模拟采样边界自动通过，真实双屏和中文 IME 候选待补 | [F10](validation/color-picker/F10-v0.11.0.md) | `ae75019`／`v0.11.0` |
| F11 | 长截图及长图编辑 / v1.0.0 | F10 | S07、S08 | 已按用户要求合入主分支并标记本地版本，实体双屏和混合 DPI 后续补验 | [F11](validation/long-capture/F11-v1.0.0.md) | `31a748e`／`v1.0.0` |
| F12 | 最终工具条精简 / v1.0.2 | F11 | S09 | 已按用户要求本地放行，实机遗留项见报告 | [F12](validation/capture/F12-v1.0.2.md) | `a5fdced`／`v1.0.2` |

## 既有阶段状态

| 阶段 | 当前情况 | 证据 |
| --- | --- | --- |
| P0/P1 规划与工程 | 完成，Rust 1.88.0 / 2024 / MSVC x64 | [P1](validation/engineering/P1.md) |
| P2 捕获 | 单屏 SDR 通过；多屏实机待验，HDR 映射未完成 | [P2](validation/capture/P2.md) |
| P3 选区与工具条 | 已实现，后续主题与图标修订已实测；完整边界/DPI 矩阵待验 | [界面记录](validation/capture/UI_POLISH.md) |
| P4 标注 | 矩形、箭头、画笔、透明文字、旋转和撤销已实现；完整 IME 矩阵待验 | [文字记录](validation/annotation/P4_TEXT.md)、[界面记录](validation/capture/UI_POLISH.md) |
| P5 输出与贴图 | 单屏 SDR 验收完成，失败恢复与 Word 粘贴有记录 | [P5 完成记录](validation/output/P5_COMPLETION.md) |
| P6 设置与主题 | 六页设置、暖灰松绿主题、托盘与首次使用已实现 | [P6](validation/settings/P6.md) |
| P7 性能与完整验收 | 本机回归完成，200% 时延波动及跨环境缺项保留 | [P7](validation/engineering/P7.md) |
| P8 交付 | 本地便携包通过既有验收；独立干净系统待验 | [P8](validation/engineering/P8.md) |

## 既有环境与功能遗留

1. 真实双屏、混合 DPI、负坐标/竖屏、显示器间隙、热插拔及锁屏仍需补测；多屏暂缓不等于删除支持。
2. HDR → SDR 色彩路径尚未完成，现有 SDR 结果不代表 HDR 支持。
3. 不同环境下的中文 IME、重编取消、系统主题广播和登录自启仍待验证；各功能特有缺项保留在对应报告。
4. 200% 后续截图时延波动仍待复核；性能口径与未达标样本保留在 [P7](validation/engineering/P7.md)。
5. 独立无开发工具的 Windows 11 x64 系统仍需验收新安装程序。
6. 公开图库已纳入浅深色截图设置的参数和圆角区域。深色截图工具条及关于页仍待补图。

历史修改与旧版验证见 [实施历史](IMPLEMENTATION_HISTORY.md)，用户可见变化见 [版本变更](CHANGELOG.md)。
