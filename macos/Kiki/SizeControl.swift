import AppKit
import SwiftUI

enum AnnotationSize {
    case stroke, text

    var label: String { self == .text ? "字号" : "线宽" }
    var range: ClosedRange<Int> { self == .text ? 8...256 : 1...64 }
    var sliderRange: ClosedRange<Double> { Double(range.lowerBound)...Double(range.upperBound) }
    var invalidInput: String { "请输入 \(range.lowerBound)–\(range.upperBound) px 的整数\(label)。" }

    func parse(_ input: String) -> Int? {
        guard !input.isEmpty, input.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(input), range.contains(value) else { return nil }
        return value
    }
}

struct PixelScroll {
    private var remainder = 0.0

    mutating func adjust(_ value: Int, within range: ClosedRange<Int>, delta: Double, precise: Bool) -> Int {
        guard delta.isFinite, delta != 0 else { return value }
        if precise { remainder += max(-64, min(64, delta / 8)) }
        else { remainder = delta > 0 ? 1 : -1 }
        let whole = Int(remainder)
        remainder -= Double(whole)
        let adjusted = max(range.lowerBound, min(range.upperBound, value + whole))
        if (adjusted == range.lowerBound && delta < 0) || (adjusted == range.upperBound && delta > 0) {
            remainder = 0
        }
        return adjusted
    }
}

struct PixelValueInput: NSViewRepresentable {
    let parameter: AnnotationSize
    let value: Int
    let enabled: Bool
    let canEdit: () -> Bool
    let onBegin: (PixelValueField) -> Void
    let onSubmit: (String) -> Int
    let onReturn: () -> Void

    func makeNSView(context: Context) -> PixelValueField {
        let field = PixelValueField()
        field.delegate = field
        field.isEditable = true
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.alignment = .right
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .default
        field.cell?.usesSingleLineMode = true
        updateNSView(field, context: context)
        return field
    }

    func updateNSView(_ field: PixelValueField, context: Context) {
        field.value = value
        field.isEnabled = enabled
        field.canEdit = canEdit
        field.onBegin = onBegin
        field.onSubmit = onSubmit
        field.onReturn = onReturn
        field.setAccessibilityLabel("\(parameter.label)，单位像素")
        field.toolTip = "输入 \(parameter.range.lowerBound)–\(parameter.range.upperBound) px"
        if field.currentEditor() == nil { field.stringValue = String(value) }
    }
}

final class PixelValueField: NSTextField, NSTextFieldDelegate {
    var value = 0
    var canEdit: (() -> Bool)?
    var onBegin: ((PixelValueField) -> Void)?
    var onSubmit: ((String) -> Int)?
    var onReturn: (() -> Void)?
    private var discard = false
    private var shouldSubmit = false

    override func mouseDown(with event: NSEvent) {
        guard canEdit?() != false else { return }
        super.mouseDown(with: event)
    }

    func finish(commit: Bool) -> Bool {
        guard let editor = currentEditor() as? NSTextView, let window else { return true }
        if commit && editor.hasMarkedText() { return false }
        discard = !commit
        defer { discard = false }
        return window.makeFirstResponder(nil)
    }

    func control(_ control: NSControl, textShouldBeginEditing fieldEditor: NSText) -> Bool {
        guard canEdit?() != false else { return false }
        onBegin?(self)
        return true
    }

    func controlTextDidChange(_ notification: Notification) {
        shouldSubmit = true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // Moving focus through an untouched field must never copy an object's size into defaults.
        let submitted = shouldSubmit && !discard ? (onSubmit?(stringValue) ?? value) : value
        shouldSubmit = false
        value = submitted
        stringValue = String(submitted)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        let enter = command == #selector(NSResponder.insertNewline(_:))
        guard enter || command == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if enter { shouldSubmit = true }
        if finish(commit: enter) { onReturn?() }
        return true
    }
}

struct SliderScroll: NSViewRepresentable {
    let enabled: Bool
    let onScroll: (inout PixelScroll, Double, Bool) -> Void

    func makeNSView(context: Context) -> Target { Target() }

    func updateNSView(_ view: Target, context: Context) {
        view.onScroll = enabled ? onScroll : nil
    }

    static func dismantleNSView(_ view: Target, coordinator: ()) { view.stopMonitoring() }

    final class Target: NSView {
        var onScroll: ((inout PixelScroll, Double, Bool) -> Void)?
        private var monitor: Any?
        private var scroll = PixelScroll()
        private var lastEvent = 0.0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handleScroll(event) == true ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handleScroll(_ event: NSEvent) -> Bool {
            guard let onScroll, let window, window === event.window,
                  visibleRect.contains(convert(event.locationInWindow, from: nil)) else { return false }
            let delta = Double(event.scrollingDeltaY)
            guard delta.isFinite, delta != 0, abs(delta) >= abs(event.scrollingDeltaX) else { return false }
            guard event.momentumPhase.isEmpty else { return true }
            if event.phase.contains(.began) || event.timestamp - lastEvent >= 0.24 { scroll = PixelScroll() }
            lastEvent = event.timestamp
            onScroll(&scroll, delta, event.hasPreciseScrollingDeltas)
            return true
        }
    }
}
