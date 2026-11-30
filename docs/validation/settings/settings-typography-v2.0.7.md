# v2.0.7 设置文字排版

2026-11-30，基于 `854374d`，按用户对全部设置页面文字靠近边缘的反馈调整。用户明确界面由其人工检查，本轮只执行功能、模块、单元测试和构建打包，不记录实机视觉通过结论。

## 实现

- 六页共用卡片左右留白：客户区宽度至少 790 DIP 时为 32 DIP，较窄时为 24 DIP；上下至少 28 DIP，卡片间隔 20 DIP。页面标题与卡片正文左对齐，侧栏品牌和导航增加边缘留白。
- 分组标题占 44 DIP 布局高度。普通设置行高 44 DIP，参数行高 48 DIP；DirectWrite 根据行矩形垂直居中文字，标签、开关、滑杆和读数使用对应的共同中心线，消除旧的不同偏移。
- 辅助段落由 12 增至 13 DIP，并继续按实际换行高度布局。关于页帮助标题与说明间隔 6 DIP、主题间隔 20 DIP。窄窗口色板放在标签下一行。
- 保留 v2.0.6 的最窄工具条内收规则、展开工具的 42 DIP 行距、动态参数显示、自动保存与所有操作语义。没有新增依赖。

## 自动验证

环境：Windows 11 x64，系统版本 `10.0.26300.0`；Rust 1.88.0、Rust 2024、MSVC x64。测试为 debug 串行运行，含正常桌面权限下的原生窗口、热键和隔离配置用例；交付为无 diagnostics 的普通 Release。逻辑宽度矩阵不是实际显示器 DPI 验收。

| 检查 | 结果 |
| --- | --- |
| `cargo fmt --all -- --check` | 通过 |
| `cargo clippy --workspace --all-targets --all-features --locked -- -D warnings` | 通过；F 盘增量缓存不能硬链接，编译器自动改为复制，保留提示 |
| `cargo test --workspace --locked -- --test-threads=1` | 90 通过、0 失败、7 按既有标记跳过 |
| `cargo test --workspace --all-features --locked -- --test-threads=1` | 90 通过、0 失败、7 按既有标记跳过 |
| 六页布局 | 覆盖 630／660／790／944／1280 DIP，工具全关／默认／全开及展开／收起；标题、正文、说明、读数、分隔线和控件均处于安全内边距内 |
| 文字与控件模块 | DirectWrite 实际行高能容纳于行矩形；标签与控件、滑杆与读数中心一致；窄窗帮助换行后保留段落间隔 |
| 原生设置回归 | 控件定位、滚动、偏好应用／回退、保存失败重试、恢复默认和窗口销毁通过现有测试 |
| 正式构建与打包 | `./scripts/Package-Windows.ps1` 通过，解压后 EXE 与构建 EXE 哈希一致，版本及 ZIP 校验文件匹配 |
| 实机浅深主题、视觉和实际鼠标／键盘操作 | 按用户要求待用户人工检查；未启动交付 EXE、未采集新界面图片 |

专项布局检查曾两次为 4 通过、1 失败，均是 `about_spacing_follows_wrapped_text_height`：先是旧测试假定宽窗两段不同长度的帮助文案等高，实际 `left: 34 / right: 17`；随后原有 660 与 944 DIP 下指定段落必须增高的断言也不成立。最终改用 630 与 944 DIP 比较，验证各段窄窗不矮于宽窗且至少一段换行增高，并核对实际高度和固定主题间隔。未改生产代码规避失败；随后专项 5 项和上述两套完整测试通过。两次失败原始输出保留在工具调用记录中，未另存日志文件。

日志在忽略目录：`artifacts/settings-typography-v2.0.7-default.log`、`artifacts/settings-typography-v2.0.7-all-features.log`、`artifacts/settings-typography-v2.0.7-clippy.log`、`artifacts/settings-typography-v2.0.7-package.log`。本次不涉及捕获／输出资源生命周期或时延路径，未重新采集性能数据，不声明新的性能通过结论。

## 交付与待验

| 产物 | 内容／SHA-256 |
| --- | --- |
| 普通 Release EXE | 1,012,224 字节；文件／产品版本 2.0.7；`ec54d5158779f1ffd692cd5147f345a1690d33bf55a7bb740e91b9b1011aeff7` |
| `dist/kiki-v2.0.7-windows-x64.zip` | `d3efe32fa9facb10f7d5705ee90ee01448edf5fdab2ae1ddc38d9cc5b0de7d5d` |

ZIP 根目录仅包含 `kiki.exe`、`LICENSE.txt`、`README.txt`，解压目录为 `dist/kiki-v2.0.7-windows-x64`。使用方法见包内说明及 [使用指南](../../USAGE.md)，旧版本包保留。

源码分支 `codex/settings-toolbar-inset`，实现提交主题 `fix(settings): improve spacing and text alignment`。本版为待人工复验候选，不合入 main、不新增放行标签、不推送或发布。人工检查建议覆盖六页浅深主题、较窄窗口、工具列表展开／收起、长内容滚动和底部保存状态。多屏、混合 DPI、HDR、长截图等既有遗留仍见[进度页](../../PROGRESS.md)。

## 本地合并与版本标记

2026-11-30，用户要求合并到 main 并添加 Git 版本标签。将包含实现提交 6413ea6 的工作分支快进合入本地 main，并创建附注标签 v2.0.7。此次仅更新交付状态文档，沿用上述源码的构建和测试结果及 ZIP，不重新构建；不将合并要求记为人工界面已通过。未推送远端或发布 Release。
