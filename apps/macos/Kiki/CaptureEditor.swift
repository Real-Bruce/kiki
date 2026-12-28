import AppKit
import KikiRust
import SwiftUI

enum CaptureAction: Hashable {
    case rectangle, arrow, pen, text, mosaic, sequence, longCapture, picker, undo, pin, save, copy, cancel, redo, delete, fullScreen

    static let toolbarTools: [Self] = [.rectangle, .arrow, .pen, .text, .mosaic, .sequence, .longCapture, .picker]
    static let fixedToolbarActions: [Self] = [.undo, .pin, .save, .copy, .cancel]

    static func toolbar(for preferences: ScreenshotPreferences) -> [Self] {
        toolbarTools.filter {
            if $0 == .longCapture { return preferences.longCaptureEnabled }
            return $0 == .picker ? preferences.pickerEnabled : $0.drawingTool.map(preferences.includes) == true
        } + fixedToolbarActions
    }

    fileprivate enum ToolbarGroup { case drawing, utility, output, dismiss }

    fileprivate var toolbarGroup: ToolbarGroup {
        switch self {
        case .longCapture, .picker, .undo: return .utility
        case .pin, .save, .copy: return .output
        case .cancel: return .dismiss
        default: return .drawing
        }
    }

    var drawingTool: DrawingTool? {
        switch self {
        case .rectangle: return .rectangle
        case .arrow: return .arrow
        case .pen: return .pen
        case .text: return .text
        case .mosaic: return .mosaic
        case .sequence: return .sequence
        default: return nil
        }
    }

    var toolFlag: Int {
        switch self {
        case .rectangle: return KIKI_RECTANGLE_ACTIVE
        case .arrow: return KIKI_ARROW_ACTIVE
        case .pen: return KIKI_PEN_ACTIVE
        case .text: return KIKI_TEXT_ACTIVE
        case .mosaic: return KIKI_MOSAIC_ACTIVE
        case .sequence: return KIKI_SEQUENCE_ACTIVE
        case .picker: return KIKI_PICKER_ACTIVE
        default: return 0
        }
    }

    var label: String {
        switch self {
        case .rectangle: return "矩形"
        case .arrow: return "箭头"
        case .pen: return "画笔"
        case .text: return "文字"
        case .mosaic: return "马赛克"
        case .sequence: return "编号"
        case .longCapture: return "长截图"
        case .picker: return "取色"
        case .undo: return "撤销（⌘Z）"
        case .pin: return "贴图（⇧⌘P）"
        case .save: return "保存（⌘S）"
        case .copy: return "复制（回车）"
        case .cancel: return "取消（Esc）"
        case .redo: return "重做（⇧⌘Z）"
        case .delete: return "删除标注"
        case .fullScreen: return "选择当前屏幕（F）"
        }
    }

    var systemSymbol: String? {
        switch self {
        case .rectangle: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .pen: return "scribble"
        case .text, .mosaic: return nil
        case .sequence: return "1.circle"
        case .longCapture: return "chevron.down.2"
        case .picker: return "eyedropper"
        case .undo: return "arrow.uturn.backward"
        case .pin: return "pin"
        case .save: return "square.and.arrow.down"
        case .copy: return "square.on.square"
        case .cancel: return "xmark"
        case .redo: return "arrow.uturn.forward"
        case .delete: return "trash"
        case .fullScreen: return "display"
        }
    }

    static func keyboardAction(_ event: NSEvent) -> Self? {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        switch (flags, event.keyCode) {
        case ([], 53): return .cancel
        case ([], 36), ([], 76): return .copy
        case ([], 51), ([], 117): return .delete
        default: break
        }
        switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
        case ([], "f"): return .fullScreen
        case (.command, "s"): return .save
        case ([.command, .shift], "p"): return .pin
        case (.command, "z"): return .undo
        case ([.command, .shift], "z"): return .redo
        default: return nil
        }
    }
}

struct CaptureToolbarLayout {
    enum Item: Hashable {
        case action(CaptureAction), more

        fileprivate var group: CaptureAction.ToolbarGroup {
            switch self {
            case .action(let action): return action.toolbarGroup
            case .more: return .drawing
            }
        }
    }

    struct ButtonFrame: Identifiable {
        let id: Item
        let rect: CGRect
    }

    let buttons: [ButtonFrame]
    let dividers: [CGRect]
    let overflow: [CaptureAction]
    let size: CGSize

    init(actions: [CaptureAction], width: CGFloat, buttonSize: CGSize = CGSize(width: 35, height: 32),
         padding: CGSize = CGSize(width: 6, height: 5)) {
        let width = max(1, width)
        let inset = min(padding.width, max(0, (width - 1) / 2))
        let rowLimit = width - 2 * inset
        let buttonWidth = min(buttonSize.width, rowLimit)
        let items = actions.map(Item.action)
        var naturalWidth = buttonSize.width * CGFloat(items.count)
        for (previous, next) in zip(items, items.dropFirst()) {
            naturalWidth += Self.gap(from: previous, to: next)
        }
        let optional = actions.filter(CaptureAction.toolbarTools.contains)
        overflow = naturalWidth > rowLimit ? optional : []
        let visible = overflow.isEmpty ? items : [.more] + CaptureAction.fixedToolbarActions.map(Item.action)

        var rows: [[ButtonFrame]] = []
        var row: [ButtonFrame] = []
        var x: CGFloat = 0
        for item in visible {
            if let previous = row.last {
                x = previous.rect.maxX + Self.gap(from: previous.id, to: item)
                if x + buttonWidth > rowLimit {
                    rows.append(row)
                    row = []
                    x = 0
                }
            }
            row.append(ButtonFrame(id: item, rect: CGRect(x: x, y: 0, width: buttonWidth, height: buttonSize.height)))
        }
        rows.append(row)

        let contentWidth = rows.compactMap { $0.last?.rect.maxX }.max() ?? 0
        var buttons: [ButtonFrame] = []
        var dividers: [CGRect] = []
        for (index, row) in rows.enumerated() {
            guard let last = row.last else { continue }
            let x = inset + (contentWidth - last.rect.maxX) / 2
            let y = padding.height + CGFloat(index) * (buttonSize.height + 4)
            let positioned = row.map { ButtonFrame(id: $0.id, rect: $0.rect.offsetBy(dx: x, dy: y)) }
            buttons += positioned
            for (previous, next) in zip(positioned, positioned.dropFirst()) where previous.id.group != next.id.group {
                dividers.append(CGRect(x: (previous.rect.maxX + next.rect.minX - 1) / 2,
                                       y: y + buttonSize.height * 0.22, width: 1, height: buttonSize.height * 0.56))
            }
        }
        self.buttons = buttons
        self.dividers = dividers
        size = CGSize(width: contentWidth + 2 * inset,
                      height: buttonSize.height * CGFloat(rows.count) + 4 * CGFloat(rows.count - 1) + 2 * padding.height)
    }

    private static func gap(from previous: Item, to next: Item) -> CGFloat {
        previous.group == next.group ? 2 : 9
    }

    static func placed(around selection: CGRect, in safeArea: CGRect, width: CGFloat, height: CGFloat) -> CGRect {
        let gap: CGFloat = 10
        let x = min(max(selection.midX - width / 2, safeArea.minX), safeArea.maxX - width)
        let below = max(safeArea.minY, selection.maxY + gap)
        let above = min(safeArea.maxY, selection.minY - gap) - height
        let y = below + height <= safeArea.maxY ? below : above >= safeArea.minY
            ? above : max(safeArea.minY, safeArea.maxY - height - gap)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    func menuFrame(aboveOrBelow toolbar: CGRect, in safeArea: CGRect) -> CGRect? {
        guard !overflow.isEmpty, let more = buttons.first(where: { $0.id == .more }) else { return nil }
        let width = min(160, safeArea.width)
        let anchorX = toolbar.midX - size.width / 2 + more.rect.midX
        let x = min(max(safeArea.minX, anchorX - width / 2), safeArea.maxX - width)
        let preferredHeight = CGFloat(32 * overflow.count + 8)
        let below = toolbar.maxY + 5
        let above = toolbar.minY - 5
        let aboveSpace = above - safeArea.minY
        let belowSpace = safeArea.maxY - below
        if belowSpace >= preferredHeight || belowSpace >= aboveSpace && belowSpace >= 40 {
            return CGRect(x: x, y: below, width: width, height: min(preferredHeight, belowSpace))
        }
        if aboveSpace >= 40 {
            let height = min(preferredHeight, aboveSpace)
            return CGRect(x: x, y: above - height, width: width, height: height)
        }
        return CGRect(x: x, y: safeArea.minY, width: width, height: min(preferredHeight, safeArea.height))
    }
}

struct CaptureToolbarStrip<Content: View>: View {
    let layout: CaptureToolbarLayout
    @ViewBuilder let content: (CaptureToolbarLayout.ButtonFrame) -> Content

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.dividers.indices, id: \.self) { index in
                let rect = layout.dividers[index]
                Rectangle().fill(.separator)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            ForEach(layout.buttons) { button in
                content(button)
                    .frame(width: button.rect.width, height: button.rect.height)
                    .position(x: button.rect.midX, y: button.rect.midY)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
    }
}

struct CaptureOverflowMenu {
    enum Key {
        case previous, next, first, last, choose, dismiss

