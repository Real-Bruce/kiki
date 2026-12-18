# kiki macOS 开发方案

**技术方案 · 2026-12-14**　[详细开发计划与模型交接](MACOS_DEVELOPMENT_PLAN.md) · [界面亲测清单](validation/macos/README.md) · [已确认要求与界面评审](design/macos/README.md) · [浅色稿](design/macos/light.png) · [深色稿](design/macos/dark.png)

**已确认**　最低 macOS 14.0，仅支持 Apple Silicon。全局截图默认 Control + 1（⌃1）。开发和试用直接交付独立的 `kiki.app`，正式分发使用 `.dmg`。Homebrew Cask 留待后续评估。下文的具体实现与交互仍为评审方案。

目标是用 SwiftUI 做出符合 Mac 操作习惯的 kiki，用 Rust 接入 macOS 系统并复用已有的图像和编辑逻辑。建议采用**一个应用进程、一个 SwiftUI 生命周期、一份 Rust 静态库**。首个可试用版本验证用户能否按热键、框选、画箭头、复制，回到原应用直接粘贴。

本稿只规划 Mac 版。现有 [Windows 首版规格](PRODUCT_SPEC.md)与 [v2.0.10 进度](PROGRESS.md)继续生效。Mac 开发从[当前任务](PROGRESS.md#mac-status)接手。开发模型自动完成代码与单元测试验证，用户本人负责真实界面验证。Windows 的通过记录不计入 Mac 验收。

## 1. 平台职责

| 边界 | 负责 | 不能越过的边界 |
| --- | --- | --- |
| SwiftUI 界面 | App、菜单栏、设置、工具条、参数条、遮罩与手柄、权限说明、错误反馈、长图缩略导航 | 只读 Rust 快照并发送操作，不另存一份标注列表、历史或全局偏好 |
| Swift 的 AppKit 视图适配 | 承载 SwiftUI 的无边框窗口和贴图、焦点与鼠标手势、中文输入控件、系统另存为面板 | 仅处理 UI 对象和生命周期。保存面板返回目标和本次格式，文件处理交给 Rust |
| Rust macOS 平台层 | 采集授权、屏幕与窗口枚举、热键、捕获与取消、坐标与色彩、绘制成图、剪贴板、编码和原子写入、配置与登录项 | Apple 类型、系统回调、指针和线程限制集中在此层，UI 相关系统调用仍在主线程执行 |
| Rust 共用逻辑 | 选区与命中、对象编辑、撤销重做、参数校验、取色、像素处理、拼接、贴图几何 | 只接收通用数据和接口。保留已有 Windows 行为，新增平台差异放在适配层 |

**一次操作的数据流**

```text
菜单点击 / Rust 注册的全局热键
  → Rust 会话去重与授权检查 → 按显示器并发取单帧 → 全部就绪
  → 主线程显示各屏 SwiftUI 遮罩，只有一个键盘焦点
  → 鼠标、键盘和已提交文字 → Rust 编辑器 → 最新预览及控件状态
  → 复制 / 保存 / 贴图 → Rust 从底图和对象合成 → 目标确认成功后关闭编辑
                                         ↳ 失败或取消保存 → 保持可编辑
```

### 工程组织与编译

两个应用工程平级放在 `apps/`，Rust 库放在 `crates/`。根工作区默认构建 Windows 的 `kiki` 包，脚本仍从仓库根目录运行。各目录的实际进度见[开发交接](PROGRESS.md#mac-status)。

```text
Cargo.toml                   Cargo 工作区与 Release 配置
apps/windows/                Windows 应用包、构建脚本与源码
apps/macos/Kiki.xcodeproj/   应用目标、签名、资源与部署版本
apps/macos/Kiki/             SwiftUI 场景、窗口适配、桥接封装
apps/macos/KikiLogicTests/   无应用宿主的 Swift 单测与混合调用测试
crates/kiki-core/            平台无关的实现和测试，rlib
crates/kiki-macos/           macOS 系统适配和 C 接口，staticlib
```

- [当前 Cargo 配置](../.cargo/config.toml)默认指定 MSVC，[main.rs](../apps/windows/src/main.rs)直接启动 Windows，[build.rs](../apps/windows/build.rs)已有目标系统判断。Mac 的 Debug 和 Release 均使用 `ARCHS=arm64`，Xcode 与 Rust 统一设置 `MACOSX_DEPLOYMENT_TARGET=14.0`。按 [Rust 的 macOS 目标说明](https://doc.rust-lang.org/rustc/platform-support/apple-darwin.html)显式构建 `cargo build -p kiki-macos --target aarch64-apple-darwin --locked`。仅链接 arm64，不生成 Intel 或通用二进制。先沿用 Rust 1.88.0、2024 edition，验证依赖兼容性并提交锁文件。
- Windows 通过 `crate::core` 别名引用 `kiki-core`。Windows 和 Apple 的平台依赖按目标隔离。Mac 验证入口显式测试核心和 Mac 包。
- Rust 采用 [staticlib](https://doc.rust-lang.org/reference/linkage.html#r-link.staticlib) 链接到 App。通过小型 C 头文件和模块映射导入 Swift。候选依赖为 `objc2` 及按需启用的 [ScreenCaptureKit 绑定](https://docs.rs/objc2-screen-capture-kit/latest/objc2_screen_capture_kit/)等框架绑定，用于对象生命周期、协议和回调。先实测 SDK 覆盖、最低 Rust 版本、许可与 Release 增量，再固定版本。优先用系统框架处理颜色、文字和编码。
- Mac 版独立使用 [apps/macos/VERSION](../apps/macos/VERSION)。推送 `macos-vX.Y.Z` 触发 [macOS 工作流](../.github/workflows/release-macos.yml)。Windows 使用 [apps/windows/VERSION](../apps/windows/VERSION) 和独立的 `windows-vX.Y.Z` 标签。Mac 的 [Info.plist](../apps/macos/Settings/Info.plist) 在构建时写入产品版本和独立的内部构建号。

### 现有源码能复用什么

| 入口 | 复用方式与需要补的工作 |
| --- | --- |
| [geometry](../crates/kiki-core/src/geometry.rs)、[selection](../crates/kiki-core/src/selection.rs)、[display](../crates/kiki-core/src/display.rs) | 复用有符号像素矩形、裁剪、八点和整边调整。在进入这些类型前完成 Mac 逐屏坐标映射 |
| [annotation](../crates/kiki-core/src/annotation.rs)、[session](../crates/kiki-core/src/session.rs) | 保留同工具直接编辑、对象层级、历史和会话代次。现有 SessionGate 仅覆盖空闲、捕获、编辑。为 Mac 增加权限、长图、输出及取消的调度状态 |
| [image](../crates/kiki-core/src/image.rs)、[pinned](../crates/kiki-core/src/pinned.rs)、[long_image](../crates/kiki-core/src/long_image.rs) | 复用原图采样、马赛克、圆角、缩放几何、拼接和长图视口。Mac 提供像素所有权、触控板输入与原生输出 |
| [config](../crates/kiki-core/src/config.rs) | 共享截图参数、范围、默认值与恢复逻辑。已有 Hotkey 只含 Ctrl、Alt、Shift，单独定义 Mac 键码、Command 和显示名称。Mac 配置版本独立，不覆盖 Windows 配置 |
| [Windows 编辑器](../apps/windows/src/editor/mod.rs)、[合成](../apps/windows/src/output/composition.rs)、[绘图](../apps/windows/src/graphics/annotation.rs) | 作为行为和测试参考。命中路由、文字草稿、图形绘制与输出编排有相当部分仍在平台目录，需逐项提取纯逻辑或用 Apple API 适配 |

拆分前先建立 Windows 回归基线。特别检查 [rounded_frame](../apps/windows/src/editor/rounded_frame.rs) 对 `pub(crate) arc_pixel_area` 的调用，以及 `can_redo`、`Stitcher::new`、测试夹具的条件编译。把必要的生产接口明确公开，测试支持用开发依赖特性转发。依赖包不会自动继承调用方的 `cfg(test)`。

## 2. Swift 与 Rust 的调用约定

- **生命周期**　Swift 的 `@MainActor` 控制器独占一个不透明引擎句柄。Rust 为每个会话分配单调递增的 ID，快照带修订号。一个串行执行点修改编辑状态，捕获、合成和文件任务只借用不可变快照。重复热键忽略，取消后晚到的帧和输出回调不得关闭新窗口。
- **消息**　接口草案为 `create → start → send → snapshot → cancel/destroy`。命令带固定宽度的动作枚举、会话 ID、坐标空间和显式长度。Swift 字符串以 UTF-8 短借用传入，Rust 在异步使用前复制。禁止跨语言传递 Rust 容器布局或长期保存对象数组下标。
- **图像**　Rust 保留原图。界面只取只读图像引用或变动区域，附格式、宽高、行距、色彩空间、预乘状态和明确的释放函数。显示层最后一次使用后释放，关闭窗口不会让正在绘制的对象悬空。鼠标移动不往返整屏字节，长图只取当前视口和缩略图。
- **并发与错误**　不持锁进入系统或 Swift 回调。Rust 回调投递事件后返回，由主线程消费，合并过期重绘，不丢笔画采样或完成事件。销毁时先停止注册和新任务，异步排空后释放上下文。前后台任务、帧和事件队列有界。所有外部入口拦截 Rust panic，错误码与中文提示区分拒绝、冲突、权限变化、取消、超限和写入失败。主线程不等待磁盘或捕获。
- **验证**　独立调用测试覆盖 ABI 版本、错误长度、无效尺寸、过期回调、取消后重开、显示引用延后释放和退出。记录采集到预览的完整图像副本数量，决定后续是否需要进一步优化。

## 3. 系统交互与风险验证

### 权限、启动与热键

SwiftUI 用 [MenuBarExtra 与 LSUIElement](https://developer.apple.com/documentation/swiftui/menubarextra) 驻留，配合 [Settings](https://developer.apple.com/documentation/swiftui/settings) 和 [SettingsLink](https://developer.apple.com/documentation/swiftui/settingslink)。测试从访达重开、菜单栏空间不足、关闭最后一个窗口和退出清理。登录项默认关闭，Rust 通过 [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice) 调整并回读状态，待批准单独显示。

Rust 在用户主动截图时[预检](https://developer.apple.com/documentation/coregraphics/cgpreflightscreencaptureaccess())并按需[请求](https://developer.apple.com/documentation/coregraphics/cgrequestscreencaptureaccess())屏幕录制权限。按 [ScreenCaptureKit 指引](https://developer.apple.com/documentation/screencapturekit)配置用途说明并对目标 SDK 核对 `NSScreenCaptureUsageDescription`。实际捕获结果也要处理拒绝和撤权。使用稳定的 Bundle ID 与签名测试授权、重开、升级和撤权。摄像头、麦克风、输入监控和辅助功能不列为默认权限。应用不主动上传，日志不记录窗口标题、路径、像素、输入文字或剪贴板内容。

Mac 全局截图键默认为 **Control + 1（⌃1）**，首次启动、恢复默认、菜单栏和操作帮助共用同一配置源。Rust 在主线程封装 HIToolbox `RegisterEventHotKey`，验证独占注册、注销与冲突。先试注册新键，成功后释放旧键，失败保留旧设置及菜单入口。过滤系统保留组合和明显冲突，[Apple 工程师说明](https://developer.apple.com/forums/thread/763878)涉及 Sequoia 对仅含 Shift 或 Option 修饰的限制。不开全局键盘轮询或监听。

在 M0 分别验证 ⌃1 可用、被其他应用占用、已在[系统键盘快捷键](https://support.apple.com/zh-cn/guide/mac-help/mchlp2262/mac)中分配给调度中心切换桌面的场景。检查实际前台响应，不能仅依据注册返回值判断可用。遇到冲突明确提示并保留「开始截图」，不修改系统设置或自动换键。验证用户改键、重启和恢复默认，Windows 继续使用 Ctrl+Alt+A。

### 普通截图、窗口与输入焦点

1. Rust 枚举 [SCShareableContent 并设置过滤器](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)，排除 kiki 自身窗口、菜单残影和指针。先验证过滤结果，特别是已有贴图覆盖目标、桌面图标和全屏场景。窗口吸附只拿可见顶层边界，按前后顺序命中，在冻结桌面上裁切，保留真实遮挡关系。
2. macOS 14 基线用 [SCScreenshotManager](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager) 的过滤器与 `SCStreamConfiguration` 版本单帧接口。并发获取每屏图像，记录时间差，失败则释放部分结果并提示重试。全部就绪后才显示遮罩。无会话时没有持续采集。断屏、锁屏、切换空间等导致坐标失效时安全取消并重新枚举。
3. 每屏一个承载 SwiftUI 的无边框窗口，共用同一份编辑会话。显式允许编辑窗[成为键盘焦点窗口](https://developer.apple.com/documentation/appkit/nswindow/canbecomekey)，同一时刻只有一个输入焦点。跟踪从一块屏开始在另一块屏结束的拖动。验证全屏应用、多个桌面、台前调度、刘海和菜单栏自动隐藏。
4. 行内输入使用 SwiftUI 嵌入 [NSTextView](https://developer.apple.com/documentation/appkit/nstextview)。组合输入优先处理按键，保留选区、候选位置与草稿。编辑旋转文字时暂时水平，提交后恢复角度。用统一字体、换行宽度和行高比对中文、拉丁文、emoji 和多行。输入控件用 UTF-16 范围，Rust 核心按有效字符边界转换。

<a id="pixels"></a>

### Retina 与混合倍率成图

这是 Mac 版最需要提前确认的像素规则。Windows 的物理桌面矩形不能直接套用在以点布局的 Mac 桌面。

| 选区 | 1× 左屏取样 | 2× 右屏取样 | 建议的最终尺寸 |
| --- | --- | --- | --- |
| 只取左屏 100 × 100 pt | 100 × 100 px | 无 | 100 × 100 px |
| 只取右屏 100 × 100 pt | 无 | 200 × 200 px | 200 × 200 px |
| 横跨两屏各 100 × 100 pt | 100 × 100 px | 200 × 200 px | 400 × 200 px，低倍率半边放大 |

混合时优先保证接缝连续、窗口等高和高倍率细节。低倍率放大不增加细节，内存也会上升。若要求各屏像素完全不缩放，同例需要 300 × 200 px 并在较矮一侧留透明区域，跨屏直线可能断开。建议只采用上表策略，避免引入额外设置。

- 按显示器 ID 保存桌面点坐标、来源矩形、[过滤器的点与像素信息](https://developer.apple.com/documentation/screencapturekit/sccontentfilter)、实际帧尺寸、步长和色彩空间。AppKit 与捕获坐标的纵轴只翻转一次。使用[视图坐标转换](https://developer.apple.com/documentation/appkit/nsscreen/backingscalefactor)及实际帧比值，避免把全桌面乘一个倍率。
- 先逐屏求交，用相同边界函数映射相邻边，采用左闭右开矩形。真实间隙透明。拖选时显示当前策略下的成图尺寸。跨倍率调整时，从稳定的桌面位置重算几何，历史与控制点同步映射，线宽、字号和圆角仍用成图 px。验证跨界往返后无累计偏移。取色始终回到光标对应的原始屏幕采样，不取插值后的颜色。
- 以带编号的像素格、跨屏直线、1 px 边框和已知色块校验负坐标、上下排列、竖屏、缩放分辨率及不同主屏。处理宽高、总面积与并发帧预算，保留现有单图分配保护，超限可缩小选区重试。

### 成图、剪贴板与贴图

Rust 将输入按真实行距转为顶向下、紧排的 BGRA8 SDR。目标色域为 sRGB，Display P3 先通过色彩管理转换，HEX/RGB 对应转换后的原图。为 Core Graphics 预乘与核心直通 alpha 建立显式转换。HDR 映射单独验证，无法保证正确颜色时说明并停止该次捕获。

Rust 经 Core Graphics、Core Text 为预览和导出共用几何与文字布局。顺序为裁剪冻结底图、按底图像素化马赛克、合成普通标注、整体裁角。手柄、工具条、光标和候选窗在独立 UI 层。导出基于包含可见文字草稿的临时快照。用同一张图比较实际 PNG、JPEG、粘贴与贴图再次保存，并核对四角透明度。

- **复制**　Rust 后台准备无损图像，主线程发布到 [NSPasteboard](https://developer.apple.com/documentation/appkit/nspasteboard)，先测 PNG 与常用应用粘贴互操作，按需增加兼容表示。复制遵循系统通用剪贴板设置。取色只复制文字并继续截图。
- **保存**　Swift 主线程呈现 [NSSavePanel](https://developer.apple.com/documentation/appkit/nssavepanel)。Rust 用 Image I/O 后台编码，临时文件完成后原子替换，失败保护旧文件和当前编辑。默认 JPEG 清空并隐藏圆角，切回 PNG 从零开始。单次另存 JPEG 将透明部分合成白色，质量 90%，不修改默认格式。
- **贴图**　SwiftUI 由独立浮动 NSPanel 承载，失活仍可见，出现时不抢焦点，点中后响应键盘。只持有已合成图。按所在屏换算 1:1 原图像素显示，跨屏切换时复核比例。关闭后释放，退出关闭全部。多桌面与全屏应用行为以实测为准。

### 长截图先验证滚动方向

风险在于 [Stitcher::accept](../crates/kiki-core/src/long_image.rs) 需要 `down` 参数。当滚轮事件由原应用直接接收时，kiki 未必知道方向，触控板还有惯性和回弹。建议在第一轮技术验证中用带行号的受控页面做回放，先检验能否只根据相邻帧区分新增、已知、回滚和不确定四种状态。方向不确定时只做候选匹配，唯一可信后才修改文档，禁止猜测接缝。若可靠性不足，先提交失败样本评审，不自行增加监听权限。

- 进入即清空对象、草稿和撤销重做，随后校验单屏固定选区。跨屏提示重选，取消或失败不恢复旧内容。保留 Shift 辅助参考框，匹配范围与实际输出范围分开。
- 只在采集阶段开启 [SCStream](https://developer.apple.com/documentation/screencapturekit/scstream)。正文区域让原应用收到真实滚轮与触控板事件，遮罩与侧边控制窗分离。屏幕过滤器排除自身进程，验证框内外同步滚动以及预览不进入成图。只接受完整帧，限制队列和缓冲，丢帧造成缺口时暂停。
- 上限取 32,768 px 高度或 256 MiB 原始像素中先到的一项，另测峰值。目标移动、丢失、排除自身失败或无法可靠对齐时停止追加并保留成功部分。完成或取消都要停流，释放帧、回调和缓冲。完成后进入只可编辑的静态长图，预览分块，完整输出。
- 用 Safari、原生文档、IDE 多图预览与可重现的 Daily 页面检查快速滚动、留白、动态内容、反向滚动和回弹。延续 [Windows 失败样本](validation/long-capture/long-capture-v1.0.3.md)，逐行对照，检查复用拼接器后是否仍会漏段。

<a id="milestones"></a>

## 4. 交付顺序与验收

每一行都是独立可检查的结果。尚未开发的按钮不提前出现。M0 的风险实验可与普通截图开发分开，长截图未达标不阻止普通截图试用。

| 阶段 | 可交付结果 | 放行依据 |
| --- | --- | --- |
| M0 原生能力试验 | 独立的 `kiki.app` 链接 Rust 静态库。Rust 注册 ⌃1、取一帧、取消、释放。另做方向判断实验 | 从访达直接启动，验证授权、拒绝、重开、热键冲突和真图尺寸。保存已知像素夹具与长图方向实验结果 |
| M1 首个可试用版本 | 抽取最小共享核心，菜单栏 → 热键 → 单屏框选 → 箭头 → 撤销 → 复制或 PNG 保存 | 能粘贴进外部应用。核对真实 PNG 尺寸和像素，无浮层。取消保存、写入失败后可以继续编辑。Windows 对照测试通过 |
| M2 普通截图与编辑 | 选窗、全屏、跨屏、四个默认工具、中文输入、旋转与重编、参数和六页设置基础 | 1×、2×、混合屏与负坐标边界通过。浅深界面、按键焦点、输入法候选与成图对照留证 |
| M3 输出与贴图 | JPEG、圆角、批量关闭贴图、显示缩放、配置恢复、登录项 | 多张贴图与桌面切换实测，缩放后复制及保存尺寸不变。PNG 透明、JPEG 白底、取消覆盖、偏好重启验证 |
| M4 可选标注与取色 | 马赛克、连续编号、HEX/RGB 取色及工具显隐 | 马赛克只处理底图，编号删除后重排。Shift 每按一次切格式，连续取色不结束会话。默认关闭，隐藏无空位 |
| M5 手动长截图 | 单屏采集、参考框、静态长图标注及完整输出 | 对照原文逐行检查接缝，验证失败保留、尺寸上限、清空语义、取消重开与资源回落 |
| M6 打包与发布准备 | 内含 `kiki.app` 的签名 DMG、校验值、使用说明、性能报告、已知限制 | 在 macOS 14 和当前系统的 Apple Silicon 设备上用独立账户验收安装、升级、授权、唤起、导出和卸载。外部分发前验证签名、公证与 Gatekeeper |

### 贯穿各阶段的验证

- **构建**　模型按目标自动运行 rustfmt、严格 Clippy、锁定依赖的 Rust 测试、无宿主 Swift 单测、非界面混合调用测试和 Release 构建。共享代码改动按[自动验证 A5](MACOS_DEVELOPMENT_PLAN.md#checks)核对 Windows 基线，缺环境时标记待补。
- **界面与输出**　模型自动验证合成夹具、像素与编码。用户按[亲测清单](validation/macos/README.md)操作和判定实际界面与成图，覆盖可用的外接屏、切换桌面、全屏、权限、输入法、VoiceOver、减少透明度及色彩环境。按用户反馈记录明确范围，可接受文字反馈，截图与原件由用户自愿提供。
- **性能**　先用 Release 建立 Mac 基线。记录芯片、内存、系统、显示器、倍率、色彩与电源状态。冷启动到热键可用、首次及后续触发到可框选各至少 30 个样本，报告 P50、P95、最大值和失败。观察 60 秒空闲 CPU、唤醒、物理内存占用、图形资源以及 100 轮截图和长图退出后的回落。单列长图拼接与编码耗时。Windows 时延目标 500／500／200 ms 供首轮对照，Mac 预算待有实测数据后评审。

<a id="distribution"></a>

### 开发与分发

1. **开发和试用**　M0–M5 直接生成独立的 `kiki.app`。从访达启动，验证无需 Xcode、Rust 工具链或项目目录即可运行。检查可执行文件仅含 arm64、最低部署版本为 14.0，并在 macOS 14 上验证所有较新 API 的降级路径。
2. **正式分发**　按 [Apple 磁盘映像打包指南](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)使用 Developer ID Application、Hardened Runtime 与安全时间戳签署应用。创建只读 `kiki-vX.Y.Z-macos-arm64.dmg`，内含 `kiki.app` 与指向 `/Applications` 的快捷方式，再签署 DMG。按 [Apple 公证流程](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)仅提交最外层 DMG，成功后将票据附到 DMG，验证后计算最终 SHA-256。按用户确认，Actions 未配齐分发凭据时仍发布临时签名的 DMG，发布说明明确标记未经公证和系统拦截风险，见[打包与发布](RELEASING.md)。
3. **安装验收**　挂载正式映像，将应用拖到「应用程序」，推出映像后首次启动。验证 Gatekeeper、权限申请、⌃1 截图及覆盖升级时保留配置。外部提交、公证、发布均另行授权。证书、密钥、用户配置和截图缓存不入库。
4. **后续可选渠道**　评估 [Homebrew Cask](https://docs.brew.sh/Cask-Cookbook) 复用同一版本的 DMG 与校验值，限定 macOS 14 及以上、Apple Silicon。首版不创建或发布 Cask。

## 5. 本次检查范围

基于 Windows 源码提交 `5b53e32`、[功能进度](PROGRESS.md)与现有设计稿。已在本机 Apple Silicon、macOS 27.0.1 用 Swift 6.4、SDK 27.0 编译并运行离线绘图程序，目视核对两种主题的设置、工具顺序、选区和贴图。参考本机 SDK 的 `HIToolbox/CarbonEvents.h` 及上文官方文档。

当前开发目录指向 Command Line Tools，检查时 PATH 中未找到 `cargo` 和 `rustc`。进入 M0 前需确认完整 Xcode、固定 Rust 工具链与 Apple 目标可用。本次未安装工具、运行产品、申请系统权限、构建 Rust 或验证实际捕获。所有 Mac 功能和性能均待实施与实测。
