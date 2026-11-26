# v2.0.5 工具开关缩进

2026-11-26，基于本地 main `afda423`，按用户附件要求将「设置 → 截图 → 工具条」展开后的八个工具行向内收。用户明确真机验证由自己处理，本次仅自动检查和打包，未启动新应用、操作在运实例或采集新实拍。

## 实现范围

- 八个工具行相对工具条预览控件左右各内收 24 DIP；图标、名称、开关及整行悬停／焦点反馈共同内收，形成工具条下属选项的层次。
- Native 控件布局与命中使用同一矩形。保留 36 DIP 命中高度、42 DIP 行距，以及既有展开、键盘激活和配置保存逻辑。
- 版本递增为 2.0.5 候选。其他设置与截图输出路径未修改。

## 实际检查

| 项目 | 结果 |
| --- | --- |
| `cargo fmt --all -- --check` | 通过 |
| `cargo clippy --workspace --all-targets --all-features --locked -- -D warnings` | 通过；F 盘增量缓存仍提示硬链接不支持，改用复制 |
| 默认串行测试（正常桌面权限） | 90 通过、0 失败、7 按现有标记跳过 |
| 全特性串行测试（正常桌面权限） | 90 通过、0 失败、7 按现有标记跳过 |
| 布局检查 | 沿用六页布局和原生设置回归；更新既有截图页回归，检查 630／944 DIP 下八个工具行均位于预览的水平范围之内，并保留纵向间隔及后续内容位移 |
| 正式 Release 构建与 ZIP 解压 | 通过，EXE 版本与 VERSION 一致，解压 EXE 与构建产物哈希一致，ZIP 校验文件匹配 |
| 真机浅深主题、点击及键盘操作 | 按用户要求待用户复验；不将历史截图记为本版本已验 |

首次沙箱默认套件为 86 通过、4 失败、7 跳过：热键测试无法取得可用注册，启动与设置测试遇到 `0x80070005` 拒绝访问，恢复默认测试的偏好初始化未激活。该次失败输出保留在 `artifacts/toolbar-inset-v2.0.5-default.log`。随后用正常桌面权限执行两套完整测试，均通过，日志分别为 `artifacts/toolbar-inset-v2.0.5-default-desktop.log` 和 `artifacts/toolbar-inset-v2.0.5-all-features-desktop.log`；未修改测试规避失败。

## 交付

| 产物 | 内容／SHA-256 |
| --- | --- |
| 普通 Release EXE | 1,011,200 字节；文件／产品版本 2.0.5；`1d35657442a457cccd22816add4fd91fdfca2081f846437865a0a681b0949345` |
| `dist/kiki-v2.0.5-windows-x64.zip` | `08ec611c796e34973840093dfec049a0ebae459aa8bf64c5e685fc6855a77fce` |

ZIP 根目录仅含 `kiki.exe`、`LICENSE.txt`、`README.txt`，已解压至 `dist/kiki-v2.0.5-windows-x64`，未启动。构建产物和日志不入库，未覆盖旧版包。

源码分支 `codex/settings-toolbar-inset`，实现提交主题为 `fix(settings): inset expanded toolbar tool switches`。本轮不合并 main、不创建完成标签、不推送或发布；待用户真机反馈后处理放行。多屏、混合 DPI、HDR、长截图等既有缺项继续见[进度页](../../PROGRESS.md)，本次未采集性能数据。
