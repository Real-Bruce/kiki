# 按模块归档的验证记录

**macOS 版**　[模型自动验证要求](../MACOS_DEVELOPMENT_PLAN.md#checks) · [用户亲测清单与报告格式](macos/README.md)。下方为 Windows 版记录。

以下报告保留原测试版本、环境、失败样本和复测结论。报告日期不代表当前源码再次通过；当前放行与缺项见 [PROGRESS.md](../PROGRESS.md)。[验收计划](../ACCEPTANCE_PLAN.md)定义用例，[模板](FEATURE_ACCEPTANCE_TEMPLATE.md)用于新报告。

当前本地版本检查见 [v2.0.7 设置文字排版](settings/settings-typography-v2.0.7.md)（按用户要求合入 main 并标记版本，界面由用户人工检查），前次最窄工具条包含关系见 [v2.0.6](settings/toolbar-contained-v2.0.6.md)，前次缩进见 [v2.0.5](settings/toolbar-inset-v2.0.5.md)。最近本地放行检查及用户验收见 [v2.0.4 圆角比例与背景](settings/corner-balanced-v2.0.4.md)，前次实拍与滑杆修复见 [v2.0.3](settings/slider-corner-v2.0.3.md)，此前截图页记录见 [v2.0.2](settings/capture-refinement-v2.0.2.md)，导航及通用页记录见 [v2.0.1](settings/settings-refinement-v2.0.1.md)，整体升级记录见 [v2.0.0](settings/ui-upgrade-v2.0.0.md)。上一放行版本见 [v1.0.24 长截图实时遮罩](long-capture/long-capture-v1.0.24.md)。旧设置页通过样张可从对应报告中的 Git 历史链接查看，失败对照图保留在报告旁。

最近工程验证见[分平台标签与独立发布](engineering/independent-releases-2026-12-18.md)、[分平台版本](engineering/platform-versions-2026-12-18.md)、[双平台安装包与发布工作流](engineering/installers-2026-12-18.md)、[Windows 源码目录整理](engineering/windows-layout-2026-12-18.md)和[双平台应用工程目录迁移](engineering/apps-layout.md)。

## 普通截图与工具条

[设计与开发入口](../modules/capture.md)

- [F01-v0.3.0.md](capture/F01-v0.3.0.md)
- [F07-v0.8.0.md](capture/F07-v0.8.0.md)
- [F07-v0.8.1.md](capture/F07-v0.8.1.md)
- [F12-v1.0.2.md](capture/F12-v1.0.2.md)
- [P2.md](capture/P2.md)
- [P3.md](capture/P3.md)
- [UI_POLISH.md](capture/UI_POLISH.md)

## 标注与参数

[设计与开发入口](../modules/annotation.md)

- [F02-v0.4.0.md](annotation/F02-v0.4.0.md)
- [F03-v0.5.0.md](annotation/F03-v0.5.0.md)
- [F08-v0.9.0.md](annotation/F08-v0.9.0.md)
- [F09-v0.10.0.md](annotation/F09-v0.10.0.md)
- [P4.md](annotation/P4.md)
- [P4_COMPOSITION.md](annotation/P4_COMPOSITION.md)
- [P4_TEXT.md](annotation/P4_TEXT.md)

## 取色

[设计与开发入口](../modules/color-picker.md)

- [F10-v0.11.0.md](color-picker/F10-v0.11.0.md)

## 长截图

[设计与开发入口](../modules/long-capture.md)

- [F11-v1.0.0.md](long-capture/F11-v1.0.0.md)
- [long-capture-v1.0.3.md](long-capture/long-capture-v1.0.3.md)
- [long-capture-v1.0.4.md](long-capture/long-capture-v1.0.4.md)
- [README 图片区接缝排查与离线重放](long-capture/readme-seam-investigation.md)
- [v1.0.22 长截图候选验证](long-capture/long-capture-v1.0.22.md)
- [多图 README 暂停位置、窗口捕获与独立窗格对照](long-capture/multi-image-v1.0.22.md)
- [v1.0.23 长截图参考框验证](long-capture/long-capture-v1.0.23.md)
- [v1.0.24 长截图实时遮罩验证](long-capture/long-capture-v1.0.24.md)

## 输出与圆角

[设计与开发入口](../modules/output.md)

- [F04-v0.6.0.md](output/F04-v0.6.0.md)
- [F05-v0.7.0.md](output/F05-v0.7.0.md)
- [P5.md](output/P5.md)
- [P5_COMPLETION.md](output/P5_COMPLETION.md)

## 置顶贴图

[设计与开发入口](../modules/pinned.md)

- [P5_PINNED.md](pinned/P5_PINNED.md)
- [v1.0.11 贴图菜单与悬停工具条](pinned/pinned-ui-v1.0.11.md)

## 设置与运行入口

[设计与开发入口](../modules/settings.md)

- [F06-v0.7.1.md](settings/F06-v0.7.1.md)
- [P6.md](settings/P6.md)
- [settings-flicker-v1.0.7.md](settings/settings-flicker-v1.0.7.md)
- [settings-layout-v1.0.5.md](settings/settings-layout-v1.0.5.md)
- [settings-scroll-v1.0.6.md](settings/settings-scroll-v1.0.6.md)
- [settings-slider-v1.0.8.md](settings/settings-slider-v1.0.8.md)
- [settings-usability-v1.0.9.md](settings/settings-usability-v1.0.9.md)
- [v1.0.13 设置页截图残影](settings/settings-capture-v1.0.13.md)
- [v1.0.14 截图设置滑杆与只读像素值](settings/settings-sliders-v1.0.14.md)
- [v1.0.15 关于页与设置文件入口](settings/settings-about-v1.0.15.md)
- [v1.0.16 关于页帮助间距](settings/settings-about-spacing-v1.0.16.md)
- [v1.0.18 截图设置分组](settings/settings-capture-sections-v1.0.18.md)
- [v1.0.19 截图设置排版](settings/settings-capture-layout-v1.0.19.md)
- [v1.0.20 按工具显示尺寸](settings/settings-capture-tool-parameters-v1.0.20.md)
- [v1.0.21 马赛克颗粒大小](settings/settings-mosaic-parameter-v1.0.21.md)

## 工程、性能与交付

[设计与开发入口](../modules/engineering.md)

- [DOCS_REFRESH.md](engineering/DOCS_REFRESH.md)
- [FEATURE_BASELINE.md](engineering/FEATURE_BASELINE.md)
- [ICONS.md](engineering/ICONS.md)
- [P1.md](engineering/P1.md)
- [P7.md](engineering/P7.md)
- [P8.md](engineering/P8.md)
- [STARTUP.md](engineering/STARTUP.md)
- [docs-organization-2026-11-13.md](engineering/docs-organization-2026-11-13.md)
- [open-source-audit-2026-11-13.md](engineering/open-source-audit-2026-11-13.md)
- [v1.0.17 便携包许可合并](engineering/package-v1.0.17.md)
- [release-v1.0.10.md](engineering/release-v1.0.10.md)

## 维护约定

新报告放入相应模块，同版截图放在报告旁的同名子目录。跨模块报告保留单份原件并交叉链接。原始日志与含个人内容的截图留在忽略的 artifacts 中，不将未入库路径改写成公开证据。历史公开图片保留原始字节。