        init?(code: UInt16, modifiers: NSEvent.ModifierFlags) {
            let modifiers = modifiers.intersection([.command, .control, .option, .shift])
            if code == 48 {
                switch modifiers {
                case []: self = .next
                case .shift: self = .previous
                default: return nil
                }
                return
            }
            guard modifiers.isEmpty else { return nil }
            switch code {
            case 126: self = .previous
            case 125: self = .next
            case 115: self = .first
            case 119: self = .last
            case 36, 49, 76: self = .choose
            case 53: self = .dismiss
            default: return nil
            }
        }
    }

    let actions: [CaptureAction]
    private(set) var index: Int
    var highlighted: CaptureAction { actions[index] }

    init?(actions: [CaptureAction], selected: CaptureAction?) {
        guard !actions.isEmpty else { return nil }
        self.actions = actions
        index = selected.flatMap { actions.firstIndex(of: $0) } ?? 0
    }

    mutating func move(_ key: Key) {
        switch key {
        case .previous: index = index > 0 ? index - 1 : actions.count - 1
        case .next: index = (index + 1) % actions.count
        case .first: index = 0
        case .last: index = actions.count - 1
        case .choose, .dismiss: break
        }
    }
}

struct CaptureActionIcon: View {
    let action: CaptureAction

    var body: some View {
        if let name = action.systemSymbol { Image(systemName: name) }
        else if action == .mosaic {
            Canvas { context, size in
                let step = size.width / 3
                for row in 0..<3 {
                    for column in 0..<3 {
                        let rect = CGRect(x: CGFloat(column) * step, y: CGFloat(row) * step,
                                          width: step - 0.7, height: step - 0.7)
                        var cell = context
                        cell.opacity = (row + column).isMultiple(of: 2) ? 1 : 0.45
                        cell.fill(Path(roundedRect: rect, cornerRadius: 0.5), with: .foreground)
                    }
                }
            }
            .frame(width: 13, height: 13)
        } else { TextToolIcon() }
    }
}

struct ScreenshotSaveDestination: Sendable {
    let url: URL
    let format: ScreenshotFormat
}

@MainActor
final class OutputTasks {
    private var tasks: [UUID: Task<Void, Never>] = [:]

    func start(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task { @MainActor in
            defer { tasks.removeValue(forKey: id) }
            await operation()
        }
        tasks[id] = task
        return task
    }

    func cancelAndDrain() async {
        let pending = Array(tasks.values)
        for task in pending { task.cancel() }
        for task in pending { await task.value }
    }
}

fileprivate struct MosaicRegion: Equatable {
    let bounds: CGRect
    let size: Double
}

private struct MosaicRenderKey: Equatable {
    let origin: CGPoint
    let scale: CGSize
    let outputSize: CGSize
    let regions: [MosaicRegion]
}

enum PickerFormat: Equatable {
    case hex, rgb

    var toggled: Self { self == .hex ? .rgb : .hex }
    var title: String { self == .hex ? "HEX" : "RGB" }

