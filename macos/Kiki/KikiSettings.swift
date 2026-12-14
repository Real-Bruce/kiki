import AppKit
import Carbon.HIToolbox
import SwiftUI

struct KikiSettings: View {
    @ObservedObject var state: CaptureState

    var body: some View {
        TabView {
            Form {
                Section("截图入口") {
                    LabeledContent("全局快捷键", value: state.shortcut.displayName)
                    Label("也可从菜单栏的猫爪图标开始截图。", systemImage: "pawprint")
                }
                Section("屏幕录制") {
                    LabeledContent("权限状态", value: state.permissionGranted ? "已允许" : "未允许")
                    Text(state.statusMessage ?? "kiki 仅在截图时读取屏幕，不采集声音。")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("打开系统设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        Button("重新检查") { state.refreshPermission() }
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("通用", systemImage: "gearshape") }

            Form {
                Section("截图快捷键") {
                    LabeledContent("当前快捷键", value: state.shortcut.displayName)
                    ShortcutRecorder { candidate in
                        state.changeShortcut(candidate, handler: KikiDelegate.handleHotkey)
                    }
                    Text("按住 Control、Option 或 Command，再按一个键。按 Esc 取消录入。")
                        .foregroundStyle(.secondary)
                    if let error = state.shortcutError {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                    }
                    Button("恢复默认快捷键") {
                        state.changeShortcut(.standard, handler: KikiDelegate.handleHotkey)
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("快捷键", systemImage: "keyboard") }
        }
        .padding(12)
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let onRecord: (CaptureShortcut) -> Void

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton(title: "录入快捷键…", target: nil, action: nil)
        button.bezelStyle = .rounded
        button.target = button
        button.action = #selector(RecorderButton.start)
        button.onRecord = onRecord
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) { button.onRecord = onRecord }
}

private final class RecorderButton: NSButton {
    var onRecord: ((CaptureShortcut) -> Void)?
    private var recording = false
    override var acceptsFirstResponder: Bool { true }

    @objc func start() {
        guard window?.makeFirstResponder(self) == true else { return }
        recording = true
        title = "请按下快捷键"
    }

    override func resignFirstResponder() -> Bool {
        finish()
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if recording, window?.firstResponder === self { return record(event) }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !recording || !record(event) { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { finish() }

    private func finish() {
        recording = false
        title = "录入快捷键…"
    }

    private func record(_ event: NSEvent) -> Bool {
        if event.keyCode == kVK_Escape { finish(); return true }
        if event.isARepeat { return true }
        var modifiers: UInt32 = 0
        if event.modifierFlags.contains(.control) { modifiers |= UInt32(controlKey) }
        if event.modifierFlags.contains(.option) { modifiers |= UInt32(optionKey) }
        if event.modifierFlags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if event.modifierFlags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        onRecord?(CaptureShortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers))
        finish()
        return true
    }
}

extension CaptureShortcut {
    var displayName: String {
        let symbols: [(UInt32, String)] = [(UInt32(controlKey), "⌃"), (UInt32(optionKey), "⌥"),
                                          (UInt32(shiftKey), "⇧"), (UInt32(cmdKey), "⌘")]
        let prefix = symbols.compactMap { modifiers & $0.0 == 0 ? nil : $0.1 }.joined()
        return prefix + keyName
    }

    private var keyName: String {
        let names: [UInt32: String] = [36: "↩", 48: "⇥", 49: "空格", 51: "⌫", 123: "←",
                                      124: "→", 125: "↓", 126: "↑"]
        if let name = names[keyCode] { return name }
        if let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let rawData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(rawData).takeUnretainedValue()
            if let bytes = CFDataGetBytePtr(data) {
                return translatedName(bytes) ?? "键 \(keyCode)"
            }
        }
        return "键 \(keyCode)"
    }

    private func translatedName(_ bytes: UnsafePointer<UInt8>) -> String? {
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let result = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                                   UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                   &deadKeyState, characters.count, &length, &characters)
        guard result == noErr, length > 0 else { return nil }
        let name = String(decoding: characters.prefix(length), as: UTF16.self)
        guard name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return name.uppercased()
    }
}
