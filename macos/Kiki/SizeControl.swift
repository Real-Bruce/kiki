import AppKit
import SwiftUI

enum AnnotationSize {
    case stroke, text, mosaic, sequence

    var label: String {
        switch self {
        case .stroke: return "线宽"
        case .text: return "字号"
        case .mosaic: return "颗粒大小"
        case .sequence: return "直径"
        }
    }

    var range: ClosedRange<Int> {
        switch self {
        case .stroke: return 1...64
        case .text: return 8...256
        case .mosaic: return 2...64
        case .sequence: return 16...128
        }
    }
    var sliderRange: ClosedRange<Double> { Double(range.lowerBound)...Double(range.upperBound) }
    var step: Int { self == .sequence ? 2 : 1 }
    var usesPalette: Bool { self == .stroke || self == .text }

    func roundedValue(_ value: Double) -> Int {
        Int((value / Double(step)).rounded()) * step
    }
}

struct PixelScroll {
    private var remainder = 0.0

    mutating func adjust(_ value: Int, within range: ClosedRange<Int>, delta: Double, precise: Bool,
                         step: Int = 1) -> Int {
        guard delta.isFinite, delta != 0 else { return value }
        if precise { remainder += max(-64, min(64, delta / 8)) }
        else { remainder = delta > 0 ? 1 : -1 }
        let whole = Int(remainder)
        remainder -= Double(whole)
        let adjusted = max(range.lowerBound, min(range.upperBound, value + whole * step))
        if (adjusted == range.lowerBound && delta < 0) || (adjusted == range.upperBound && delta > 0) {
            remainder = 0
        }
        return adjusted
    }
}

struct SettingsSizeSlider: NSViewRepresentable {
    enum Parameter {
        case annotation(DrawingTool)
        case cornerRadius

        var range: ClosedRange<Int> {
            switch self {
            case .annotation(let tool): return tool.sizeParameter.range
            case .cornerRadius: return ScreenshotPreferences.cornerRadiusRange
            }
        }

        var label: String {
            switch self {
            case .annotation(let tool): return tool.sizeLabel
            case .cornerRadius: return "圆角半径"
            }
        }

        var step: Int {
            switch self {
            case .annotation(let tool): return tool.sizeParameter.step
            case .cornerRadius: return 1
            }
        }

        func value(in screenshot: ScreenshotPreferences) -> Int {
            switch self {
            case .annotation(let tool): return screenshot[size: tool]
            case .cornerRadius: return Int(screenshot.cornerRadius)
            }
        }
    }

    @Environment(\.colorScheme) private var colorScheme
    let parameter: Parameter
    let preferences: PreferencesStore

    func makeNSView(context: Context) -> Control {
        Control(parameter: parameter, preferences: preferences)
    }

    func updateNSView(_ slider: Control, context: Context) {
        slider.syncFromPreferences()
        slider.trackFillColor = NSColor(Color.kikiAccent(colorScheme))
    }

    final class Control: NSSlider {
        private let parameter: Parameter
        private weak var preferences: PreferencesStore?
        private var scroll = PixelScroll()
        private var lastScroll = 0.0

        init(parameter: Parameter, preferences: PreferencesStore) {
            self.parameter = parameter
            self.preferences = preferences
            super.init(frame: .zero)
            minValue = Double(parameter.range.lowerBound)
            maxValue = Double(parameter.range.upperBound)
            controlSize = .small
            isContinuous = true
            target = self
            action = #selector(sizeChanged(_:))
            setAccessibilityLabel("\(parameter.label)，单位像素")
            syncFromPreferences()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        func syncFromPreferences() {
            guard let preferences else { return }
            isEnabled = preferences.canEdit
            let value = parameter.value(in: preferences.values.screenshot)
            if Int(doubleValue.rounded()) != value { doubleValue = Double(value) }
        }

        @objc func sizeChanged(_ sender: NSSlider) {
            guard isEnabled else { return }
            switch parameter {
            case .annotation(let tool):
                let value = tool.sizeParameter.roundedValue(sender.doubleValue)
                if tool.sizeParameter.step > 1 { sender.doubleValue = Double(value) }
                preferences?.setScreenshotSize(value, for: tool)
            case .cornerRadius:
                preferences?.update { $0.screenshot.setCornerRadius(Int(sender.doubleValue.rounded())) }
            }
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
            let next = scroll.adjust(current, within: parameter.range, delta: delta,
                                     precise: event.hasPreciseScrollingDeltas, step: parameter.step)
            if next != current {
                doubleValue = Double(next)
                sizeChanged(self)
            }
        }
    }
}