    func encode(_ color: UInt32) -> String {
        switch self {
        case .hex: return String(format: "#%06X", color)
        case .rgb: return "RGB(\(color >> 16), \((color >> 8) & 255), \(color & 255))"
        }
    }
}

struct PickerReadout: Equatable {
    let point: CGPoint
    let display: UInt32
    let rgb: UInt32?
}

@MainActor
final class CaptureEditorModel: ObservableObject {
    @Published private(set) var longViewport: LongViewport?
    private(set) var longPreview: CGImage?
    var onLongReady: ((CGRect, UInt32) -> Void)?
    private var longStart: CGPoint?
    @Published private(set) var longDrag: CGRect?
    @Published private(set) var longSetup: KikiLongSetup?
    @Published private(set) var selection: CGRect?
    @Published private(set) var windowPreview: CGRect?
    @Published private(set) var annotations: CaptureAnnotations?
    @Published private(set) var textDraft: CaptureTextDraft?
    @Published private(set) var controlDisplay: UInt32
    @Published private(set) var outputMessage: String?
    @Published private(set) var mosaicPreview: MosaicPreview?
    @Published private(set) var pickerReadout: PickerReadout?
    @Published private(set) var pickerFormat = PickerFormat.hex
    @Published private(set) var pickerNotice: String?
    @Published private(set) var moreTools: CaptureOverflowMenu?
    @Published private(set) var busy = false {
        didSet { onBusyChange?(busy) }
    }
    let engine: RustEngineClient
    let session: UInt64
    private(set) var frames: [CaptureFrame]
    let preferences: ScreenshotPreferences
    private(set) var toolbarActions: [CaptureAction]
    private var hoverDisplay: UInt32?
    var moveSelection = false
    var chooseSaveDestination: (() async -> ScreenshotSaveDestination?)?
    var onPin: ((CGImage) throws -> Void)?
    var onClose: (() -> Void)?
    var onBusyChange: ((Bool) -> Void)?
    var onSaved: ((URL) -> Void)?
    var onStrokeWidthChanged: ((DrawingTool, UInt8) -> Void)?
    var onAnnotationColorChanged: ((UInt32) -> Void)?
    var onTextSizeChanged: ((UInt16) -> Void)?
    var onMosaicSizeChanged: ((UInt16) -> Void)?
    var onSequenceSizeChanged: ((UInt16) -> Void)?
    var publishPickedColor: (String) -> Bool = { text in
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
    private let outputTasks: OutputTasks
    private var outputTask: Task<Void, Never>?
    private var mosaicTask: Task<Void, Never>?
    private var mosaicKey: MosaicRenderKey?
    private var mosaicRenderRequested = false
    private var pendingMosaic: (MosaicRenderKey, CaptureExport)?
    private var sizeScroll = PixelScroll()
    private var isShiftDown = false
    private var pickerPress: (start: CGPoint, moved: Bool)?
    private weak var textInput: CaptureTextView?

    var layout: KikiRenderLayout { annotations?.layout ?? KikiRenderLayout() }
    var flags: Int { annotations?.flags ?? 0 }
    var strokeWidth: Int { annotations?.width ?? 3 }
    var annotationColor: UInt32 { annotations?.rgb ?? preferences.color }
    var textSize: Int { annotations?.textSize ?? Int(preferences.textSize) }
    var mosaicSize: Int { annotations?.mosaicSize ?? Int(preferences.mosaicSize) }
    var sequenceSize: Int { annotations?.sequenceSize ?? Int(preferences.sequenceSize) }
    var nextSequence: Int { annotations?.nextSequence ?? 1 }
    var draftFontSize: CGFloat {
        layout.sy > 0 ? CGFloat(textSize) / layout.sy * (longViewport?.scale ?? 1) : 0
    }
    var hasStrokeTool: Bool { flags & (KIKI_ARROW_ACTIVE | KIKI_RECTANGLE_ACTIVE | KIKI_PEN_ACTIVE) != 0 }
    var hasTextTool: Bool { flags & KIKI_TEXT_ACTIVE != 0 }
    var hasMosaicTool: Bool { flags & KIKI_MOSAIC_ACTIVE != 0 }
    var hasSequenceTool: Bool { flags & KIKI_SEQUENCE_ACTIVE != 0 }
    var hasPickerTool: Bool { flags & KIKI_PICKER_ACTIVE != 0 }
    var hasSizeParameter: Bool { hasStrokeTool || hasTextTool || hasMosaicTool || hasSequenceTool }
    var sizeParameter: AnnotationSize {
        if hasMosaicTool { return .mosaic }
        if hasSequenceTool { return .sequence }
        return hasTextTool ? .text : .stroke
    }
    var parameterValue: Int {
        switch sizeParameter {
        case .stroke: return strokeWidth
        case .text: return textSize
        case .mosaic: return mosaicSize
        case .sequence: return sequenceSize
        }
    }
    fileprivate var mosaicRegions: [MosaicRegion] { mosaicKey?.regions ?? [] }
    var mosaicBounds: [CGRect] { mosaicRegions.map(\.bounds) }

    func selectionPath(on display: CGRect) -> Path? {
        guard let selection else { return nil }
        let layout = layout
        let radius = min(CGFloat(preferences.cornerRadius), CGFloat(min(layout.width, layout.height)) / 2)
        guard radius > 0, layout.sx > 0, layout.sy > 0 else {
            return Path(selection.offsetBy(dx: -display.minX, dy: -display.minY))
        }
        let pixels = CGRect(x: 0, y: 0, width: Int(layout.width), height: Int(layout.height))
        return Path(roundedRect: pixels, cornerRadius: radius, style: .circular)
            .applying(CGAffineTransform(a: 1 / layout.sx, b: 0, c: 0, d: 1 / layout.sy,
                                       tx: layout.x - display.minX, ty: layout.y - display.minY))
    }

    init(engine: RustEngineClient, session: UInt64, frames: [CaptureFrame], initialDisplay: UInt32,
         preferences: ScreenshotPreferences = ScreenshotPreferences(), outputTasks: OutputTasks) {
        self.engine = engine
        self.session = session
        self.frames = frames
        self.preferences = preferences
        self.outputTasks = outputTasks
        toolbarActions = CaptureAction.toolbar(for: preferences)
        controlDisplay = initialDisplay
    }

    func openLongImage(_ frame: CaptureFrame, preview: CGImage?, safeArea: CGRect) throws {
        let viewport = try LongViewport(document: frame.bounds.size, safe: safeArea, compact: true)
        try engine.applyCapturePreferences(session: session, preferences, longImage: true)
        frames = [frame]
        controlDisplay = frame.displayID
        toolbarActions.removeAll { $0 == .longCapture }
        longPreview = preview
        longViewport = viewport
        longSetup = nil
        try refresh()
    }

    func resizeLongImage(size: CGSize, compact: Bool) {
        let safe = CGRect(origin: .zero, size: size)
        guard let current = longViewport, current.safe != safe || current.compact != compact,
              let resized = try? current.resized(safe: safe, compact: compact) else { return }
        pickerReadout = nil
        dismissMoreTools()
        longViewport = resized
        textInput?.setAnnotationStyle(size: draftFontSize, rgb: annotationColor)
    }

    func navigate(_ movement: LongViewport.Movement) {
        guard !busy, flags & KIKI_DRAG_ACTIVE == 0, longViewport != nil, finishTextEditing() else { return }
        pickerReadout = nil
        pickerNotice = nil
        longViewport?.move(movement)
    }

    func enterLongCapture(reference: Bool) throws {
        guard !busy, longSetup == nil, longViewport == nil else { throw EngineFailure.busy }
        let setup = try engine.enterLongCapture(session: session, reference: reference)
        textDraft = nil
        textInput?.discardDraft()
        textInput = nil
        annotations = nil
        mosaicTask?.cancel()
        pendingMosaic = nil
        mosaicKey = nil
        mosaicPreview = nil
        pickerPress = nil
        pickerReadout = nil
        pickerNotice = nil
        windowPreview = nil
        moreTools = nil
        moveSelection = false
        outputMessage = nil
        applyLongSetup(setup)
    }

    func selectLongRegion(_ rect: CGRect) throws {
        guard longSetup != nil else { throw EngineFailure.stale }
        applyLongSetup(try engine.selectLongRegion(session: session, rect: rect))
    }

    private func applyLongSetup(_ setup: KikiLongSetup) {
        longSetup = setup
        selection = setup.selection.bounds
        if let selection {
            controlDisplay = setup.display_id
            if setup.phase == UInt32(KIKI_LONG_READY) { onLongReady?(selection, setup.display_id) }
        }
    }

    private func dragLongRegion(_ phase: Int, point: CGPoint) {
        if phase == KIKI_DRAG_BEGIN { longStart = point }
        guard let start = longStart else { return }
        let area = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                          width: abs(point.x - start.x), height: abs(point.y - start.y))
        longDrag = area
        if phase == KIKI_DRAG_END {
            longStart = nil
            longDrag = nil
            if !area.isEmpty { try? selectLongRegion(area) }
        }
    }

    func drag(_ phase: Int, point: CGPoint) {
        guard !busy else { return }
        if let longSetup {
            if longSetup.phase != UInt32(KIKI_LONG_READY) { dragLongRegion(phase, point: point) }
            return
        }
        if handlePickerGesture(phase, at: point) { return }
        if textDraft != nil {
            guard phase == KIKI_DRAG_BEGIN, finishTextEditing() else { return }
        }
        do {
            if phase == KIKI_DRAG_BEGIN {
                finishSizeAdjustment()
                outputMessage = nil
                windowPreview = nil
                pickerReadout = nil
                pickerNotice = nil
            }
            try engine.drag(session: session, phase: phase, point: point, moveSelection: moveSelection)
            try refresh()
            if phase == KIKI_DRAG_END {
                if let selection {
                    let underPointer = frames.first { $0.bounds.contains(point) && $0.bounds.intersects(selection) }
                    let intersecting = frames.first { $0.bounds.intersects(selection) }
                    if let host = underPointer ?? intersecting { controlDisplay = host.displayID }
                    if hasPickerTool, let underPointer { hover(at: point, display: underPointer.displayID) }
                } else if let display = frames.first(where: { $0.bounds.contains(point) }) {
                    hover(at: point, display: display.displayID)
                }
                if flags & KIKI_TEXT_DRAFT != 0, let draft = try engine.textDraft(session: session) {
                    if let selection, let host = frames.first(where: {
                        $0.bounds.contains(draft.origin) && $0.bounds.intersects(selection)
                    }) { controlDisplay = host.displayID }
                    moveSelection = false
                    textDraft = draft
                }
            }
        } catch {
            _ = cancelGesture()
            outputMessage = "操作未完成，请重试。"
        }
    }

    func hover(at point: CGPoint?, display: UInt32) {
        guard !busy, longSetup == nil, moreTools == nil, flags & KIKI_DRAG_ACTIVE == 0 else { return }
        if hasPickerTool, selection != nil {
            if let point {
                let sample = try? engine.pickSample(session: session, at: point)
                updatePickerReadout(sample, at: point, display: display)
            } else if pickerReadout?.display == display {
                pickerReadout = nil
                pickerNotice = nil
            }
        }
        guard selection == nil else { return }
        if let point {
            hoverDisplay = display
            if controlDisplay != display { controlDisplay = display }
            let target = try? engine.hoveredWindow(session: session, at: point)
            if target != windowPreview { windowPreview = target }
        } else if hoverDisplay == display {
            windowPreview = nil
            hoverDisplay = nil
        }
    }

    func cancelGesture() -> Bool {
        if pickerPress != nil {
            pickerPress = nil
            return true
        }
        guard engine.cancelGesture(session: session) else { return false }
        textDraft = nil
        textInput = nil
        outputMessage = nil
        try? refresh()
        return true
    }

    func pickerShiftChanged(_ isPressed: Bool) {
        guard isPressed != isShiftDown else { return }
        isShiftDown = isPressed
        guard isPressed, hasPickerTool, !busy else { return }
        pickerFormat = pickerFormat.toggled
        pickerNotice = nil
    }

