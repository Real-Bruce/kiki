import AppKit
import SwiftUI

struct TextToolIcon: View {
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 2, y: 5))
            path.addLine(to: CGPoint(x: 2, y: 2))
            path.addLine(to: CGPoint(x: 13, y: 2))
            path.addLine(to: CGPoint(x: 13, y: 5))
            path.move(to: CGPoint(x: 7.5, y: 2))
            path.addLine(to: CGPoint(x: 7.5, y: 13))
            path.move(to: CGPoint(x: 4.5, y: 13))
            path.addLine(to: CGPoint(x: 10.5, y: 13))
        }
        .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        .frame(width: 15, height: 15)
    }
}

enum TextAnnotationKey: Equatable {
    case native, commit, cancel

    static func action(code: UInt16, flags: NSEvent.ModifierFlags, marked: Bool) -> Self {
        guard !marked else { return .native }
        let modifiers = flags.intersection([.command, .control, .option, .shift])
        switch (code, modifiers) {
        case (36, .command), (76, .command): return .commit
        case (53, []): return .cancel
        default: return .native
        }
    }
}

struct InlineCaptureText: NSViewRepresentable {
    let draft: CaptureTextDraft
    let wrapWidth: CGFloat
    let editable: Bool
    let onFinish: () -> Void
    let onCancel: () -> Void
    let onReady: (CaptureTextView) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        let input = CaptureTextView(frame: NSRect(x: 0, y: 0, width: wrapWidth + 12, height: draft.height + 12))
        input.isRichText = false
        input.importsGraphics = false
        input.drawsBackground = false
        input.allowsUndo = true
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.textContainerInset = NSSize(width: 6, height: 6)
        input.textContainer?.lineFragmentPadding = 0
        input.textContainer?.widthTracksTextView = false
        input.textContainer?.heightTracksTextView = false
        input.string = draft.content
        input.setAnnotationStyle(size: draft.fontSize, rgb: draft.rgb)
        input.setSelectedRange(NSRange(location: draft.content.utf16.count, length: 0))
        input.setAccessibilityLabel("标注文字")
        input.onReady = onReady
        scroll.documentView = input
        updateNSView(scroll, context: context)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let input = scroll.documentView as? CaptureTextView else { return }
        // Keep AppKit's text storage, selection, and marked range intact during SwiftUI updates.
        if input.isEditable != editable { input.isEditable = editable }
        if let container = input.textContainer, container.containerSize.width != wrapWidth {
            container.containerSize = NSSize(width: wrapWidth, height: CGFloat.greatestFiniteMagnitude)
        }
        input.onFinish = onFinish
        input.onCancel = onCancel
        input.onReady = onReady
    }
}

final class CaptureTextView: NSTextView {
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?
    var onReady: ((CaptureTextView) -> Void)?
    private let draftUndo = UndoManager()
    private var annotationFont: NSFont?
    private var annotationColor: NSColor?
    private var stylePending = false

    override var undoManager: UndoManager? { draftUndo }
    var resolvedText: String? { hasMarkedText() ? nil : string }

    func discardDraft() {
        onReady = nil
        onCancel = nil
        onFinish = nil
        if hasMarkedText() { unmarkText() }
        string = ""
        draftUndo.removeAllActions()
    }

    func setAnnotationStyle(size: CGFloat, rgb: UInt32) {
        guard size > 0 else { return }
        let font = NSFont.systemFont(ofSize: size)
        let color = NSColor(srgbRed: Double((rgb >> 16) & 255) / 255,
                            green: Double((rgb >> 8) & 255) / 255,
                            blue: Double(rgb & 255) / 255, alpha: 1)
        guard annotationFont != font || annotationColor != color else { return }
        annotationFont = font
        annotationColor = color
        stylePending = true
        applyAnnotationStyle()
    }

    private func applyAnnotationStyle() {
        // A candidate may carry IME attributes until it is committed.
        guard !hasMarkedText(), let font = annotationFont, let color = annotationColor else { return }
        stylePending = false
        if let storage = textStorage, storage.length > 0 {
            storage.addAttributes([.font: font, .foregroundColor: color],
                                  range: NSRange(location: 0, length: storage.length))
        }
        typingAttributes[.font] = font
        typingAttributes[.foregroundColor] = color
        insertionPointColor = color
    }

    override func unmarkText() {
        super.unmarkText()
        if stylePending { applyAnnotationStyle() }
    }

    override func didChangeText() {
        super.didChangeText()
        if stylePending || draftUndo.isUndoing || draftUndo.isRedoing { applyAnnotationStyle() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        Task { @MainActor [weak self] in
            if let self, window != nil { onReady?(self) }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if action(event) == .commit {
            if !event.isARepeat { onFinish?() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch action(event) {
        case .commit: if !event.isARepeat { onFinish?() }
        case .cancel: if !event.isARepeat { onCancel?() }
        case .native: super.keyDown(with: event)
        }
    }

    private func action(_ event: NSEvent) -> TextAnnotationKey {
        TextAnnotationKey.action(code: event.keyCode, flags: event.modifierFlags, marked: hasMarkedText())
    }
}
