# 工程、性能与交付

[模块索引](README.md) · [当前进度](../PROGRESS.md) · [使用说明](../USAGE.md)

Rust 2024 / Rust 1.88.0 / Windows MSVC x64。核心接收通用数据，Win32/COM/GPU 及 unsafe 限于平台层。两端独立维护版本，发布 Windows x64 安装程序和 macOS arm64 DMG。构建、诊断及性能结果分别记录。

## 设计与行为

两端共用 [kiki-core](../../crates/kiki-core)。macOS 应用通过 [kiki-macos](../../crates/kiki-macos) 调用 Rust，详见[技术方案](../MACOS_PLAN.md)。

实施计划 B 节定义模块、资源与线程边界；产品规格第 10 节定义性能目标；验收计划 common 组定义测量与放行口径。

[产品规格](../PRODUCT_SPEC.md) · [视觉规范](../DESIGN_SPEC.md) · [功能方案](../FEATURE_PLAN.md)

## 开发入口

| 源码 | 职责 |
| --- | --- |
| [Cargo.toml](../../Cargo.toml) | 工作区成员、默认包和 Release 配置 |
| [apps/windows/Cargo.toml](../../apps/windows/Cargo.toml) | Windows 依赖与诊断特性 |
| [apps/macos/Kiki.xcodeproj](../../apps/macos/Kiki.xcodeproj) | macOS 应用及无宿主测试 |
| [scripts/macos/verify.sh](../../scripts/macos/verify.sh) | macOS 测试、构建和签名验证 |
| [rust-toolchain.toml](../../rust-toolchain.toml) | 已验证工具链 |
| [apps/windows/build.rs](../../apps/windows/build.rs) | Windows 构建元数据与资源编译 |
| [apps/windows/VERSION](../../apps/windows/VERSION) | Windows 应用和安装程序版本 |
| [apps/macos/VERSION](../../apps/macos/VERSION) | macOS 应用和 DMG 版本 |
| [apps/windows/src/diagnostics/mod.rs](../../apps/windows/src/diagnostics/mod.rs) | 显式诊断入口 |
| [apps/windows/src/diagnostics/performance.rs](../../apps/windows/src/diagnostics/performance.rs) | 性能采样 |
| [scripts/Package-Windows.ps1](../../scripts/Package-Windows.ps1) | Windows 安装程序与校验值 |
| [scripts/macos/package-dmg.sh](../../scripts/macos/package-dmg.sh) | macOS 磁盘映像与校验值 |
| [release-windows.yml](../../.github/workflows/release-windows.yml) | 按 `windows-vX.Y.Z` 打包、测试和发布 EXE |
| [release-macos.yml](../../.github/workflows/release-macos.yml) | 按 `macos-vX.Y.Z` 签名、打包和发布 DMG |
| [标签检查](../../scripts/release-version.sh) · [发布脚本](../../scripts/publish-release.sh) | 核对平台、版本、main 提交历史与安装包校验值，发布对应平台的 Release |
| [scripts/Measure-Performance.ps1](../../scripts/Measure-Performance.ps1) | 性能测量 |
| [scripts/Measure-Startup.ps1](../../scripts/Measure-Startup.ps1) | 启动时延 |
| [scripts/Measure-Idle.ps1](../../scripts/Measure-Idle.ps1) | 闲置采样 |

共用构建、原生诊断和资源约束见 [开发说明](../DEVELOPMENT.md)。

## 验证与记录

命令见开发说明；本地原生集成测试可能受热键、桌面权限和沙箱影响，记录原始失败。性能注明 Release/diagnostics、机器、显示器、样本与计时边界，不清空工作集。文档整理不重建安装包、不提高应用版本、不代替实机验收。

[COMMON 用例](../ACCEPTANCE_PLAN.md#common)

- [DOCS_REFRESH.md](../validation/engineering/DOCS_REFRESH.md)
- [分平台标签与独立发布](../validation/engineering/independent-releases-2026-12-18.md)
- [双平台安装包与发布工作流](../validation/engineering/installers-2026-12-18.md)
- [Windows 源码目录整理](../validation/engineering/windows-layout-2026-12-18.md)
- [双平台应用工程目录迁移](../validation/engineering/apps-layout.md)
- [FEATURE_BASELINE.md](../validation/engineering/FEATURE_BASELINE.md)
- [ICONS.md](../validation/engineering/ICONS.md)
- [P1.md](../validation/engineering/P1.md)
- [P7.md](../validation/engineering/P7.md)
- [P8.md](../validation/engineering/P8.md)
- [STARTUP.md](../validation/engineering/STARTUP.md)
- [docs-organization-2026-11-13.md](../validation/engineering/docs-organization-2026-11-13.md)
- [open-source-audit-2026-11-13.md](../validation/engineering/open-source-audit-2026-11-13.md)
- [release-v1.0.10.md](../validation/engineering/release-v1.0.10.md)

报告只代表各自记录的版本和环境，当前放行及缺项见 [PROGRESS.md](../PROGRESS.md)。

## 真实界面

本次附件未包含本模块独立操作或输出样张。历史证据见以上报告；不以设计稿替代实拍。[当前图库](../screenshots/README.md)

交付流程见 [打包与发布](../RELEASING.md)，依赖原文来源见 [第三方许可](../THIRD_PARTY_LICENSES.md)。

相关模块：[普通截图与工具条](capture.md) · [长截图](long-capture.md) · [输出与圆角](output.md)