    private func handlePickerGesture(_ phase: Int, at point: CGPoint) -> Bool {
        guard hasPickerTool else { return false }
        if phase == KIKI_DRAG_BEGIN {
            guard !moveSelection, let sample = try? engine.pickSample(session: session, at: point),
                  sample.selection_handle == 0 else { return false }
            pickerPress = (point, false)
            updatePickerReadout(sample, at: point, display: pickerDisplay(at: point))
            return true
        }
        guard var press = pickerPress else { return false }
        press.moved = press.moved || abs(point.x - press.start.x) > 4 || abs(point.y - press.start.y) > 4
        let sample = try? engine.pickSample(session: session, at: point)
        updatePickerReadout(sample, at: point, display: pickerDisplay(at: point))
        if phase == KIKI_DRAG_END {
            pickerPress = nil
            if !press.moved, let color = pickerReadout?.rgb {
                let copied = publishPickedColor(pickerFormat.encode(color))
                pickerNotice = copied ? "颜色已复制" : "复制失败，请单击重试"
            }
        } else {
            pickerPress = press
        }
        return true
    }

    private func pickerDisplay(at point: CGPoint) -> UInt32 {
        frames.first { $0.bounds.contains(point) }?.displayID ?? controlDisplay
    }

    private func updatePickerReadout(_ sample: KikiPickSample?, at point: CGPoint, display: UInt32) {
        let readout = sample.map {
            PickerReadout(point: point, display: display, rgb: $0.present == 0 ? nil : $0.rgb)
        }
        if pickerReadout != readout {
            pickerReadout = readout
            pickerNotice = nil
        }
    }

    func connectTextInput(_ view: CaptureTextView, draftID: UUID) {
        guard textDraft?.id == draftID else { return }
        textInput = view
        view.setAnnotationStyle(size: draftFontSize, rgb: annotationColor)
        focusTextInput()
    }

    private func focusTextInput() {
        guard let textInput, let window = textInput.window, window.isVisible else { return }
        if !window.isKeyWindow { window.makeKey() }
        if window.firstResponder !== textInput { window.makeFirstResponder(textInput) }
    }

    @discardableResult
    func finishTextEditing() -> Bool {
        guard textDraft != nil else { return true }
        guard let content = textInput?.resolvedText else {
            focusTextInput()
            return false
        }
        do {
            try engine.commitText(session: session, content: content)
            textDraft = nil
            textInput = nil
            outputMessage = nil
            try refresh()
            return true
        } catch EngineFailure.tooLarge {
            outputMessage = "文字超过长度上限，请缩短后重试。"
        } catch {
            outputMessage = "文字未能提交，请重试。"
        }
        focusTextInput()
        return false
    }

    private func refresh() throws {
        selection = try engine.selection(session: session)
        let snapshot = try engine.annotations(session: session)
        annotations = snapshot
        updateMosaicPreview(snapshot)
        textInput?.setAnnotationStyle(size: draftFontSize, rgb: annotationColor)
    }

    private func updateMosaicPreview(_ snapshot: CaptureAnnotations) {
        let regions = snapshot.items.compactMap { item -> MosaicRegion? in
            guard item.kind == KIKI_SHAPE_MOSAIC else { return nil }
            return snapshot.withVertices(of: item) { points in
                guard points.count == 8 else { return nil }
                return MosaicRegion(bounds: CGRect(x: points[0].x, y: points[0].y,
                    width: points[4].x - points[0].x, height: points[4].y - points[0].y), size: item.width)
            }
        }
        let output = snapshot.layout
        let key = MosaicRenderKey(origin: CGPoint(x: output.x, y: output.y),
            scale: CGSize(width: output.sx, height: output.sy),
            outputSize: CGSize(width: Int(output.width), height: Int(output.height)), regions: regions)
        if mosaicKey != key {
            mosaicKey = key
            mosaicRenderRequested = false
            if mosaicPreview != nil { mosaicPreview = nil }
            pendingMosaic = nil
        }
        guard !mosaicRenderRequested, snapshot.flags & KIKI_DRAG_ACTIVE == 0,
              !regions.isEmpty, let job = try? engine.mosaicPreview(session: session) else { return }
        mosaicRenderRequested = true
        pendingMosaic = (key, job)
        guard mosaicTask == nil else { return }
        // Resolve the final tile means after dragging, with at most one pending request.
        mosaicTask = outputTasks.start { [weak self] in
            defer { self?.mosaicTask = nil }
            while !Task.isCancelled, let (requested, job) = self?.pendingMosaic {
                self?.pendingMosaic = nil
                let preview = await Task.detached(priority: .userInitiated) {
                    try? job.renderMosaics()
                }.value
                if !Task.isCancelled, self?.mosaicKey == requested { self?.mosaicPreview = preview }
            }
        }
    }

    private func setStrokeWidth(_ width: Int) {
        guard !busy, hasStrokeTool, AnnotationSize.stroke.range.contains(width), width != strokeWidth,
              let tool = toolbarActions.first(where: { flags & $0.toolFlag != 0 })?.drawingTool else { return }
        do {
            try engine.strokeWidth(session: session, width: UInt8(width))
            onStrokeWidthChanged?(tool, UInt8(width))
            try refresh()
            outputMessage = nil
        } catch {
            outputMessage = "线宽调整失败，请重试。"
        }
    }

    private func setTextSize(_ size: Int) {
        guard !busy, hasTextTool, AnnotationSize.text.range.contains(size), size != textSize else { return }
        do {
            try engine.setTextSize(session: session, size: UInt16(size))
            onTextSizeChanged?(UInt16(size))
            try refresh()
            outputMessage = nil
        } catch {
            outputMessage = "字号调整失败，请重试。"
        }
    }

    func setParameterValue(_ value: Int) {
        let parameter = sizeParameter
        switch parameter {
        case .stroke: setStrokeWidth(value)
        case .text: setTextSize(value)
        case .mosaic, .sequence:
            guard !busy, flags & KIKI_DRAG_ACTIVE == 0, value != parameterValue,
                  parameter.range.contains(value) else { return }
            let size = UInt16(value)
            do {
                if parameter == .sequence {
                    try engine.setSequenceSize(session: session, size: size)
                    onSequenceSizeChanged?(size)
                } else {
                    try engine.setMosaicSize(session: session, size: size)
                    onMosaicSizeChanged?(size)
                }
                try refresh()
                outputMessage = nil
            } catch {
                outputMessage = "\(parameter.label)调整失败，请重试。"
            }
        }
    }

