import AppKit
import Carbon
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

@main
struct KikiApp: App {
    @NSApplicationDelegateAdaptor(KikiDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("kiki", systemImage: "pawprint.fill") {
            KikiMenu(delegate: delegate, state: delegate.state, pins: delegate.pins)
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct KikiMenu: View {
    let delegate: KikiDelegate
    @ObservedObject var state: CaptureState
    @ObservedObject var pins: PinnedImages

    var body: some View {
        Button("开始截图") { delegate.startCapture() }
        if !state.shortcutRegistered {
            Text("截图快捷键不可用")
        } else {
            Text("截图快捷键 \(state.shortcut.displayName)")
        }
        Divider()
        Button("关闭全部贴图") { pins.closeAll() }.disabled(pins.isEmpty)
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
    let pins = PinnedImages()
    private let loginItem = LoginItemSettings(service: SMAppService.mainApp)
    private let outputTasks = OutputTasks()
    private var settingsWindow: NSWindow?
    private var captureWindows: [UInt32: FreezeWindow] = [:]
    private var editor: CaptureEditorModel?
    private var scrollPanel: FreezeWindow?
    private var scrolling: ScrollCapture?
    private var isOutputRunning = false
    private var captureTask: Task<Void, Never>?
    private var previousApp: NSRunningApplication?
    private var isTerminating = false

    static let handleHotkey: @convention(c) () -> Void = {
        Task { @MainActor in KikiDelegate.active?.startCapture() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchEvent = NSAppleEventManager.shared().currentAppleEvent
        let isLoginLaunch = launchEvent?.eventID == kAEOpenApplication
            && launchEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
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
        if !isLoginLaunch { showSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if captureWindows.isEmpty { showSettings() }
        return false
    }

    func applicationDidResignActive(_ notification: Notification) {
        editor?.moveSelection = false
        editor?.pickerShiftChanged(false)
        editor?.dismissMoreTools()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if settingsWindow?.isVisible == true { loginItem.refresh() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        beginShutdown()
        Task { @MainActor in
            await captureTask?.value
            await outputTasks.cancelAndDrain()
            await preferences.load()
            await preferences.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        beginShutdown()
    }

    private func beginShutdown() {
        guard !isTerminating else { return }
        isTerminating = true
        Self.active = nil
        dismissCapture(restoreFocus: false)
        pins.closeAll()
        settingsWindow?.close()
        settingsWindow = nil
        state.shutDown()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    func showSettings(refreshPermission: Bool = true) {
        guard !isTerminating else { return }
        if refreshPermission { state.refreshPermission() }
        loginItem.refresh()
        if settingsWindow == nil {
            let availableHeight = NSScreen.main?.visibleFrame.height ?? 710
            let settings = KikiSettings(
                state: state, preferences: preferences, loginItem: loginItem, pins: pins,
                onStartCapture: { [weak self] in
                    self?.settingsWindow?.orderOut(nil)
                    self?.startCapture()
                },
                onShortcut: { [weak self] shortcut in
                    self?.state.changeShortcut(shortcut, handler: Self.handleHotkey)
                }
            )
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
        guard !isTerminating, captureTask == nil, captureWindows.isEmpty, !isOutputRunning else { return }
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
                                       initialDisplay: initialDisplay, preferences: screenshot, outputTasks: outputTasks)
        model.pickerShiftChanged(NSEvent.modifierFlags.contains(.shift))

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
            overlay.onShift = { [weak model] active in model?.pickerShiftChanged(active) }
            overlay.onMoreToolsKey = { [weak model] key, repeatPress in
                model?.handleMoreToolsKey(key, isRepeat: repeatPress) == true
            }
            overlay.isEditingText = { [weak model] in model?.textDraft != nil }
            overlay.allowsTextFocus = { [weak model, id = frame.displayID] in model?.controlDisplay == id }
            overlay.contentView = NSHostingView(rootView: CaptureEditor(model: model, image: image,
                                                                        frame: frame, safeArea: safe))
            captureWindows[frame.displayID] = overlay
        }

        model.onLongReady = { [weak self, weak model] selection, display in
            guard let self, let model else { return }
            beginScrolling(model, selection: selection, display: display, mainTop: mainTop)
        }
        model.onBusyChange = { [weak self] in self?.isOutputRunning = $0 }
        model.onClose = { [weak self, weak model] in
            guard let self, let model, editor === model else { return }
            dismissCapture()
        }
        model.chooseSaveDestination = { [weak self, weak model] in
            guard let self, let model,
                  let parent = captureWindows[model.controlDisplay] ?? captureWindows.values.first else { return nil }
            return await chooseSaveDestination(for: parent, defaultFormat: model.preferences.outputFormat)
        }
        model.onSaved = { [weak self] directory in
            self?.preferences.update { $0.saveDirectory = directory.path }
        }
        model.onPin = { [weak self, weak model] image in
            guard let self, let model, editor === model, let selection = model.selection,
                  let screen = captureWindows[model.controlDisplay]?.screen,
                  let source = model.frames.first(where: { $0.displayID == model.controlDisplay }) else {
                throw EngineFailure.stale
            }
            let placement = selection.intersection(source.bounds)
            guard !placement.isEmpty else { throw EngineFailure.invalid }
            let center = model.longViewport == nil
                ? CGPoint(x: placement.midX, y: mainTop - placement.midY)
                : CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
            try pins.show(image, centeredAt: center, on: screen, outputTasks: outputTasks,
                          chooseDestination: { [weak self] parent in
                guard let self else { return nil }
                return await chooseSaveDestination(for: parent, defaultFormat: preferences.values.screenshot.outputFormat)
            }, onSaved: { [weak self] directory in
                self?.preferences.update { $0.saveDirectory = directory.path }
            })
        }
        model.onStrokeWidthChanged = { [weak self] tool, width in
            self?.preferences.setScreenshotSize(Int(width), for: tool)
        }
        model.onAnnotationColorChanged = { [weak self] rgb in
            self?.preferences.update { $0.screenshot.color = rgb }
        }
        model.onTextSizeChanged = { [weak self] size in
            self?.preferences.setScreenshotSize(Int(size), for: .text)
        }
        model.onMosaicSizeChanged = { [weak self] size in
            self?.preferences.setScreenshotSize(Int(size), for: .mosaic)
        }
        model.onSequenceSizeChanged = { [weak self] size in
            self?.preferences.setScreenshotSize(Int(size), for: .sequence)
        }
        editor = model
        NSApp.activate()
        for window in captureWindows.values { window.orderFrontRegardless() }
        (captureWindows[initialDisplay] ?? captureWindows.values.first)?.makeKeyAndOrderFront(nil)
        model.hover(at: CGPoint(x: initialPointer.x, y: mainTop - initialPointer.y), display: initialDisplay)
    }

    private func beginScrolling(_ model: CaptureEditorModel, selection: CGRect, display: UInt32, mainTop: CGFloat) {
        guard editor === model, let overlay = captureWindows[display], let screen = overlay.screen,
              let frame = model.frames.first(where: { $0.displayID == display }) else {
            dismissCapture()
            return
        }
        for (id, window) in captureWindows where id != display { window.close() }
        captureWindows = [display: overlay]
        let output = selection.offsetBy(dx: -frame.bounds.minX, dy: -frame.bounds.minY)
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.ignoresMouseEvents = true
        overlay.contentView = NSHostingView(rootView: ScrollMask(output: output))
        let capture = ScrollCapture(engine: model.engine, session: model.session)
        capture.onCancel = model.onClose
        capture.onComplete = { [weak self, weak model, weak capture] result in
            guard let self, let model, let capture, scrolling === capture,
                  let image = result.makeImage() else { throw EngineFailure.stale }
            let visible = screen.visibleFrame
            let safe = CGRect(x: visible.minX - screen.frame.minX, y: screen.frame.maxY - visible.maxY,
                              width: visible.width, height: visible.height)
            try model.openLongImage(result, preview: capture.progress?.preview, safeArea: safe)
            closeScrolling()
            overlay.ignoresMouseEvents = false
            overlay.isOpaque = true
            overlay.backgroundColor = .black
            overlay.contentView = NSHostingView(rootView: CaptureEditor(model: model, image: image,
                                                                        frame: result, safeArea: safe))
            model.pickerShiftChanged(NSEvent.modifierFlags.contains(.shift))
            NSApp.activate()
            overlay.makeKeyAndOrderFront(nil)
        }
        let rect = CGRect(x: selection.minX, y: mainTop - selection.maxY,
                          width: selection.width, height: selection.height)
        let panelFrame = ScrollCapture.panelFrame(selection: rect, safe: screen.visibleFrame.insetBy(dx: 8, dy: 8))
        let panel = FreezeWindow(contentRect: panelFrame, styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentView = NSHostingView(rootView: ScrollPanel(capture: capture))
        panel.onAction = { [weak capture] action in
            if action == .cancel { capture?.onCancel?() }
            if action == .copy { capture?.finish() }
        }
        scrollPanel = panel
        scrolling = capture
        panel.makeKeyAndOrderFront(nil)
        capture.start()
    }

    private func closeScrolling() {
        scrolling?.invalidate()
        scrolling = nil
        scrollPanel?.close()
        scrollPanel = nil
    }

    private func chooseSaveDestination(for parent: NSWindow, defaultFormat: ScreenshotFormat) async
        -> ScreenshotSaveDestination? {
        parent.makeKeyAndOrderFront(nil)
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.canSelectHiddenExtension = false
        panel.isExtensionHidden = false
        if let directory = preferences.values.saveDirectory {
            panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let options = SavePanelFormat(panel: panel, format: defaultFormat)
        options.configure(fileName: "kiki_\(formatter.string(from: Date()))")
        let response = await panel.beginSheetModal(for: parent)
        guard response == .OK, let url = panel.url else { return nil }
        return ScreenshotSaveDestination(url: url, format: options.format)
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
        closeScrolling()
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

@MainActor
private final class SavePanelFormat: NSObject, NSOpenSavePanelDelegate {
    private weak var panel: NSSavePanel?
    private(set) var format: ScreenshotFormat

    init(panel: NSSavePanel, format: ScreenshotFormat) {
        self.panel = panel
        self.format = format
        super.init()
        let label = NSTextField(labelWithString: "格式")
        let picker = NSPopUpButton()
        picker.addItems(withTitles: ScreenshotFormat.allCases.map(\.label))
        picker.selectItem(withTitle: format.label)
        picker.setAccessibilityLabel("文件格式")
        picker.target = self
        picker.action = #selector(formatChanged(_:))
        let row = NSStackView(views: [label, picker])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        row.frame.size = row.fittingSize
        panel.accessoryView = row
        panel.delegate = self
    }

    func configure(fileName: String) {
        panel?.allowedContentTypes = [format == .png ? .png : .jpeg]
        panel?.nameFieldStringValue = format.fileName(for: fileName)
    }

    @objc private func formatChanged(_ sender: NSPopUpButton) {
        let choices = ScreenshotFormat.allCases
        guard let panel, choices.indices.contains(sender.indexOfSelectedItem) else { return }
        format = choices[sender.indexOfSelectedItem]
        configure(fileName: panel.nameFieldStringValue)
    }

    func panel(_ sender: Any, validate url: URL) throws {
        guard format.matchesFileExtension(of: url) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInvalidFileNameError, userInfo: [
                NSLocalizedDescriptionKey: "请将文件扩展名改为 .\(format.rawValue)。"
            ])
        }
    }
}

private final class FreezeWindow: NSWindow {
    var onAction: ((CaptureAction) -> Void)?
    var onSpace: ((Bool) -> Void)?
    var onShift: ((Bool) -> Void)?
    var onMoreToolsKey: ((CaptureOverflowMenu.Key, Bool) -> Bool)?
    var isEditingText: (() -> Bool)?
    var allowsTextFocus: (() -> Bool)?
    override var canBecomeKey: Bool { isEditingText?() != true || allowsTextFocus?() == true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged { onShift?(event.modifierFlags.contains(.shift)) }
        if event.type == .keyDown,
           let key = CaptureOverflowMenu.Key(code: event.keyCode, modifiers: event.modifierFlags),
           onMoreToolsKey?(key, event.isARepeat) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let action = CaptureAction.keyboardAction(event)
        else { return super.performKeyEquivalent(with: event) }
        if isEditingText?() == true,
           (action != .save && action != .pin) || (firstResponder as? CaptureTextView)?.hasMarkedText() == true {
            return super.performKeyEquivalent(with: event)
        }
        if !event.isARepeat { onAction?(action) }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if isEditingText?() == true { super.keyDown(with: event); return }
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
            if isEditingText?() != true { return }
        }
        super.keyUp(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if !(firstResponder is CaptureTextView) { onAction?(.cancel) }
    }
}

private extension NSScreen {
    var displayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
