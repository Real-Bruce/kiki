import AppKit
import SwiftUI

class CaptureWindow: NSWindow {
    var onAction: ((CaptureAction) -> Void)?
    var onSpace: ((Bool) -> Void)?
    var onShift: ((Bool) -> Void)?
    var onMoreToolsKey: ((CaptureOverflowMenu.Key, Bool) -> Bool)?
    var isEditingText: (() -> Bool)?
    var allowsTextFocus: (() -> Bool)?
    override var canBecomeKey: Bool { isEditingText?() != true || allowsTextFocus?() == true }

    func bindEditor(_ model: CaptureEditorModel, display: UInt32) {
        onSpace = { [weak model] active in model?.moveSelection = active }
        onShift = { [weak model] active in model?.pickerShiftChanged(active) }
        onMoreToolsKey = { [weak model] key, repeatPress in
            model?.handleMoreToolsKey(key, isRepeat: repeatPress) == true
        }
        isEditingText = { [weak model] in model?.textDraft != nil }
        allowsTextFocus = { [weak model] in model?.controlDisplay == display }
    }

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

/// Geometry is in AppKit screen points. The selection already accounts for
/// the display scale, so a Retina frame's pixel width must not size the window.
struct LongWindowLayout {
    static let minimum = CGSize(width: 340, height: 260)
    let frame: CGRect
    let minimumContent: CGSize

    init(selection: CGRect, document: CGSize, visible: CGRect, titleHeight: CGFloat) {
        let limit = CGSize(width: floor(visible.width * 0.60), height: floor(visible.height * 0.78))
        minimumContent = CGSize(width: min(Self.minimum.width, limit.width),
                                height: min(Self.minimum.height, limit.height - titleHeight))
        let width = min(limit.width, max(minimumContent.width, selection.width.rounded()))
        let available = width - LongViewport.compactPadding * 3 - LongViewport.trackWidth
        let scale = min(1, available / max(1, document.width))
        let ideal = ceil(document.height * scale) + LongViewport.compactHeader + LongViewport.compactPadding * 2
        let height = min(limit.height, max(minimumContent.height, ideal) + titleHeight)
        frame = CGRect(x: min(visible.maxX - width, max(visible.minX, (selection.midX - width / 2).rounded())),
                       y: min(visible.maxY - height, max(visible.minY, (selection.midY - height / 2).rounded())),
                       width: width, height: height)
    }
}

@MainActor
final class LongEditorWindow: CaptureWindow, NSWindowDelegate {
    private let model: CaptureEditorModel

    init(model: CaptureEditorModel, frame: CaptureFrame, image: CGImage, preview: CGImage?,
         selection: CGRect, visible: CGRect) throws {
        self.model = model
        super.init(contentRect: CGRect(origin: visible.origin, size: LongWindowLayout.minimum),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        collectionBehavior = [.fullScreenPrimary, .moveToActiveSpace]
        acceptsMouseMovedEvents = true
        title = "长截图 · \(frame.width) × \(frame.height) px"
        let layout = LongWindowLayout(selection: selection, document: frame.bounds.size, visible: visible,
                                      titleHeight: self.frame.height - contentLayoutRect.height)
        contentMinSize = layout.minimumContent
        setFrame(layout.frame, display: false)
        try model.openLongImage(frame, preview: preview, safeArea: CGRect(origin: .zero, size: contentLayoutRect.size))
        let host = NSHostingView(rootView: LongEditorContent(model: model, image: image, frame: frame))
        host.sizingOptions = []
        contentView = host
        bindEditor(model, display: frame.displayID)
        onAction = { [weak self] action in
            guard let self, !self.model.busy else { return }
            if action == .fullScreen || (action == .cancel && self.styleMask.contains(.fullScreen)) {
                self.toggleFullScreen(nil)
            } else {
                self.model.perform(action)
            }
        }
        delegate = self
        updateViewport()
    }

    private func updateViewport() {
        model.resizeLongImage(size: contentLayoutRect.size, compact: !styleMask.contains(.fullScreen))
    }

    func windowDidResize(_ notification: Notification) { updateViewport() }
    func windowDidEnterFullScreen(_ notification: Notification) { updateViewport() }
    func windowDidExitFullScreen(_ notification: Notification) { updateViewport() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // The capture owner closes the window after cancelling the Rust session.
        if !model.busy { model.onClose?() }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            if !event.isARepeat { performClose(nil) }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct LongEditorContent: View {
    @ObservedObject var model: CaptureEditorModel
    let image: CGImage
    let frame: CaptureFrame

    var body: some View {
        if let viewport = model.longViewport {
            CaptureEditor(model: model, image: image, frame: frame, safeArea: viewport.safe)
        }
    }
}
