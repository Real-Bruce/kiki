# kiki

A lightweight, native screenshot and annotation tool for **Windows 11 x64** and **macOS 14+ on Apple Silicon**. Capture a region, mark what matters, and copy, save, or pin the result above other windows.

**English** · [简体中文](README.zh-CN.md)

[Download for Windows](#windows) · [Download for macOS](#macos) · [Screenshots](#screenshots) · [Documentation](docs/README.md) · [Changelog](docs/CHANGELOG.md)

![kiki capture toolbar, with all tools enabled](docs/screenshots/upgrade-v2/toolbar-light.png)

## Windows features

- **Capture:** select a region, a visible window, or the current screen.
- **Annotate:** editable rectangles, arrows, pen strokes, text, mosaic regions, and numbered markers, with undo and redo. Move and rotate text after placing it.
- **Pick colors:** sample the frozen image, switch between HEX and RGB, and copy a color code without leaving the capture.
- **Scrolling capture:** manually scroll a vertical region on one screen, then annotate and export the assembled image.
- **Copy, save, or pin:** copy to the clipboard, save PNG or JPEG, or keep multiple images on top of other windows. Drag and zoom pinned images while preserving their original export size.
- **Make it yours:** choose visible tools, adjust pixel-based annotation sizes and rounded corners, configure the global shortcut, and use light, dark, or system themes.

The application interface is currently in **Simplified Chinese**. Rectangle, arrow, pen, and text tools are enabled by default. Enable mosaic, numbering, scrolling capture, and the color picker in **截图** (Capture settings).

## Get started

Windows and macOS ship independently. [Browse all releases](https://github.com/Real-Bruce/kiki/releases).

### Windows

<!-- release:windows -->
[Download Windows 2.0.10 (.exe)](https://github.com/Real-Bruce/kiki/releases/download/v2.0.10/kiki-v2.0.10-windows-x64-setup.exe) · [Release notes and SHA-256](https://github.com/Real-Bruce/kiki/releases/tag/v2.0.10)
<!-- /release:windows -->

On **Windows 11 x64**, run `kiki-vX.Y.Z-windows-x64-setup.exe` and open kiki from the Start menu. Exit kiki from the tray before upgrading.

### macOS

<!-- release:macos -->
[Download macOS 0.16.3 (.dmg)](https://github.com/Real-Bruce/kiki/releases/download/macos-v0.16.3/kiki-v0.16.3-macos-arm64.dmg) · [Release notes and SHA-256](https://github.com/Real-Bruce/kiki/releases/tag/macos-v0.16.3)

This build has an ad hoc signature and has not been notarized by Apple. macOS may block it from opening.
<!-- /release:macos -->

On **macOS 14+ with Apple Silicon**, open the DMG, drag kiki to Applications and eject the disk image. Press **Control+1** to capture. Scrolling capture is still in development on Mac.

### Windows shortcuts

1. Press **Ctrl+Alt+A** or choose **开始截图** (Start capture) from the tray menu. The global shortcut is configurable.
2. Drag to select a region, or click a highlighted window. Add annotations using the toolbar.
3. Press **Enter** to copy, **Ctrl+S** to save, or **Ctrl+P** to pin. **Esc** cancels the active operation, then the capture when no operation is active.

While entering text, **Enter** inserts a new line and **Ctrl+Enter** finishes editing. Use **Ctrl+Z / Ctrl+Y** for undo / redo outside text editing.

For a pinned image, drag to move, use the wheel to zoom, press **Ctrl+0** to restore its original scale, or **Esc** to close it. Copying and pinning do not automatically save files. Closing Settings leaves kiki in the tray; use the tray menu to exit.

Settings are stored in `%LOCALAPPDATA%\kiki`, independently of the installation folder. See the [usage guide (中文)](docs/USAGE.md) for editing controls and output behavior.

Scrolling capture is limited to one screen and manual vertical scrolling. Entering it discards the current annotations, text draft, and undo/redo history, including if capture fails or is canceled. A known stitching issue remains on the Codex in-app browser Daily page. HDR-to-SDR conversion is unfinished; real multi-monitor and mixed-DPI validation remains incomplete. See [current limitations and validation status (中文)](docs/PROGRESS.md).

## Screenshots

### General

Manage startup behavior and open the settings folder.

![General settings](docs/screenshots/settings-refinement-v2.0.1/general-light.jpg)

### Shortcuts

Customize the capture hotkey and find shortcuts for pinned images.

![Shortcut settings](docs/screenshots/settings-refinement-v2.0.1/shortcuts-light.jpg)

### Capture

Choose toolbar tools and adjust default annotation styles.

![Capture settings: sliders for annotation defaults and corner radius](docs/screenshots/corner-balanced-v2.0.4/corners-light.png)

### Pinned images

Keep captures above other windows, move and zoom them, or close them all at once.

![Pinned image settings](docs/screenshots/settings-refinement-v2.0.1/pinned-light.jpg)

### Appearance

Follow the system theme or choose light or dark mode.

![Appearance settings](docs/screenshots/settings-refinement-v2.0.1/appearance-light.jpg)

## Development

The [Windows app](apps/windows) is the default Cargo workspace member. The [macOS app](apps/macos) has its own [build and test scripts](docs/MACOS_DEVELOPMENT_PLAN.md#checks). Both apps use [kiki-core](crates/kiki-core). Run the Windows commands below from the repository root.

Build on Windows 11 x64 with MSVC Build Tools, the Windows SDK, and PowerShell 7. Packaging requires NSIS 3.13. The repository pins **Rust 1.88.0**, uses **Rust 2024**, and commits `Cargo.lock`. The native UI uses Win32, Direct2D, and DirectWrite; image encoding uses WIC.

```powershell
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
cargo test --workspace --locked -- --test-threads=1
cargo test --workspace --all-features --locked -- --test-threads=1
cargo build --release --locked
./scripts/Package-Windows.ps1
```

The executable is written to `target/x86_64-pc-windows-msvc/release/kiki.exe`. Both installers and their SHA-256 checksums go to `dist/`. Windows reads [apps/windows/VERSION](apps/windows/VERSION) and macOS reads [apps/macos/VERSION](apps/macos/VERSION).

Design, implementation, and validation guides are organized [by module](docs/modules/README.md). See [development and diagnostics](docs/DEVELOPMENT.md), [packaging and releases](docs/RELEASING.md), and [AGENTS.md](AGENTS.md) before contributing. Engineering documents are maintained in Simplified Chinese. When reporting a bug, include your Windows version, display resolution and scaling, reproduction steps, and expected behavior.

## Licenses

This project is licensed under the [MIT License](LICENSE).

Third-party components retain their respective licenses. Their license texts are included with the installed apps. See [third-party licenses](docs/THIRD_PARTY_LICENSES.md).
