# M1.1 · 共享核心迁移

2026-12-14。将九个模块移入 `crates/kiki-core`，Windows 保留 `crate::core` 路径。圆角覆盖计算作为共享接口供 Windows 预览调用。Windows 测试通过开发依赖启用 `test-support`，诊断构建转发 `diagnostics`。常规依赖无需测试特性。提交主题为 `refactor(core): extract the shared Rust library`。

- Rust 1.88.0 在 `aarch64-apple-darwin` 下默认和全特性各跑完 49 项既有核心测试。与 M0 的源码基线相比，去除旧模块前缀后测试名称逐项一致。标注命中、拼接逐像素断言、配置迁移、颜色、坐标、圆角和会话回归通过。共享库及 Mac 包的默认与全特性严格 Clippy 通过。
- `cargo check --workspace --all-targets --target x86_64-pc-windows-msvc --locked` 和全特性版本均退出 0。Mac 主机缺 Windows 资源编译器，使用 `RC=/usr/bin/true` 跳过资源生成来执行 Rust 类型检查。这覆盖 `kiki` 二进制及其 Windows 单测的类型和依赖。原生资源编译、最终链接、运行和 Windows 测试仍需 Windows 运行器。
- 此次迁移未创建试用包。M1.2 开始复用共享选区模型，U1 随完整工作流交付。