    func scrollSize(_ event: NSEvent) -> Bool {
        if longViewport?.compact == true && !hasSizeParameter {
            navigate(.scroll(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 24)))
            return true
        }
        guard (hasMosaicTool || hasSequenceTool || (longViewport != nil && hasSizeParameter)), !busy, flags & KIKI_DRAG_ACTIVE == 0 else { return false }
        guard event.momentumPhase.isEmpty else { return true }
        let precise = event.hasPreciseScrollingDeltas
        if event.phase == .began || !precise {
            finishSizeAdjustment()
            sizeScroll = PixelScroll()
        }
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            let parameter = sizeParameter
            setParameterValue(sizeScroll.adjust(parameterValue, within: parameter.range,
                delta: event.scrollingDeltaY, precise: precise, step: parameter.step))
        }
        if event.phase == .ended || event.phase == .cancelled || !precise { finishSizeAdjustment() }
        return true
    }

    func finishSizeAdjustment() {
        try? engine.strokeWidth(session: session, width: 0)
    }

    func returnToDraftAfterClick() {
        if NSApp?.currentEvent?.type == .leftMouseUp { focusTextInput() }
    }

    func setAnnotationColor(_ rgb: UInt32) {
        guard !busy, hasStrokeTool || hasTextTool else { return }
        finishSizeAdjustment()
        do {
            try engine.annotationColor(session: session, rgb: rgb)
            onAnnotationColorChanged?(rgb)
            try refresh()
            returnToDraftAfterClick()
        } catch {
            outputMessage = "颜色调整失败，请重试。"
        }
    }

    func isToolbarActionEnabled(_ action: CaptureAction) -> Bool {
        !busy && longSetup == nil && (action != .undo || textDraft != nil || flags & KIKI_CAN_UNDO != 0)
    }

    func isToolSelected(_ action: CaptureAction) -> Bool { flags & action.toolFlag != 0 }

    func toggleMoreTools(_ actions: [CaptureAction]) {
        if dismissMoreTools() { return }
        guard !busy, longSetup == nil, selection != nil, flags & KIKI_DRAG_ACTIVE == 0, finishTextEditing() else { return }
        let available = actions.filter { toolbarActions.contains($0) && CaptureAction.toolbarTools.contains($0) }
        moreTools = CaptureOverflowMenu(actions: available, selected: available.first(where: isToolSelected))
        pickerReadout = nil
        pickerNotice = nil
        moveSelection = false
    }

    @discardableResult
    func dismissMoreTools() -> Bool {
        guard moreTools != nil else { return false }
        moreTools = nil
        return true
    }

    func handleMoreToolsKey(_ key: CaptureOverflowMenu.Key, isRepeat: Bool) -> Bool {
        guard var menu = moreTools else { return false }
        switch key {
        case .choose:
            if !isRepeat { perform(menu.highlighted) }
        case .dismiss:
            if !isRepeat { dismissMoreTools() }
        default:
            menu.move(key)
            moreTools = menu
        }
        return true
    }

    func perform(_ action: CaptureAction, display: UInt32? = nil) {
        guard !busy else { return }
        dismissMoreTools()
        if longSetup != nil {
            if action == .cancel { onClose?() }
            return
        }
        if action == .cancel {
            if !cancelGesture() { onClose?() }
            return
        }
        guard flags & KIKI_DRAG_ACTIVE == 0 else { return }
        if action == .longCapture {
            guard toolbarActions.contains(action), selection != nil else { return }
            do { try enterLongCapture(reference: isShiftDown) }
            catch { outputMessage = "无法进入长截图，请重试。" }
            return
        }
        if action == .fullScreen && longViewport != nil { return }
        if action == .copy || action == .save || action == .pin {
            if layout.width != 0 { startOutput(action) }
            else if selection != nil { outputMessage = "选区需要包含屏幕画面。" }
            return
        }
        guard finishTextEditing() else { return }
        finishSizeAdjustment()
        let command: Int
        switch action {
        case .rectangle: command = KIKI_RECTANGLE
        case .arrow: command = KIKI_ARROW
        case .pen: command = KIKI_PEN
        case .text: command = KIKI_TEXT
        case .mosaic: command = KIKI_MOSAIC
        case .sequence: command = KIKI_SEQUENCE
        case .picker: command = KIKI_PICKER
        case .undo: command = KIKI_UNDO
        case .redo: command = KIKI_REDO
        case .delete: command = KIKI_DELETE
        case .fullScreen: command = KIKI_FULL_SCREEN
        default: return
        }
        do {
            let target = display ?? controlDisplay
            let wasPicking = hasPickerTool
            try engine.edit(session: session, action: command, display: target)
            try refresh()
            if wasPicking != hasPickerTool || action == .fullScreen {
                pickerPress = nil
                pickerReadout = nil
                pickerNotice = nil
                if !wasPicking && hasPickerTool { pickerFormat = .hex }
            }
            if action == .fullScreen {
                windowPreview = nil
                controlDisplay = target
            }
        } catch {
            outputMessage = "操作未完成，请重试。"
        }
    }

    func invalidate() {
        outputTask?.cancel()
        pendingMosaic = nil
        mosaicTask?.cancel()
    }

    private func startOutput(_ action: CaptureAction) {
        let draftText: String?
        if textDraft != nil {
            guard let content = textInput?.resolvedText else {
                focusTextInput()
                return
            }
            draftText = content
        } else {
            draftText = nil
        }
        finishSizeAdjustment()
        busy = true
        outputMessage = nil
        outputTask = outputTasks.start { [self] in
            var completed = false
            defer {
                busy = false
                outputTask = nil
                if !Task.isCancelled, !completed, textDraft != nil { focusTextInput() }
            }
            do {
                try Task.checkCancellation()
                let destination: ScreenshotSaveDestination?
                if action == .save {
                    guard let chosen = await chooseSaveDestination?() else { return }
                    destination = chosen
                } else {
                    destination = nil
                }
                try Task.checkCancellation()
                switch action {
                case .pin: outputMessage = "正在创建贴图…"
                case .save: outputMessage = "正在保存…"
                default: outputMessage = "正在复制…"
                }
                let export: CaptureExport
                do {
                    export = try engine.export(session: session, draftText: draftText)
                } catch EngineFailure.tooLarge where draftText != nil {
                    outputMessage = "文字超过长度上限，请缩短后重试。"
                    return
                }
                let cornerRadius = preferences.cornerRadius
                if action == .pin {
                    guard let onPin else { throw EngineFailure.failed }
                    let image = try await Task.detached(priority: .userInitiated) {
                        try export.render(cornerRadius: cornerRadius)
                    }.value
                    try Task.checkCancellation()
                    try onPin(image)
                } else {
                    let clipboard = try await Task.detached(priority: .userInitiated) {
                        try export.render(cornerRadius: cornerRadius).prepareOutput(to: destination)
                    }.value
                    try Task.checkCancellation()
                    try clipboard?.publish()
                    if let destination { onSaved?(destination.url.deletingLastPathComponent()) }
                }
                completed = true
                onClose?()
            } catch is CancellationError {
                return
            } catch EngineFailure.tooLarge {
                outputMessage = "选区太大，请缩小后重试。"
            } catch {
                switch action {
                case .pin: outputMessage = "贴图创建失败，请重试。"
                case .save: outputMessage = "保存失败，可重试或选择其他位置。"
                default: outputMessage = "复制失败，请重试。"
                }
            }
        }
    }

}

struct CaptureEditor: View {
    @ObservedObject var model: CaptureEditorModel
    @Environment(\.colorScheme) private var colorScheme
    let image: CGImage
    let frame: CaptureFrame
    let safeArea: CGRect

    private var accent: Color {
        Color.kikiAccent(colorScheme)
    }

    private var toolbarLayout: CaptureToolbarLayout {
        CaptureToolbarLayout(actions: model.toolbarActions, width: safeArea.width)
    }

    private var parameterWidth: CGFloat {
        guard model.hasSizeParameter else { return 0 }
        let preferred: CGFloat
        if model.sizeParameter.usesPalette { preferred = 372 }
        else if model.sizeParameter == .sequence { preferred = 330 }
        else { preferred = 240 }
        return min(safeArea.width, preferred)
    }

    private var stacksParameters: Bool {
        (model.sizeParameter.usesPalette && parameterWidth < 310)
            || (model.sizeParameter == .sequence && parameterWidth < 240)
    }

    private var paletteColumns: Int {
        min(8, max(1, Int((parameterWidth - 16) / 21)))
    }

