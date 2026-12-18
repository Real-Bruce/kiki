# 应用图标

- 来源为用户于 2026-11-06 提供的 `iCapture-icons.zip` 中的 `iCapture-icons/iCapture.ico`。原版 SHA-256 为 `E5AC712D38BB829F79CA60A37CD2B69E8DB8E8CD11422A9C2A89BFB9F8149FED`。
- 应用图标采用用户确认的松绿底色 #365F56 和暖白猫爪 #FAF9F6；从原图高分辨率版本重着色并缩放，保留透明边缘和过渡色。
- 内含 16、20、24、32、40、48、64、128、256 px 九种尺寸。
- 当前 SHA-256 为 `2E98E6E042DD597BD6706B09C96C8C26AA6849DDE6C225DA0088376912DCF67E`。
- Windows 使用 ICO。macOS 的[应用图标](../apps/macos/Settings/Kiki.icns)由同源 ICO 的 256 px 图层生成，菜单栏使用原生单色猫爪符号。

[Windows 构建脚本](../apps/windows/build.rs)从仓库根目录调用 Windows SDK 资源编译器，编译 `resources/app.rc` 并将结果链接到 EXE。优先使用 `RC` 指定路径，其次 PATH、Windows SDK 环境变量和标准安装目录。非标准 SDK 安装可设置 `RC` 为 `rc.exe` 的完整路径。

平台图标模块从 EXE 资源加载系统尺寸图标，供托盘和窗口类使用。共享图标由 Windows 管理，不调用 `DestroyIcon`。分发程序无需携带外部 ICO。

仓库内图标为 `resources/icons/kiki.ico`。

## 设置导航

2026-11-25 用户提供 `keyboard-outline.svg` 用于快捷键导航，[参考原件](design/redesign/keyboard-outline-reference.svg)按字节保留，SHA-256 为 `a2095ea44711c4c220dfa3326a66c87078b0558f90514b8006f3fc21ebe3caef`。原件只作设计参考，不随应用加载或分发。原生实现保留两排各五个按键和空格键，轮廓转为共享 A 版 1.65 DIP 圆端描边；截图导航为两条相交的裁切线。两者跟随主题前景／选中色，未引入图标字体或 SVG 运行依赖。
