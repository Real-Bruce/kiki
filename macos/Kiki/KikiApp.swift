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
    let preferences = PreferencesStore()
    private var settingsWindow: NSWindow?
    private var captureWindows: [UInt32: FreezeWindow] = [:]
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
        preferences.appearanceChanged = { appearance in
            switch appearance {
            case .system: NSApp.appearance = nil
            case .light: NSApp.appearance = NSAppearance(named: .aqua)
            case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
            }
        }
        Task { @MainActor in await preferences.load() }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(invalidateCapture),
                              name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(invalidateCapture),
                              name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(spaceDidChange),
                              name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(invalidateCapture),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        showSettings()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if captureWindows.isEmpty { showSettings() }
        return false
    }

    func applicationDidResignActive(_ notification: Notification) {
        editor?.moveSelection = false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard preferences.needsFlush else { return .terminateNow }
        Task { @MainActor in
            await preferences.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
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
            let availableHeight = NSScreen.main?.visibleFrame.height ?? 710
            let settings = KikiSettings(state: state, preferences: preferences, onStartCapture: { [weak self] in
                self?.settingsWindow?.orderOut(nil)
                self?.startCapture()
            }, onShortcut: { [weak self] shortcut in
                self?.state.changeShortcut(shortcut, handler: Self.handleHotkey)
            })
            let height = min(662, max(320, availableHeight - 48))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 554, height: height),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "kiki 设置"
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 410, height: 320)
            window.contentView = NSHostingView(rootView: settings)
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func startCapture() {
        guard captureTask == nil, captureWindows.isEmpty, !isOutputRunning else { return }
        let focused = NSWorkspace.shared.frontmostApplication
        previousApp = focused?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : focused
        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { captureTask = nil }
            do {
                await preferences.load()
                // Let the native menu close before freezing the desktop.
                try await Task.sleep(for: .milliseconds(150))
                let session = try state.begin()
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(5))
                while clock.now < deadline {
                    try Task.checkCancellation()
                    if let frames = try state.takeDesktop(for: session) {
                        try showDesktop(frames, session: session)
                        return
                    }
                    try await Task.sleep(for: .milliseconds(16))
                }
                throw EngineFailure.failed
            } catch is CancellationError {
                state.cancel()
            } catch {
                dismissCapture(restoreFocus: false)
                state.report(error)
                showSettings(refreshPermission: false)
            }
        }
    }

    private func showDesktop(_ frames: [CaptureFrame], session: UInt64) throws {
        let screens = NSScreen.screens.filter { screen in
            screen.displayID.map { CGDisplayMirrorsDisplay($0) == 0 } ?? false
        }
        guard Set(screens.compactMap(\.displayID)) == Set(frames.map(\.displayID)),
              let mainTop = screens.first(where: { $0.displayID == CGMainDisplayID() })?.frame.maxY
        else { throw EngineFailure.stale }
        let initialPointer = NSEvent.mouseLocation
        let initialDisplay = screens.first(where: { $0.frame.contains(initialPointer) })?.displayID
            ?? CGMainDisplayID()
        let client = try state.editorClient(for: session)
        let screenshot = preferences.values.screenshot
        try client.applyCapturePreferences(session: session, screenshot)
        let model = CaptureEditorModel(engine: client, session: session, frames: frames,
                                       initialDisplay: initialDisplay, preferences: screenshot)

        for frame in frames {
            guard let screen = screens.first(where: { $0.displayID == frame.displayID }),
                  let image = frame.makeImage(),
                  abs(frame.bounds.minX - screen.frame.minX) <= 0.5,
                  abs(frame.bounds.minY - (mainTop - screen.frame.maxY)) <= 0.5,
                  abs(frame.rotation - CGDisplayRotation(frame.displayID)) <= 0.01
            else { throw EngineFailure.stale }
            try client.attachDisplay(session: session, id: frame.displayID, size: screen.frame.size)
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
            overlay.onAction = { [weak model] action in
                let pointer = NSEvent.mouseLocation
                let display = screens.first(where: { $0.frame.contains(pointer) })?.displayID
                model?.perform(action, display: display)
            }
            overlay.onSpace = { [weak model] active in model?.moveSelection = active }
            overlay.isEditingText = { [weak model] in model?.textDraft != nil }
            overlay.allowsTextFocus = { [weak model] in model?.controlDisplay == frame.displayID }
            overlay.contentView = NSHostingView(rootView: CaptureEditor(model: model, image: image,
                                                                        frame: frame, safeArea: safe))
            captureWindows[frame.displayID] = overlay
        }

        model.onBusyChange = { [weak self] in self?.isOutputRunning = $0 }
        model.onClose = { [weak self, weak model] in
            guard let self, let model, editor === model else { return }
            dismissCapture()
        }
        model.chooseSavePath = { [weak self, weak model] in
            guard let self, let model else { return nil }
            return await chooseSavePath(for: model.controlDisplay)
        }
        model.onSaved = { [weak self] directory in
            self?.preferences.update { $0.saveDirectory = directory.path }
        }
        model.onStrokeWidthChanged = { [weak self] tool, width in
            self?.preferences.update { $0.screenshot[width: tool] = width }
        }
        model.onAnnotationColorChanged = { [weak self] rgb in
            self?.preferences.update { $0.screenshot.color = rgb }
        }
        model.onTextSizeChanged = { [weak self] size in
            self?.preferences.update { $0.screenshot.textSize = size }
        }
        editor = model
        NSApp.activate()
        for window in captureWindows.values { window.orderFrontRegardless() }
        (captureWindows[initialDisplay] ?? captureWindows.values.first)?.makeKeyAndOrderFront(nil)
        model.hover(at: CGPoint(x: initialPointer.x, y: mainTop - initialPointer.y), display: initialDisplay)
    }

    private func chooseSavePath(for display: UInt32) async -> String? {
        guard let overlay = captureWindows[display] ?? captureWindows.values.first else { return nil }
        overlay.makeKeyAndOrderFront(nil)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        if let directory = preferences.values.saveDirectory {
            panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        panel.nameFieldStringValue = "kiki_\(formatter.string(from: Date())).png"
        let response = await panel.beginSheetModal(for: overlay)
        return response == .OK ? panel.url?.path : nil
    }

    @objc nonisolated private func invalidateCapture() {
        Task { @MainActor [weak self] in self?.dismissCapture(restoreFocus: false) }
    }

    @objc nonisolated private func spaceDidChange() {
        Task { @MainActor [weak self] in
            guard let self, self.editor != nil else { return }
            self.dismissCapture(restoreFocus: false)
        }
    }

    private func dismissCapture(restoreFocus: Bool = true) {
        captureTask?.cancel()
        editor?.invalidate()
        editor = nil
        state.cancel()
        let windows = Array(captureWindows.values)
        captureWindows.removeAll()
        let wasVisible = windows.contains(where: \.isVisible)
        for window in windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
            window.close()
        }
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
    var isEditingText: (() -> Bool)?
    var allowsTextFocus: (() -> Bool)?
    private var parameterEditor: NSTextView? {
        guard let editor = firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor
    }

    override var canBecomeKey: Bool { isEditingText?() != true || allowsTextFocus?() == true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let action = CaptureAction.keyboardAction(event)
        else { return super.performKeyEquivalent(with: event) }
        if let parameterEditor, action != .save || parameterEditor.hasMarkedText() {
            return super.performKeyEquivalent(with: event)
        }
        if isEditingText?() == true,
           action != .save || (firstResponder as? CaptureTextView)?.hasMarkedText() == true {
            return super.performKeyEquivalent(with: event)
        }
        if !event.isARepeat { onAction?(action) }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if isEditingText?() == true || parameterEditor != nil { super.keyDown(with: event); return }
        if event.keyCode == 49 {
            onSpace?(true)
        } else if let action = CaptureAction.keyboardAction(event) {
            if !event.isARepeat { onAction?(action) }
        } else {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            onSpace?(false)
            if isEditingText?() != true && parameterEditor == nil { return }
        }
        super.keyUp(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if parameterEditor == nil, !(firstResponder is CaptureTextView) { onAction?(.cancel) }
    }
}

private extension NSScreen {
    var displayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