    private var parameterHeight: CGFloat {
        guard model.hasSizeParameter else { return 0 }
        guard stacksParameters else { return 29 }
        if !model.sizeParameter.usesPalette { return 43 }
        let rows = (8 + paletteColumns - 1) / paletteColumns
        return CGFloat(23 + 24 * rows)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let viewport = model.longViewport {
                longCanvas(viewport)
            } else {
                canvas(colorScheme: colorScheme)
            }
            SelectionPointer(
                onDrag: { phase, point in model.drag(phase, point: desktopPoint(point)) },
                canBeginDrag: { point in
                    if model.dismissMoreTools() { return false }
                    if let viewport = model.longViewport, !viewport.canvas.contains(point) { return false }
                    return !model.hasPickerTool || activeToolbarBounds?.contains(point) != true
                },
                onHover: { point in
                    let overToolbar = model.hasPickerTool && point.map {
                        activeToolbarBounds?.contains($0) == true || model.longViewport?.canvas.contains($0) == false
                    } == true
                    model.hover(at: overToolbar ? nil : point.map(desktopPoint), display: frame.displayID)
                },
                onScroll: model.scrollSize
            )
            if let viewport = model.longViewport {
                LongNavigator(viewport: viewport, preview: model.longPreview, move: model.navigate)
            }
            if !model.busy, let readout = model.pickerReadout, readout.display == frame.displayID {
                pickerBubble(readout)
            }
            if let setup = model.longSetup {
                if let rect = model.longDrag {
                    Path(localRect(rect)).stroke(accent, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                        .allowsHitTesting(false)
                }
                if setup.phase != UInt32(KIKI_LONG_READY) {
                    Text(setup.phase == UInt32(KIKI_LONG_SELECT_OUTPUT)
                        ? "请在同一屏幕内重新框选可滚动正文 · Esc 取消"
                        : "请框选包含原选区的同屏正文作为参考 · Esc 取消")
                        .font(.callout).padding(10).background(.regularMaterial, in: Capsule())
                        .position(x: safeArea.midX, y: safeArea.minY + 35).allowsHitTesting(false)
                }
            } else if model.controlDisplay == frame.displayID, let selection = model.selection,
               selection.intersects(frame.bounds) {
                let bounds = localRect(selection.intersection(frame.bounds))
                let layout = toolbarLayout
                let toolbar = toolbarFrame(around: bounds, layout: layout)
                let labelY = max(safeArea.minY + 4, bounds.minY - 29)
                let size = "\(model.layout.width) × \(model.layout.height) px"
                let drawing = model.flags & KIKI_ANNOTATION_DRAG != 0 && model.hasStrokeTool
                Text(drawing ? "\(size) · 线宽 \(model.strokeWidth) px" : size)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
                    .offset(x: max(safeArea.minX, min(bounds.minX, safeArea.maxX - (drawing ? 195 : 128))),
                            y: (toolbar.minY - 23...toolbar.maxY).contains(labelY)
                                ? max(safeArea.minY + 4, bounds.minY + 4) : labelY)
                    .allowsHitTesting(false)
                    .opacity(model.longViewport == nil ? 1 : 0)
                if let draft = model.textDraft {
                    textEditor(draft)
                }
                if model.flags & KIKI_DRAG_ACTIVE == 0 {
                    VStack(spacing: 5) {
                        toolbarView(layout)
                        if model.hasSizeParameter { annotationParameters }
                    }
                    .frame(width: toolbar.width, height: toolbar.height)
                    .position(x: toolbar.midX, y: toolbar.midY)
                    if let menu = model.moreTools,
                       let menuFrame = layout.menuFrame(aboveOrBelow: toolbar, in: safeArea) {
                        moreToolsView(menu, in: menuFrame)
                    }
                }
                if let message = model.outputMessage ?? (model.flags & KIKI_PEN_LIMIT != 0
                    ? "本笔已达到采样上限，可松开后分段绘制。" : nil) {
                    Text(message)
                        .font(.callout)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                        .position(x: safeArea.midX, y: safeArea.minY + 35)
                        .allowsHitTesting(false)
                }
            } else if model.preferences.showsHints, model.controlDisplay == frame.displayID, model.selection == nil {
                Text("单击选窗 · 拖动框选 · F 选整屏 · Esc 退出")
                    .font(.callout)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .offset(x: safeArea.minX + 16, y: safeArea.minY + 12)
                    .allowsHitTesting(false)
            }
        }.ignoresSafeArea()
    }

    private var activeToolbarBounds: CGRect? {
        guard model.controlDisplay == frame.displayID, model.flags & KIKI_DRAG_ACTIVE == 0,
              let selection = model.selection, selection.intersects(frame.bounds) else { return nil }
        return toolbarFrame(around: localRect(selection.intersection(frame.bounds)), layout: toolbarLayout)
    }

