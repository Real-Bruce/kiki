import Carbon.HIToolbox
import SwiftUI

@MainActor
final class CaptureState: ObservableObject {
    @Published private(set) var shortcut = CaptureShortcut.standard
    @Published private(set) var shortcutRegistered = false
    @Published private(set) var shortcutError: String?
    @Published private(set) var permissionGranted = false
    @Published private(set) var statusMessage: String?

    private let engine: EngineClient?
    private var session: UInt64?
    private var starting = false
    private var requestedPermission = false

    init(engine: EngineClient?) { self.engine = engine }

    func prepare(handler: @escaping @convention(c) () -> Void) {
        if let engine { shortcut = engine.loadShortcut() }
        changeShortcut(shortcut, handler: handler)
        refreshPermission()
    }

    func changeShortcut(_ candidate: CaptureShortcut, handler: @escaping @convention(c) () -> Void) {
        guard let engine else {
            shortcutError = "无法初始化截图服务。"
            return
        }
        do {
            try engine.setShortcut(candidate, handler: handler)
            shortcutRegistered = true
            shortcut = candidate
            shortcutError = nil
        } catch EngineFailure.shortcutUnavailable {
            let recovery = shortcutRegistered ? "原快捷键仍然有效。" : "仍可从菜单栏开始截图。"
            if CaptureShortcut.controlFunctionKeys.contains(candidate) {
                shortcutError = "\(candidate.displayName) 无法注册。请检查「系统设置 → 键盘 → 键盘快捷键」中的冲突后重试。\(recovery)"
            } else {
                shortcutError = "此快捷键已被占用或系统不接受该组合。\(recovery)"
            }
        } catch {
            shortcutError = "请选择包含 Control、Option 或 Command 的快捷键。"
        }
    }

    func refreshPermission() {
        permissionGranted = engine?.hasPermission() ?? false
        if permissionGranted { statusMessage = nil }
    }

    func begin() throws -> UInt64 {
        guard !starting, session == nil else { throw EngineFailure.busy }
        guard let engine else { throw EngineFailure.failed }
        starting = true
        defer { starting = false }
        statusMessage = nil
        refreshPermission()
        if !permissionGranted, !requestedPermission {
            requestedPermission = true
            permissionGranted = engine.requestPermission()
        }
        guard permissionGranted else { throw EngineFailure.noPermission }
        let id = try engine.beginCapture()
        session = id
        return id
    }

    func takeDesktop(for id: UInt64) throws -> [CaptureFrame]? {
        guard id == session, let engine else { throw EngineFailure.stale }
        return try engine.takeDesktop(session: id)
    }

    func editorClient(for id: UInt64) throws -> RustEngineClient {
        guard id == session, let engine = engine as? RustEngineClient else { throw EngineFailure.stale }
        return engine
    }

    func cancel() {
        if let session { engine?.cancel(session: session) }
        session = nil
    }

    func report(_ error: Error) {
        if error as? EngineFailure == .noPermission {
            permissionGranted = false
            statusMessage = "需要屏幕录制权限才能截图。kiki 仅在截图时读取屏幕，不采集声音。授权后如有系统提示，请退出并重新打开 kiki。"
        } else if error as? EngineFailure == .tooLarge {
            statusMessage = "显示器的截图总尺寸超过上限。"
        } else if error as? EngineFailure == .unsupportedCaptureColor {
            statusMessage = "无法将本次画面可靠转换为 SDR。若显示器已开启 HDR，请关闭后重试。"
        } else {
            statusMessage = "未能取得屏幕画面，请重新开始截图。"
        }
    }

    func shutDown() {
        cancel()
        engine?.close()
    }
}

extension CaptureShortcut {
    // Carbon virtual key codes are not consecutive and do not translate to printable characters.
    private static let functionCodes = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
        kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12
    ].map { UInt32($0) }

    static let controlFunctionKeys = functionCodes.map { Self(keyCode: $0, modifiers: UInt32(controlKey)) }

    static func recorded(code: UInt16, flags: NSEvent.ModifierFlags) -> Self {
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        return Self(keyCode: UInt32(code), modifiers: modifiers)
    }

    var displayName: String {
        let symbols: [(UInt32, String)] = [(UInt32(controlKey), "⌃"), (UInt32(optionKey), "⌥"),
                                          (UInt32(shiftKey), "⇧"), (UInt32(cmdKey), "⌘")]
        let prefix = symbols.compactMap { modifiers & $0.0 == 0 ? nil : $0.1 }.joined()
        return prefix + keyName
    }

    private var keyName: String {
        if let index = Self.functionCodes.firstIndex(of: keyCode) { return "F\(index + 1)" }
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
