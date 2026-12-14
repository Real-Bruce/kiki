import AppKit
import SwiftUI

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
        guard captureTask == nil, captureWindow == nil else { return }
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
                        try showFrame(frame)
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

    private func showFrame(_ frame: CaptureFrame) throws {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                == frame.displayID
        }), let image = frame.makeImage() else { throw EngineFailure.failed }
        let overlay = FreezeWindow(contentRect: screen.frame, styleMask: [.borderless],
                                   backing: .buffered, defer: false, screen: screen)
        overlay.setFrame(screen.frame, display: false)
        overlay.level = .screenSaver
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        overlay.isReleasedWhenClosed = false
        overlay.isOpaque = true
        overlay.backgroundColor = .black
        overlay.onCancel = { [weak self] in self?.dismissCapture() }
        overlay.contentView = NSHostingView(rootView: ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: screen.backingScaleFactor)
                .resizable()
                .interpolation(.none)
                .accessibilityLabel("冻结的屏幕画面")
            VStack(alignment: .leading, spacing: 4) {
                Text("\(frame.width) × \(frame.height) px").monospacedDigit()
                Text("按 Esc 退出").foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(.top, max(16, screen.frame.maxY - screen.visibleFrame.maxY + 8))
            .padding(.leading, 16)
        }.ignoresSafeArea())
        captureWindow = overlay
        NSApp.activate()
        overlay.makeKeyAndOrderFront(nil)
    }

    @objc nonisolated private func invalidateCapture() {
        Task { @MainActor [weak self] in self?.dismissCapture(restoreFocus: false) }
    }

    private func dismissCapture(restoreFocus: Bool = true) {
        captureTask?.cancel()
        state.cancel()
        let wasVisible = captureWindow != nil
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
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