    private func pickerBubble(_ readout: PickerReadout) -> some View {
        let pointer = localRect(CGRect(origin: readout.point, size: .zero)).origin
        let size = CGSize(width: min(212, safeArea.width), height: min(54, safeArea.height))
        let gap: CGFloat = 16
        let candidates = [
            CGPoint(x: pointer.x + gap, y: pointer.y + gap),
            CGPoint(x: pointer.x + gap, y: pointer.y - gap - size.height),
            CGPoint(x: pointer.x - gap - size.width, y: pointer.y + gap),
            CGPoint(x: pointer.x - gap - size.width, y: pointer.y - gap - size.height),
        ]
        let toolbar = activeToolbarBounds
        let position = candidates.first {
            let rect = CGRect(origin: $0, size: size)
            return safeArea.contains(rect) && toolbar?.intersects(rect) != true
        } ?? CGPoint(
            x: min(max(safeArea.minX, pointer.x + gap), safeArea.maxX - size.width),
            y: min(max(safeArea.minY, pointer.y + gap), safeArea.maxY - size.height)
        )
        let value = readout.rgb.map(model.pickerFormat.encode) ?? "无像素"
        let hint = model.pickerNotice ?? (readout.rgb == nil
            ? "Shift 切换 \(model.pickerFormat.toggled.title)"
            : "单击复制 · Shift 切换 \(model.pickerFormat.toggled.title)")
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let rgb = readout.rgb {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(rgb: rgb))
                        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.28)) }
                        .frame(width: 19, height: 19)
                        .accessibilityHidden(true)
                }
                Text(value).font(.system(.body, design: .monospaced))
            }
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.15)) }
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        .position(x: position.x + size.width / 2, y: position.y + size.height / 2)
        .allowsHitTesting(false)
    }

    private func longCanvas(_ viewport: LongViewport) -> some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .underPageBackgroundColor)))
            guard let slice = image.cropping(to: viewport.source),
                  let path = model.selectionPath(on: frame.bounds) else { return }
            context.clip(to: Path(viewport.canvas))
            context.translateBy(x: viewport.canvas.minX, y: viewport.canvas.minY - viewport.top * viewport.scale)
            context.scaleBy(x: viewport.scale, y: viewport.scale)
            context.clip(to: path)
            context.draw(Image(decorative: slice, scale: 1), in: viewport.source)
            drawAnnotations(context, in: frame.bounds, clippedTo: path, accent: accent)
        }
        .allowsHitTesting(false)
        .accessibilityLabel("长截图编辑画布")
    }

    func canvas(colorScheme: ColorScheme) -> some View {
        let accent = Color.kikiAccent(colorScheme)
        return ZStack(alignment: .topLeading) {
            let frozen = Image(decorative: image, scale: 1).resizable().interpolation(.none)
            if model.mosaicRegions.isEmpty {
                frozen.frame(width: frame.bounds.width, height: frame.bounds.height)
                    .accessibilityLabel("冻结的屏幕画面")
            }
            Canvas { context, size in
                let canvas = CGRect(origin: .zero, size: size)
                if !model.mosaicRegions.isEmpty { context.draw(frozen, in: canvas) }
                var mask = Path(canvas)
                let selection = model.selection.map(localRect)
                let selectedPath = model.selectionPath(on: frame.bounds)
                let outline = selectedPath ?? model.windowPreview.map { Path(localRect($0)) }
                if let selection, let selectedPath {
                    drawAnnotations(context, in: selection, clippedTo: selectedPath, accent: accent)
                }
                if let outline { mask.addPath(outline) }
                context.fill(mask, with: .color(.black.opacity(0.43)), style: FillStyle(eoFill: true))
                if let outline {
                    context.stroke(outline, with: .color(.white.opacity(0.85)), lineWidth: 2)
                    context.stroke(outline, with: .color(accent), lineWidth: 1)
                }
                guard model.longSetup == nil, let selection else { return }
                for point in handles(of: selection) {
                    let grip = Path(roundedRect: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6),
                                    cornerRadius: 1)
                    context.fill(grip, with: .color(.white))
                    context.stroke(grip, with: .color(accent), lineWidth: 1)
                }
            }
            .frame(width: frame.bounds.width, height: frame.bounds.height)
            .clipped().allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func textEditor(_ draft: CaptureTextDraft) -> some View {
        let scale = model.longViewport?.scale ?? 1
        let wrapWidth = max(draft.width, 2 * CGFloat(model.textSize) / model.layout.sx) * scale
        let inset = InlineCaptureText.inset
        let origin = localRect(CGRect(origin: draft.origin, size: .zero)).offsetBy(dx: -inset, dy: -inset).origin
        let input = InlineCaptureText(
            draft: draft, wrapWidth: wrapWidth, fontSize: model.draftFontSize, editable: !model.busy,
            onFinish: {
                if model.textDraft?.id == draft.id { model.finishTextEditing() }
            },
            onCancel: {
                if model.textDraft?.id == draft.id { _ = model.cancelGesture() }
            },
            onReady: { model.connectTextInput($0, draftID: draft.id) }
        )
        if let viewport = model.longViewport {
            LongTextEditor(input: input, origin: origin, canvas: viewport.canvas, accent: accent)
                .id(draft.id)
        } else {
            let width = min(safeArea.width, max(wrapWidth + 2 * inset, 152))
            let contentHeight = draft.height * model.draftFontSize / draft.fontSize
            let height = min(max(45, contentHeight + 14), min(180, max(45, safeArea.height - 24)))
            let x = max(safeArea.minX, min(origin.x, safeArea.maxX - width))
            let y = max(safeArea.minY, min(origin.y, safeArea.maxY - height))
            input.id(draft.id)
                .frame(width: width, height: height)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(accent).allowsHitTesting(false) }
                .offset(x: x, y: y)
        }
    }

    func toolbarView(_ layout: CaptureToolbarLayout) -> some View {
        CaptureToolbarStrip(layout: layout) { button in
            toolbarButton(button, overflow: layout.overflow)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
    }

    private func toolbarButton(_ button: CaptureToolbarLayout.ButtonFrame, overflow: [CaptureAction]) -> some View {
        let action: CaptureAction?
        switch button.id {
        case .action(let value): action = value
        case .more: action = nil
        }
        let selected = action.map(model.isToolSelected) ?? overflow.contains(where: model.isToolSelected)
        let highlighted = selected || (action == nil && model.moreTools != nil)
        let label = action?.label ?? "更多"
        return Button {
            if let action { model.perform(action) }
            else { model.toggleMoreTools(overflow) }
        } label: {
            Group {
                if let action { CaptureActionIcon(action: action) }
                else { Image(systemName: "ellipsis") }
            }
            .frame(width: button.rect.width, height: button.rect.height)
            .background {
                if highlighted { RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.22)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onKeyPress(.return) {
            guard action == nil, !model.busy else { return .ignored }
            model.toggleMoreTools(overflow)
            return .handled
        }
        .disabled(action.map(model.isToolbarActionEnabled) == false || model.busy)
        .accessibilityLabel(label)
        .accessibilityValue(action == nil ? (model.moreTools == nil ? "已折叠" : "已展开") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }

    private func moreToolsView(_ menu: CaptureOverflowMenu, in bounds: CGRect) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(menu.actions, id: \.self) { action in
                        let selected = model.isToolSelected(action)
                        Button { model.perform(action) } label: {
                            HStack(spacing: 8) {
                                CaptureActionIcon(action: action).frame(width: 18)
                                Text(action.label).lineLimit(1)
                                Spacer(minLength: 0)
                                if selected { Image(systemName: "checkmark").font(.caption) }
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 32)
                            .background {
                                if action == menu.highlighted {
                                    RoundedRectangle(cornerRadius: 6).fill(accent.opacity(0.22))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.isToolbarActionEnabled(action))
                        .accessibilityLabel(action.label)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(action)
                    }
                }.padding(4)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: menu.highlighted, initial: true) { _, action in scroll.scrollTo(action) }
        }
        .frame(width: bounds.width, height: bounds.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.15)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        .position(x: bounds.midX, y: bounds.midY)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("更多截图工具")
    }

    private var annotationParameters: some View {
        let parameter = model.sizeParameter
        return Group {
            if stacksParameters {
                VStack(spacing: 0) {
                    parameterDetail(parameter)
                    parameterSlider(parameter)
                }
            } else {
                HStack(spacing: 7) {
                    parameterDetail(parameter)
                    if parameter.usesPalette { Divider().frame(height: 15) }
                    parameterSlider(parameter)
                }
            }
        }
        .padding(.horizontal, 9)
        .frame(width: parameterWidth, height: parameterHeight)
        .disabled(model.busy)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }

    @ViewBuilder
    private func parameterDetail(_ parameter: AnnotationSize) -> some View {
        if parameter.usesPalette {
            AnnotationPalette(selection: model.annotationColor, columns: stacksParameters ? paletteColumns : 8,
                              onSelect: model.setAnnotationColor)
        } else if parameter == .sequence {
            Text("下一编号 \(model.nextSequence)")
                .font(.caption.monospacedDigit())
                .lineLimit(1)
        }
    }

    private func parameterSlider(_ parameter: AnnotationSize) -> some View {
        let label = parameter.label
        let size = model.parameterValue
        let binding = Binding(get: { Double(model.parameterValue) }, set: {
            model.setParameterValue(parameter.roundedValue($0))
        })
        return HStack(spacing: 7) {
            Text(label)
                .font(.caption).lineLimit(1)
                .accessibilityHidden(true)
            // Round the binding to preserve integer sizes with a tick-free track.
            Slider(
                value: binding,
                in: parameter.sliderRange,
                onEditingChanged: { active in
                    model.finishSizeAdjustment()
                    if !active { model.returnToDraftAfterClick() }
                }
            )
            .controlSize(.small)
            .tint(accent)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(label)
            .accessibilityValue("\(size) 像素")
            Text("\(size) px")
                .font(.caption.monospacedDigit()).lineLimit(1)
                .frame(width: min(parameter == .text || parameter == .sequence ? 42 : 36, parameterWidth / 4),
                       alignment: .trailing)
                .accessibilityHidden(true)
        }
        .frame(height: 23)
    }

    private func toolbarFrame(around rect: CGRect, layout: CaptureToolbarLayout) -> CGRect {
        let width = max(parameterWidth, layout.size.width)
        let height = layout.size.height + (model.hasSizeParameter ? 5 + parameterHeight : 0)
        if model.longViewport != nil {
            return CGRect(x: safeArea.midX - width / 2, y: safeArea.minY + 8, width: width, height: height)
        }
        return CaptureToolbarLayout.placed(around: rect, in: safeArea, width: width, height: height)
    }

    private func drawAnnotations(_ context: GraphicsContext, in rect: CGRect, clippedTo path: Path, accent: Color) {
        guard let annotations = model.annotations else { return }
        let layout = annotations.layout
        guard layout.width > 0 && layout.sx > 0 && layout.sy > 0 else { return }
        var drawing = context
        drawing.clip(to: path)
        let origin = CGPoint(x: layout.x - frame.bounds.minX, y: layout.y - frame.bounds.minY)
        if model.mosaicPreview == nil {
            drawMosaicThumbnails(drawing, origin: origin, scale: CGSize(width: layout.sx, height: layout.sy))
        }
        drawing.translateBy(x: origin.x, y: origin.y)
        drawing.scaleBy(x: 1 / layout.sx, y: 1 / layout.sy)
        if let preview = model.mosaicPreview {
            let coverage = Path { path in
                for bounds in model.mosaicBounds { path.addRect(bounds) }
            }
            var background = drawing
            background.clip(to: coverage)
            background.blendMode = .copy
            background.draw(Image(decorative: preview.image, scale: 1).interpolation(.none), in: preview.bounds)
        }
        var grips = context
        grips.clip(to: Path(rect))
        var handles: [CGPoint] = []
        var roundHandles = false
        for (index, item) in annotations.items.enumerated() {
            let color = Color(rgb: item.rgb)
            if item.kind == KIKI_SHAPE_TEXT {
                drawing.withCGContext { annotations.drawText(of: item, in: $0) }
            } else if item.kind == KIKI_SHAPE_SEQUENCE {
                drawing.withCGContext { annotations.drawSequence(at: index, in: $0) }
            }
            annotations.withVertices(of: item) { points in
                switch (Int(item.kind), points.count) {
                case (KIKI_SHAPE_ARROW, 5):
                    drawing.stroke(annotationPath(points, indices: [0, 2]), with: .color(color), lineWidth: item.width)
                    drawing.fill(annotationPath(points, indices: [1, 3, 4], closed: true), with: .color(color))
                    if item.selected != 0 {
                        handles = [points[0].point, points[1].point]
                        roundHandles = true
                    }
                case (KIKI_SHAPE_RECTANGLE, 8):
                    drawing.stroke(annotationPath(points, indices: [0, 2, 4, 6], closed: true),
                                   with: .color(color), lineWidth: item.width)
                    if item.selected != 0 { handles = points.map(\.point) }
                case (KIKI_SHAPE_MOSAIC, 8) where item.selected != 0:
                    let outline = annotationPath(points, indices: [0, 2, 4, 6], closed: true)
                    drawing.stroke(outline, with: .color(accent), lineWidth: max(layout.sx, layout.sy))
                    handles = points.map(\.point)
                case (KIKI_SHAPE_SEQUENCE, 1) where item.selected != 0:
                    drawing.stroke(dot(at: points[0].point, diameter: item.width + 4),
                                   with: .color(accent), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                case (KIKI_SHAPE_PEN, 1...):
                    let highlighted = item.selected != 0 && model.flags & KIKI_DRAG_ACTIVE == 0
                    if points.count == 1 {
                        let point = points[0].point
                        if highlighted { drawing.fill(dot(at: point, diameter: item.width + 4), with: .color(accent)) }
                        drawing.fill(dot(at: point, diameter: item.width), with: .color(color))
                    } else {
                        let path = annotationPath(points, indices: points.indices)
                        if highlighted {
                            drawing.stroke(path, with: .color(accent),
                                           style: StrokeStyle(lineWidth: item.width + 4, lineCap: .round, lineJoin: .round))
                        }
                        drawing.stroke(path, with: .color(color),
                                       style: StrokeStyle(lineWidth: item.width, lineCap: .round, lineJoin: .round))
                    }
                case (KIKI_SHAPE_TEXT, 6):
                    let local = points.map { CGPoint(x: origin.x + $0.x / layout.sx, y: origin.y + $0.y / layout.sy) }
                    let outline = Path { path in
                        path.move(to: local[0])
                        for point in local[1...3] { path.addLine(to: point) }
                        path.closeSubpath()
                        path.move(to: local[4])
                        path.addLine(to: local[5])
                    }
                    grips.stroke(outline, with: .color(.white.opacity(0.8)), lineWidth: 2)
                    grips.stroke(outline, with: .color(accent), lineWidth: 1)
                    let handle = dot(at: local[5], diameter: 8)
                    grips.fill(handle, with: .color(.white))
                    grips.stroke(handle, with: .color(accent), lineWidth: 1.5)
                default: break
                }
            }
        }
        for point in handles {
            let center = CGPoint(x: origin.x + point.x / layout.sx, y: origin.y + point.y / layout.sy)
            let grip = roundHandles ? dot(at: center, diameter: 7)
                : Path(roundedRect: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6), cornerRadius: 1)
            grips.fill(grip, with: .color(accent))
            grips.stroke(grip, with: .color(.white), lineWidth: 1)
        }
    }

    private func drawMosaicThumbnails(_ context: GraphicsContext, origin: CGPoint, scale: CGSize) {
        let display = CGRect(origin: .zero, size: frame.bounds.size)
        let transform = CGAffineTransform(a: 1 / scale.width, b: 0, c: 0, d: 1 / scale.height,
                                          tx: origin.x, ty: origin.y)
        for region in model.mosaicRegions {
            let visible = region.bounds.applying(transform).intersection(display)
            guard !visible.isEmpty,
                  let preview = frame.mosaicThumbnail(grain: region.size, outputScale: scale) else { continue }
            var background = context
            background.clip(to: Path(visible))
            background.blendMode = .copy
            background.draw(Image(decorative: preview.image, scale: 1).interpolation(.none), in: preview.bounds)
        }
    }

    private func annotationPath(_ points: UnsafeBufferPointer<KikiVertex>, indices: some Sequence<Int>,
                                closed: Bool = false) -> Path {
        Path { path in
            var remaining = indices.makeIterator()
            guard let first = remaining.next() else { return }
            path.move(to: points[first].point)
            while let next = remaining.next() { path.addLine(to: points[next].point) }
            if closed { path.closeSubpath() }
        }
    }

    private func dot(at point: CGPoint, diameter: Double) -> Path {
        Path(ellipseIn: CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2,
                               width: diameter, height: diameter))
    }

    private func localRect(_ rect: CGRect) -> CGRect {
        model.longViewport?.local(rect) ?? rect.offsetBy(dx: -frame.bounds.minX, dy: -frame.bounds.minY)
    }

    private func desktopPoint(_ local: CGPoint) -> CGPoint {
        model.longViewport?.pixel(local) ?? CGPoint(x: local.x + frame.bounds.minX, y: local.y + frame.bounds.minY)
    }

    private func handles(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY)]
    }
}

