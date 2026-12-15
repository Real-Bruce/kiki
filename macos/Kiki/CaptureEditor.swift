import AppKit
import KikiRust
import SwiftUI

enum CaptureAction {
    case rectangle, arrow, pen, text, undo, save, copy, cancel, redo, delete, fullScreen

    static let toolbar: [Self] = [.rectangle, .arrow, .pen, .text, .undo, .save, .copy, .cancel]

    static func toolbar(for preferences: ScreenshotPreferences) -> [Self] {
        toolbar.filter { $0.drawingTool.map(preferences.includes) ?? true }
    }

    var drawingTool: DrawingTool? {
        switch self {
        case .rectangle: return .rectangle
        case .arrow: return .arrow
        case .pen: return .pen
        case .text: return .text
        default: return nil
        }
    }

    var toolFlag: Int {
        switch self {
        case .rectangle: return KIKI_RECTANGLE_ACTIVE
        case .arrow: return KIKI_ARROW_ACTIVE
        case .pen: return KIKI_PEN_ACTIVE
        case .text: return KIKI_TEXT_ACTIVE
        default: return 0
        }
    }

    var label: String {
        switch self {
        case .rectangle: return "矩形"
        case .arrow: return "箭头"
        case .pen: return "画笔"
        case .text: return "文字"
        case .undo: return "撤销（⌘Z）"
        case .save: return "保存 PNG（⌘S）"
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
        case .text: return nil
        case .undo: return "arrow.uturn.backward"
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
        case (.command, "z"): return .undo
        case ([.command, .shift], "z"): return .redo
        default: return nil
        }
    }
}

struct CaptureActionIcon: View {
    let action: CaptureAction

    var body: some View {
        if let name = action.systemSymbol { Image(systemName: name) }
        else { TextToolIcon() }
    }
}

@MainActor
final class CaptureEditorModel: ObservableObject {
    @Published private(set) var selection: CGRect?
    @Published private(set) var windowPreview: CGRect?
    @Published private(set) var annotations: CaptureAnnotations?
    @Published private(set) var textDraft: CaptureTextDraft?
    @Published private(set) var controlDisplay: UInt32
    @Published private(set) var outputMessage: String?
    @Published private(set) var busy = false {
        didSet { onBusyChange?(busy) }
    }
    let engine: RustEngineClient
    let session: UInt64
    let frames: [CaptureFrame]
    let preferences: ScreenshotPreferences
    let toolbarActions: [CaptureAction]
    private var hoverDisplay: UInt32?
    var moveSelection = false
    var chooseSavePath: (() async -> String?)?
    var onClose: (() -> Void)?
    var onBusyChange: ((Bool) -> Void)?
    var onSaved: ((URL) -> Void)?
    var onStrokeWidthChanged: ((DrawingTool, UInt8) -> Void)?
    var onAnnotationColorChanged: ((UInt32) -> Void)?
    var onTextSizeChanged: ((UInt16) -> Void)?
    private var outputTask: Task<Void, Never>?
    private var sizeWheelTask: Task<Void, Never>?
    private var sizeScroll = PixelScroll()
    private weak var textInput: CaptureTextView?
    private weak var sizeInput: PixelValueField?

    var layout: KikiRenderLayout { annotations?.layout ?? KikiRenderLayout() }
    var flags: Int { annotations?.flags ?? 0 }
    var strokeWidth: Int { annotations?.width ?? 3 }
    var annotationColor: UInt32 { annotations?.rgb ?? preferences.color }
    var textSize: Int { annotations?.textSize ?? Int(preferences.textSize) }
    var draftFontSize: CGFloat { layout.sy > 0 ? CGFloat(textSize) / layout.sy : 0 }
    var hasStrokeTool: Bool { flags & (KIKI_ARROW_ACTIVE | KIKI_RECTANGLE_ACTIVE | KIKI_PEN_ACTIVE) != 0 }
    var hasTextTool: Bool { flags & KIKI_TEXT_ACTIVE != 0 }
    var hasSizeParameter: Bool { hasStrokeTool || hasTextTool }
    var sizeParameter: AnnotationSize { hasTextTool ? .text : .stroke }
    var parameterValue: Int { hasTextTool ? textSize : strokeWidth }
    var canEditSize: Bool { !busy && hasSizeParameter && textInput?.hasMarkedText() != true }

