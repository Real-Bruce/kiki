import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct KikiApp: App {
    @NSApplicationDelegateAdaptor(KikiDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("kiki", systemImage: "pawprint.fill") {
            KikiMenu(delegate: delegate, state: delegate.state)
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct KikiMenu: View {
    let delegate: KikiDelegate
    @ObservedObject var state: CaptureState

    var body: some View {
        Button("开始截图") { delegate.startCapture() }
        if state.shortcutError != nil {
            Text("截图快捷键不可用")
        } else {
            Text("截图快捷键 \(state.shortcut.displayName)")
        }
        Divider()
        Button("设置…") { delegate.showSettings() }
            .keyboardShortcut(",")
        Divider()
        Button("退出 kiki") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

@MainActor
final class KikiDelegate: NSObject, NSApplicationDelegate {
    private static weak var active: KikiDelegate?
    let state = CaptureState(engine: try? RustEngineClient())
    private var settingsWindow: NSWindow?
    private var captureWindow: NSWindow?
    private var editor: CaptureEditorModel?
    private var isOutputRunning = false
    private var captureTask: Task<Void, Never>?
    private var previousApp: NSRunningApplication?

    static let handleHotkey: @convention(c) () -> Void = {
        Task { @MainActor in KikiDelegate.active?.startCapture() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.active = self
        state.prepare(handler: Self.handleHotkey)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(invalidateCapture),
                              name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(invalidateCapture),
                              name: NSWorkspace.screensDidSleepNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(invalidateCapture),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        showSettings()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if captureWindow == nil { showSettings() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        Self.active = nil
        dismissCapture(restoreFocus: false)
        state.shutDown()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    func showSettings(refreshPermission: Bool = true) {
        if refreshPermission { state.refreshPermission() }
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 554, height: 410),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "kiki 设置"
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 400, height: 320)
            window.contentView = NSHostingView(rootView: KikiSettings(state: state))
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func startCapture() {
        guard captureTask == nil, captureWindow == nil, !isOutputRunning else { return }
        let focused = NSWorkspace.shared.frontmostApplication
        previousApp = focused?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : focused
        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { captureTask = nil }
            do {
                // Let the native menu close before reading the display under the pointer.
                try await Task.sleep(for: .milliseconds(150))
                let session = try state.begin()
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(5))
                while clock.now < deadline {
                    try Task.checkCancellation()
                    if let frame = try state.takeFrame(for: session) {
                        try showFrame(frame, session: session)
                        return
                    }
                    try await Task.sleep(for: .milliseconds(16))
                }
                throw EngineFailure.failed
            } catch is CancellationError {
                state.cancel()
            } catch {
                state.cancel()
                state.report(error)
                showSettings(refreshPermission: false)
            }
        }
    }

    private func showFrame(_ frame: CaptureFrame, session: UInt64) throws {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                == frame.displayID
        }), let image = frame.makeImage() else { throw EngineFailure.failed }
        let model = try CaptureEditorModel(engine: state.editorClient(for: session), session: session,
                                           frame: frame, screenSize: screen.frame.size)
        let visible = screen.visibleFrame
        let safe = CGRect(x: visible.minX - screen.frame.minX, y: screen.frame.maxY - visible.maxY,
                          width: visible.width, height: visible.height)
        let overlay = FreezeWindow(contentRect: screen.frame, styleMask: [.borderless],
                                   backing: .buffered, defer: false, screen: screen)
        overlay.setFrame(screen.frame, display: false)
        overlay.level = .screenSaver
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        overlay.isReleasedWhenClosed = false
        overlay.isOpaque = true
        overlay.acceptsMouseMovedEvents = true
        overlay.backgroundColor = .black
        overlay.onAction = model.perform
        overlay.onSpace = { [weak model] active in model?.moveSelection = active }
        model.onBusyChange = { [weak self] in self?.isOutputRunning = $0 }
        model.onClose = { [weak self, weak overlay] in
            guard let self, let overlay, captureWindow === overlay else { return }
            dismissCapture()
        }
        model.chooseSavePath = { [weak overlay] in
            guard let overlay else { return nil }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.canCreateDirectories = true
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd_HHmmss"
            panel.nameFieldStringValue = "kiki_\(formatter.string(from: Date())).png"
            let response = await panel.beginSheetModal(for: overlay)
            guard response == .OK else { return nil }
            return panel.url?.path
        }
        overlay.contentView = NSHostingView(rootView: CaptureEditor(model: model, image: image, safeArea: safe))
        editor = model
        captureWindow = overlay
        NSApp.activate()
        overlay.makeKeyAndOrderFront(nil)
        let pointer = NSEvent.mouseLocation
        model.hover(at: CGPoint(x: pointer.x - screen.frame.minX, y: screen.frame.maxY - pointer.y))
    }

    @objc nonisolated private func invalidateCapture() {
        Task { @MainActor [weak self] in self?.dismissCapture(restoreFocus: false) }
    }

    private func dismissCapture(restoreFocus: Bool = true) {
        captureTask?.cancel()
        editor?.invalidate()
        editor = nil
        state.cancel()
        let wasVisible = captureWindow != nil
        if let captureWindow, let sheet = captureWindow.attachedSheet {
            captureWindow.endSheet(sheet, returnCode: .cancel)
        }
        captureWindow?.close()
        captureWindow = nil
        if restoreFocus, wasVisible, NSApp.isActive, let previousApp {
            NSApp.yieldActivation(to: previousApp)
            previousApp.activate(from: .current)
        }
        previousApp = nil
    }
}

private final class FreezeWindow: NSWindow {
    var onAction: ((CaptureAction) -> Void)?
    var onSpace: ((Bool) -> Void)?
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let action = CaptureAction.keyboardAction(event)
        else { return super.performKeyEquivalent(with: event) }
        if !event.isARepeat { onAction?(action) }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 {
            onSpace?(true)
        } else if let action = CaptureAction.keyboardAction(event) {
            if !event.isARepeat { onAction?(action) }
        } else {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { onSpace?(false) } else { super.keyUp(with: event) }
    }

    override func resignKey() {
        onSpace?(false)
        super.resignKey()
    }

    override func cancelOperation(_ sender: Any?) { onAction?(.cancel) }
}
