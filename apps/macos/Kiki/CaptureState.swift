import SwiftUI

@MainActor
final class CaptureState: ObservableObject {
    @Published private(set) var shortcut = CaptureShortcut.standard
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
            shortcut = candidate
            shortcutError = nil
        } catch EngineFailure.shortcutUnavailable {
            shortcutError = "此快捷键已被占用或系统不接受该组合。仍可从菜单栏开始截图。"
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