private extension KikiVertex {
    var point: CGPoint { CGPoint(x: x, y: y) }
}

struct AnnotationPalette: View {
    @Environment(\.colorScheme) private var colorScheme
    let selection: UInt32
    var columns = 8
    let onSelect: (UInt32) -> Void

    private static let swatches: [(rgb: UInt32, label: String)] = [
        (0xFF3B40, "红色"), (0xFF9500, "橙色"), (0xFFCC00, "黄色"), (0x34C759, "绿色"),
        (0x007AFF, "蓝色"), (0xAF52DE, "紫色"), (0xFFFFFF, "白色"), (0x141414, "黑色"),
    ]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(19), spacing: 2), count: columns), spacing: 0) {
            ForEach(Self.swatches, id: \.rgb) { swatch in
                let selected = selection == swatch.rgb
                Button { onSelect(swatch.rgb) } label: {
                    Circle().fill(Color(rgb: swatch.rgb))
                        .overlay { Circle().strokeBorder(.primary.opacity(0.28)) }
                        .frame(width: 12, height: 12)
                        .padding(2)
                        .overlay { Circle().strokeBorder(selected ? Color.kikiAccent(colorScheme) : .clear,
                                                         lineWidth: 1.5) }
                        .frame(width: 19, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(swatch.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(swatch.label)
            }
        }
        .frame(width: CGFloat(columns * 21 - 2))
    }
}

extension Color {
    static func kikiAccent(_ scheme: ColorScheme) -> Color { Color(rgb: scheme == .dark ? 0xA0CEBB : 0x365F56) }

    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255,
                  green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

private struct SelectionPointer: NSViewRepresentable {
    let onDrag: (Int, CGPoint) -> Void
    let canBeginDrag: (CGPoint) -> Bool
    let onHover: (CGPoint?) -> Void
    let onScroll: (NSEvent) -> Bool

    func makeNSView(context: Context) -> PointerView {
        let view = PointerView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: PointerView, context: Context) {
        view.onDrag = onDrag
        view.canBeginDrag = canBeginDrag
        view.onHover = onHover
        view.onScroll = onScroll
    }

    final class PointerView: NSView {
        var onDrag: ((Int, CGPoint) -> Void)?
        var canBeginDrag: ((CGPoint) -> Bool)?
        var onHover: ((CGPoint?) -> Void)?
        var onScroll: ((NSEvent) -> Bool)?
        private var hoverArea: NSTrackingArea?
        private var isDragging = false
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func mouseDown(with event: NSEvent) {
            guard let point = localPoint(event), canBeginDrag?(point) != false else { return }
            isDragging = true
            onDrag?(KIKI_DRAG_BEGIN, point)
        }
        override func mouseDragged(with event: NSEvent) {
            if isDragging { send(KIKI_DRAG_UPDATE, event) }
        }
        override func mouseUp(with event: NSEvent) {
            guard isDragging else { return }
            isDragging = false
            send(KIKI_DRAG_END, event)
        }
        override func scrollWheel(with event: NSEvent) {
            if onScroll?(event) != true { super.scrollWheel(with: event) }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverArea { removeTrackingArea(hoverArea) }
            let area = NSTrackingArea(rect: .zero,
                options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited, .mouseMoved],
                owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverArea = area
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseMoved(with event: NSEvent) { onHover?(localPoint(event)) }
        override func mouseExited(with event: NSEvent) { onHover?(nil) }

        private func send(_ phase: Int, _ event: NSEvent) {
            if let point = localPoint(event) { onDrag?(phase, point) }
        }

        private func localPoint(_ event: NSEvent) -> CGPoint? {
            guard let window else { return nil }
            if event.window === window { return convert(event.locationInWindow, from: nil) }
            let screenPoint = event.window?.convertPoint(toScreen: event.locationInWindow)
                ?? event.locationInWindow
            return convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        }
    }
}
