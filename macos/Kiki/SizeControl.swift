import AppKit
import SwiftUI

enum AnnotationSize {
    case stroke, text

    var label: String { self == .text ? "字号" : "线宽" }
    var range: ClosedRange<Int> { self == .text ? 8...256 : 1...64 }
    var sliderRange: ClosedRange<Double> { Double(range.lowerBound)...Double(range.upperBound) }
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

struct SettingsSizeSlider: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    let tool: DrawingTool
    let preferences: PreferencesStore

    func makeNSView(context: Context) -> Control {
        Control(tool: tool, preferences: preferences)
    }

    func updateNSView(_ slider: Control, context: Context) {
        slider.syncFromPreferences()
        slider.trackFillColor = NSColor(Color.kikiAccent(colorScheme))
    }

    final class Control: NSSlider {
        private let tool: DrawingTool
        private weak var preferences: PreferencesStore?
        private var scroll = PixelScroll()
        private var lastScroll = 0.0

        init(tool: DrawingTool, preferences: PreferencesStore) {
            self.tool = tool
            self.preferences = preferences
            super.init(frame: .zero)
            let range = tool.sizeParameter.sliderRange
            minValue = range.lowerBound
            maxValue = range.upperBound
            controlSize = .small
            isContinuous = true
            target = self
            action = #selector(sizeChanged(_:))
            setAccessibilityLabel("\(tool.sizeLabel)，单位像素")
            syncFromPreferences()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        func syncFromPreferences() {
            guard let preferences else { return }
            isEnabled = preferences.canEdit
            let value = preferences.values.screenshot[size: tool]
            if Int(doubleValue.rounded()) != value { doubleValue = Double(value) }
        }

        @objc func sizeChanged(_ sender: NSSlider) {
            guard isEnabled else { return }
            preferences?.setScreenshotSize(Int(sender.doubleValue.rounded()), for: tool)
        }

        override func scrollWheel(with event: NSEvent) {
            let delta = event.scrollingDeltaY
            guard isEnabled, delta.isFinite, delta != 0, abs(delta) >= abs(event.scrollingDeltaX) else {
                super.scrollWheel(with: event)
                return
            }
            guard event.momentumPhase.isEmpty else { return }
            if event.phase.contains(.began) || event.timestamp - lastScroll >= 0.24 { scroll = PixelScroll() }
            lastScroll = event.timestamp
            let current = Int(doubleValue.rounded())
            let next = scroll.adjust(current, within: tool.sizeParameter.range, delta: delta,
                                     precise: event.hasPreciseScrollingDeltas)
            if next != current {
                doubleValue = Double(next)
                sizeChanged(self)
            }
        }
    }
}