    init(engine: RustEngineClient, session: UInt64, frames: [CaptureFrame], initialDisplay: UInt32,
         preferences: ScreenshotPreferences = ScreenshotPreferences()) {
        self.engine = engine
        self.session = session
        self.frames = frames
        self.preferences = preferences
        toolbarActions = CaptureAction.toolbar(for: preferences)
        controlDisplay = initialDisplay
    }

    func drag(_ phase: Int, point: CGPoint) {
        guard !busy else { return }
        if phase == KIKI_DRAG_BEGIN {
            outputMessage = nil
            guard finishSizeInput() else { return }
        } else if sizeInput?.currentEditor() != nil {
            return
        }
        if textDraft != nil {
            guard phase == KIKI_DRAG_BEGIN, finishTextEditing() else { return }
        }
        do {
            if phase == KIKI_DRAG_BEGIN {
                finishSizeAdjustment()
                windowPreview = nil
            }
            try engine.drag(session: session, phase: phase, point: point, moveSelection: moveSelection)
            try refresh()
            if phase == KIKI_DRAG_END {
                if let selection {
                    let underPointer = frames.first { $0.bounds.contains(point) && $0.bounds.intersects(selection) }
                    let intersecting = frames.first { $0.bounds.intersects(selection) }
                    if let host = underPointer ?? intersecting { controlDisplay = host.displayID }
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
        guard !busy, flags & KIKI_DRAG_ACTIVE == 0, selection == nil else { return }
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
        guard engine.cancelGesture(session: session) else { return false }
        textDraft = nil
        textInput = nil
        outputMessage = nil
        try? refresh()
        return true
    }

    func connectTextInput(_ view: CaptureTextView, draftID: UUID) {
        guard textDraft?.id == draftID else { return }
        textInput = view
        view.setAnnotationStyle(size: draftFontSize, rgb: annotationColor)
        focusTextInput()
    }

    func focusTextInput() {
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
        annotations = try engine.annotations(session: session)
        textInput?.setAnnotationStyle(size: draftFontSize, rgb: annotationColor)
    }

    func setStrokeWidth(_ width: Int, explicit: Bool = false) {
        guard !busy, hasStrokeTool, AnnotationSize.stroke.range.contains(width), explicit || width != strokeWidth,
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

    func setTextSize(_ size: Int, explicit: Bool = false) {
        guard !busy, hasTextTool, AnnotationSize.text.range.contains(size), explicit || size != textSize else { return }
        do {
            try engine.setTextSize(session: session, size: UInt16(size))
            onTextSizeChanged?(UInt16(size))
            try refresh()
            outputMessage = nil
        } catch {
            outputMessage = "字号调整失败，请重试。"
        }
    }

    func setParameterValue(_ value: Int, explicit: Bool = false) {
        if hasTextTool { setTextSize(value, explicit: explicit) }
        else { setStrokeWidth(value, explicit: explicit) }
    }

    func beginSizeInput(_ input: PixelValueField) {
        sizeInput = input
        moveSelection = false
        finishSizeAdjustment()
    }

    @discardableResult
    func finishSizeInput(commit: Bool = true) -> Bool {
        sizeInput?.finish(commit: commit) ?? true
    }

    func submitSizeInput(_ text: String) -> Int {
        let parameter = sizeParameter
        guard let value = parameter.parse(text) else {
            outputMessage = parameter.invalidInput
            return parameterValue
        }
        finishSizeAdjustment()
        outputMessage = nil
        setParameterValue(value, explicit: true)
        finishSizeAdjustment()
        return parameterValue
    }

    func finishSizeAdjustment() {
        sizeWheelTask?.cancel()
        sizeWheelTask = nil
        sizeScroll = PixelScroll()
        try? engine.strokeWidth(session: session, width: 0)
    }

    func returnToDraftAfterClick() {
        if NSApp?.currentEvent?.type == .leftMouseUp { focusTextInput() }
    }

    func setAnnotationColor(_ rgb: UInt32) {
        guard !busy, hasSizeParameter, finishSizeInput() else { return }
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

    func scrollSize(_ event: NSEvent, point: CGPoint) {
        let editing = hasStrokeTool && flags & KIKI_ANNOTATION_DRAG != 0
        guard !busy, hasSizeParameter, event.momentumPhase.isEmpty, sizeInput?.currentEditor() == nil,
              editing || (flags & KIKI_DRAG_ACTIVE == 0 && selection?.contains(point) == true) else { return }
        if event.phase.contains(.began) { finishSizeAdjustment() }
        let delta = event.scrollingDeltaY
        guard delta.isFinite, delta != 0 else { return }
        let next = sizeScroll.adjust(parameterValue, within: sizeParameter.range,
                                     delta: delta, precise: event.hasPreciseScrollingDeltas)
        setParameterValue(next)
        sizeWheelTask?.cancel()
        sizeWheelTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(240)) }
            catch { return }
            self?.finishSizeAdjustment()
        }
    }

    func perform(_ action: CaptureAction, display: UInt32? = nil) {
        guard !busy, finishSizeInput(commit: action != .cancel) else { return }
        if action == .cancel {
            if !cancelGesture() { onClose?() }
            return
        }
        guard flags & KIKI_DRAG_ACTIVE == 0 else { return }
        if action == .copy || action == .save {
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
        case .undo: command = KIKI_UNDO
        case .redo: command = KIKI_REDO
        case .delete: command = KIKI_DELETE
        case .fullScreen: command = KIKI_FULL_SCREEN
        default: return
        }
        do {
            let target = display ?? controlDisplay
            try engine.edit(session: session, action: command, display: target)
            try refresh()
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
        sizeWheelTask?.cancel()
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
        outputTask = Task { @MainActor in
            var completed = false
            defer {
                busy = false
                outputTask = nil
                if !completed, textDraft != nil { focusTextInput() }
            }
            do {
                let path: String?
                if action == .save {
                    guard let chosen = await chooseSavePath?() else { return }
                    path = chosen
                } else {
                    path = nil
                }
                try Task.checkCancellation()
                outputMessage = action == .save ? "正在保存…" : "正在复制…"
                let export: CaptureExport
                do {
                    export = try engine.export(session: session, draftText: draftText)
                } catch EngineFailure.tooLarge where draftText != nil {
                    outputMessage = "文字超过长度上限，请缩短后重试。"
                    return
                }
                let png = try await Task.detached(priority: .userInitiated) {
                    let png = try export.encode()
                    if let path { try png.save(to: path) }
                    return png
                }.value
                try Task.checkCancellation()
                if action == .copy { try png.publish() }
                if let path { onSaved?(URL(fileURLWithPath: path).deletingLastPathComponent()) }
                completed = true
                onClose?()
            } catch is CancellationError {
                return
            } catch EngineFailure.tooLarge {
                outputMessage = "选区太大，请缩小后重试。"
            } catch {
                outputMessage = action == .save ? "保存失败，可重试或选择其他位置。" : "复制失败，请重试。"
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

    var body: some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(width: frame.bounds.width, height: frame.bounds.height)
                .accessibilityLabel("冻结的屏幕画面")
            Canvas { context, size in
                var mask = Path(CGRect(origin: .zero, size: size))
                let selection = model.selection.map(localRect)
                let preview = model.windowPreview.map(localRect)
                if let selection { drawAnnotations(context, in: selection) }
                if let visible = selection ?? preview {
                    let onScreen = visible.intersection(CGRect(origin: .zero, size: size))
                    if !onScreen.isNull { mask.addRect(onScreen) }
                }
                context.fill(mask, with: .color(.black.opacity(0.43)), style: FillStyle(eoFill: true))
                if let outline = selection ?? preview {
                    context.stroke(Path(outline), with: .color(.white.opacity(0.85)), lineWidth: 2)
                    context.stroke(Path(outline), with: .color(accent), lineWidth: 1)
                }
                guard let selection else { return }
                for point in handles(of: selection) {
                    let grip = Path(roundedRect: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6),
                                    cornerRadius: 1)
                    context.fill(grip, with: .color(.white))
                    context.stroke(grip, with: .color(accent), lineWidth: 1)
                }
            }.clipped().allowsHitTesting(false).accessibilityHidden(true)
            SelectionPointer(
                onDrag: { phase, point in model.drag(phase, point: desktopPoint(point)) },
                onHover: { point in model.hover(at: point.map(desktopPoint), display: frame.displayID) },
                onScroll: { event, point in model.scrollSize(event, point: desktopPoint(point)) }
            )
            if model.controlDisplay == frame.displayID, let selection = model.selection,
               selection.intersects(frame.bounds) {
                let bounds = localRect(selection.intersection(frame.bounds))
                let toolbar = toolbarFrame(around: bounds)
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
                if let draft = model.textDraft {
                    textEditor(draft)
                }
                if model.flags & KIKI_DRAG_ACTIVE == 0 {
                    VStack(spacing: 5) {
                        toolbarView
                        if model.hasSizeParameter { annotationParameters }
                    }
                    .frame(width: toolbar.width, height: toolbar.height)
                    .position(x: toolbar.midX, y: toolbar.midY)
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

    private func textEditor(_ draft: CaptureTextDraft) -> some View {
        let wrapWidth = max(draft.width, 2 * CGFloat(model.textSize) / model.layout.sx)
        let width = min(safeArea.width, max(wrapWidth + 12, 152))
        let contentHeight = draft.height * model.draftFontSize / draft.fontSize
        let height = min(max(45, contentHeight + 14), min(180, max(45, safeArea.height - 24)))
        let origin = CGPoint(x: draft.origin.x - frame.bounds.minX - 6,
                             y: draft.origin.y - frame.bounds.minY - 6)
        let x = max(safeArea.minX, min(origin.x, safeArea.maxX - width))
        let y = max(safeArea.minY, min(origin.y, safeArea.maxY - height))
        return InlineCaptureText(draft: draft, wrapWidth: wrapWidth, editable: !model.busy,
                                 onFinish: {
                                     if model.textDraft?.id == draft.id { model.finishTextEditing() }
                                 },
                                 onCancel: {
                                     if model.textDraft?.id == draft.id { _ = model.cancelGesture() }
                                 },
                                 onReady: { model.connectTextInput($0, draftID: draft.id) })
            .id(draft.id)
            .frame(width: width, height: height)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(accent).allowsHitTesting(false) }
            .offset(x: x, y: y)
    }

    private var toolbarView: some View {
        HStack(spacing: 2) {
            ForEach(model.toolbarActions, id: \.self) { action in
                if action == .save || action == .cancel || (action == .undo && model.toolbarActions.first != .undo) {
                    Divider().frame(height: 18).padding(.horizontal, 2)
                }
                Button { model.perform(action) } label: {
                    CaptureActionIcon(action: action)
                        .frame(width: 35, height: 32)
                        .contentShape(Rectangle())
                        .background {
                            if model.flags & action.toolFlag != 0 {
                                RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.22))
                            }
                        }
                }
                .buttonStyle(.plain)
                .disabled(model.busy || (action == .undo && model.textDraft == nil && model.flags & KIKI_CAN_UNDO == 0))
                .accessibilityLabel(action.label)
                .accessibilityAddTraits(model.flags & action.toolFlag != 0 ? .isSelected : [])
                .help(action.label)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
    }

    private var annotationParameters: some View {
        let parameter = model.sizeParameter
        let label = parameter.label
        let size = model.parameterValue
        let binding = Binding(get: { Double(model.parameterValue) }, set: {
            if model.finishSizeInput() { model.setParameterValue(Int($0.rounded())) }
        })
        return HStack(spacing: 7) {
            AnnotationPalette(selection: model.annotationColor, onSelect: model.setAnnotationColor)
            Divider().frame(height: 15)
            Text(label)
                .font(.caption)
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
            .accessibilityLabel(label)
            .accessibilityValue("\(size) 像素")
            .help("\(label)。也可在选区内滚动调整。")
            HStack(spacing: 3) {
                PixelValueInput(parameter: parameter, value: size, enabled: !model.busy,
                                canEdit: { model.canEditSize }, onBegin: model.beginSizeInput,
                                onSubmit: model.submitSizeInput, onReturn: model.focusTextInput)
                    .frame(width: 34, height: 20)
                Text("px").font(.caption).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 29)
        .disabled(model.busy)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }

    private func toolbarFrame(around rect: CGRect) -> CGRect {
        let count = model.toolbarActions.count
        let dividers = model.toolbarActions.first == .undo ? 2 : 3
        let controlsWidth = CGFloat(count * 35 + (count - 1) * 2 + dividers * 7 + 14)
        let width = min(safeArea.width, model.hasSizeParameter ? 372 : controlsWidth)
        let height: CGFloat = model.hasSizeParameter ? 76 : 42
        let gap: CGFloat = 10
        let x = max(safeArea.minX, min(safeArea.maxX - width, rect.midX - width / 2))
        let below = rect.maxY + gap
        let above = rect.minY - gap - height
        let y = below + height <= safeArea.maxY ? below : above >= safeArea.minY
            ? above : max(safeArea.minY, safeArea.maxY - height - gap)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func drawAnnotations(_ context: GraphicsContext, in rect: CGRect) {
        guard let annotations = model.annotations else { return }
        let layout = annotations.layout
        guard layout.width > 0 && layout.sx > 0 && layout.sy > 0 else { return }
        var drawing = context
        drawing.clip(to: Path(rect))
        let origin = CGPoint(x: layout.x - frame.bounds.minX, y: layout.y - frame.bounds.minY)
        drawing.translateBy(x: origin.x, y: origin.y)
        drawing.scaleBy(x: 1 / layout.sx, y: 1 / layout.sy)
        var grips = context
        grips.clip(to: Path(rect))
        var handles: [CGPoint] = []
        var roundHandles = false
        for item in annotations.items {
            let color = Color(rgb: item.rgb)
            if item.kind == KIKI_SHAPE_TEXT {
                drawing.withCGContext { annotations.drawText(of: item, in: $0) }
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
        rect.offsetBy(dx: -frame.bounds.minX, dy: -frame.bounds.minY)
    }

    private func desktopPoint(_ local: CGPoint) -> CGPoint {
        CGPoint(x: local.x + frame.bounds.minX, y: local.y + frame.bounds.minY)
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
    let onSelect: (UInt32) -> Void

    private static let swatches: [(rgb: UInt32, label: String)] = [
        (0xFF3B40, "红色"), (0xFF9500, "橙色"), (0xFFCC00, "黄色"), (0x34C759, "绿色"),
        (0x007AFF, "蓝色"), (0xAF52DE, "紫色"), (0xFFFFFF, "白色"), (0x141414, "黑色"),
    ]

    var body: some View {
        HStack(spacing: 2) {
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
    let onHover: (CGPoint?) -> Void
    let onScroll: (NSEvent, CGPoint) -> Void

    func makeNSView(context: Context) -> PointerView {
        let view = PointerView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: PointerView, context: Context) {
        view.onDrag = onDrag
        view.onHover = onHover
        view.onScroll = onScroll
    }

    final class PointerView: NSView {
        var onDrag: ((Int, CGPoint) -> Void)?
        var onHover: ((CGPoint?) -> Void)?
        var onScroll: ((NSEvent, CGPoint) -> Void)?
        private var hoverArea: NSTrackingArea?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func mouseDown(with event: NSEvent) { send(KIKI_DRAG_BEGIN, event) }
        override func mouseDragged(with event: NSEvent) { send(KIKI_DRAG_UPDATE, event) }
        override func mouseUp(with event: NSEvent) { send(KIKI_DRAG_END, event) }
        override func scrollWheel(with event: NSEvent) {
            if let point = localPoint(event) { onScroll?(event, point) }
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
