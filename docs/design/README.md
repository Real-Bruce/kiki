# kiki 设计索引

**macOS**　[SwiftUI 浅深色设计与交互](macos/README.md) · [开发计划](../MACOS_DEVELOPMENT_PLAN.md) · [实机验证进度](../PROGRESS.md#mac-status)

**Windows**　已选定 B 版分组排版、暖灰松绿主题与 A 版圆角细线图标。具体布局和交互见[视觉规范](../DESIGN_SPEC.md)与[整体升级方案](redesign/UPGRADE_PLAN.md)。[布局定稿](redesign/b-current-theme.png) · [图标定稿](redesign/capture-icon-a-pixels-chevrons.png)

## Windows 功能与设计

| 功能 | 视觉基线 / 草图编号 | 开发与验证 |
| --- | --- | --- |
| 普通截图与工具条 | [01](01-capture.png)、[02](02-toolbars.png)；S01、S09 | [模块说明](../modules/capture.md) |
| 标注与参数 | [02](02-toolbars.png)；S01、S02、S04、S05 | [模块说明](../modules/annotation.md) |
| 取色 | S06 | [模块说明](../modules/color-picker.md) |
| 长截图 | S07、S08 | [模块说明](../modules/long-capture.md) |
| 输出与圆角 | S03 | [模块说明](../modules/output.md) |
| 置顶贴图 | [04](04-pinned.png) | [模块说明](../modules/pinned.md) |
| 设置与运行入口 | [05](05-settings-layout.png)；S03 | [模块说明](../modules/settings.md) |
| 视觉资源 | 01、02、04、05；S01–S09 | [模块说明](../modules/visuals.md) |

S01–S09 的浅色/深色 PNG 与 SVG 统一见 [草图索引](next/README.md)。设计图保留原始评审版本，当前真实界面见 [截图图库](../screenshots/README.md)。

## 历史视觉基线

以下四张图保留原始评审版本。图中的旧名称 iCapture、示例桌面和下拉箭头仅供追溯。当前布局、主题和图标以定稿为准。

| 文件 | 内容 |
| --- | --- |
| 01-capture.png | 冻结选区、尺寸、标注、下方工具条与参数条 |
| 02-toolbars.png | 浅色箭头工具、深色文字工具、参数与悬停提示 |
| 04-pinned.png | 多张置顶图片、悬停控件、菜单与缩放提示 |
| 05-settings-layout.png | 新版设置页：无卡片外框、模块分割线、浅深主题预览 |

原始评审图由 image_gen 生成。01、02、04 形成于 2026-11-06，05 的设置布局于 2026-11-09 确认。
