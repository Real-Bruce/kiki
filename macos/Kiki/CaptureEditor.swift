import AppKit
import KikiRust
import SwiftUI

enum CaptureAction {
    case arrow, undo, save, copy, cancel, redo, delete, fullScreen

    static let toolbar: [Self] = [.arrow, .undo, .save, .copy, .cancel]

    var label: String {
        switch self {
        case .arrow: return "箭头"
        case .undo: return "撤销（⌘Z）"
        case .save: return "保存 PNG（⌘S）"
        case .copy: return "复制（回车）"
        case .cancel: return "取消（Esc）"
        case .redo: return "重做（⇧⌘Z）"
        case .delete: return "删除标注"
        case .fullScreen: return "选择当前屏幕（F）"
        }
    }

    var icon: String {
        switch self {
        case .arrow: return "arrow.up.right"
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

@MainActor
final class CaptureEditorModel: ObservableObject {
    @Published private(set) var selection: CGRect?
    @Published private(set) var windowPreview: CGRect?
    @Published private(set) var arrows: [KikiArrow] = []
    @Published private(set) var flags = 0
    @Published private(set) var outputMessage: String?
    @Published private(set) var busy = false {
        didSet { onBusyChange?(busy) }
    }
    let engine: RustEngineClient
    let session: UInt64
    let frame: CaptureFrame
    let screenSize: CGSize
    var moveSelection = false
    var chooseSavePath: (() async -> String?)?
    var onClose: (() -> Void)?
    var onBusyChange: ((Bool) -> Void)?
    private var outputTask: Task<Void, Never>?

    init(engine: RustEngineClient, session: UInt64, frame: CaptureFrame, screenSize: CGSize) throws {
        self.engine = engine
        self.session = session
        self.frame = frame
        self.screenSize = screenSize
        try engine.attachDisplay(session: session, id: frame.displayID, size: screenSize)
    }

    func drag(_ phase: Int, point: CGPoint) {
        guard !busy else { return }
        do {
            if phase == KIKI_DRAG_BEGIN {
                outputMessage = nil
                windowPreview = nil
            }
            try engine.drag(session: session, phase: phase, point: point, moveSelection: moveSelection)
            try refresh()
            if phase == KIKI_DRAG_END { hover(at: point) }
        } catch {
            _ = cancelGesture()
            outputMessage = "操作未完成，请重试。"
        }
    }

    func hover(at point: CGPoint?) {
        guard !busy else { return }
        let target = point.flatMap { try? engine.hoveredWindow(session: session, at: $0) }
        if target != windowPreview { windowPreview = target }
    }

    func cancelGesture() -> Bool {
        guard engine.cancelGesture(session: session) else { return false }
        try? refresh()
        return true
    }

    private func refresh() throws {
        selection = try engine.selection(session: session)
        (arrows, flags) = try engine.arrows(session: session)
    }

    func perform(_ action: CaptureAction) {
        guard !busy else { return }
        if action == .cancel {
            if !cancelGesture() { onClose?() }
            return
        }
        guard flags & KIKI_DRAG_ACTIVE == 0 else { return }
        if action == .copy || action == .save {
            if selection != nil { startOutput(action) }
            return
        }
        let command: Int
        switch action {
        case .arrow: command = KIKI_ARROW
        case .undo: command = KIKI_UNDO
        case .redo: command = KIKI_REDO
        case .delete: command = KIKI_DELETE
        case .fullScreen: command = KIKI_FULL_SCREEN
        default: return
        }
        do {
            try engine.edit(session: session, action: command)
            try refresh()
            if action == .fullScreen { windowPreview = nil }
        } catch {
            outputMessage = "操作未完成，请重试。"
        }
    }

    func invalidate() { outputTask?.cancel() }

    private func startOutput(_ action: CaptureAction) {
        busy = true
        outputMessage = nil
        outputTask = Task { @MainActor in
            defer {
                busy = false
                outputTask = nil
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
                let export = try engine.export(session: session)
                let png = try await Task.detached(priority: .userInitiated) {
                    let png = try export.encode()
                    if let path { try png.save(to: path) }
                    return png
                }.value
                try Task.checkCancellation()
                if action == .copy { try png.publish() }
                onClose?()
            } catch is CancellationError {
                return
            } catch {
                outputMessage = action == .save ? "保存失败，可重试或选择其他位置。" : "复制失败，请重试。"
            }
        }
    }

    func displayRect(_ rect: CGRect) -> CGRect {
        let x = screenSize.width / CGFloat(frame.width)
        let y = screenSize.height / CGFloat(frame.height)
        return CGRect(x: rect.minX * x, y: rect.minY * y, width: rect.width * x, height: rect.height * y)
    }
}

struct CaptureEditor: View {
    @ObservedObject var model: CaptureEditorModel
    @Environment(\.colorScheme) private var colorScheme
    let image: CGImage
    let safeArea: CGRect

    private var accent: Color {
        colorScheme == .dark ? Color(red: 160 / 255, green: 206 / 255, blue: 187 / 255)
                             : Color(red: 54 / 255, green: 95 / 255, blue: 86 / 255)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(width: model.screenSize.width, height: model.screenSize.height)
                .accessibilityLabel("冻结的屏幕画面")
            Canvas { context, size in
                var mask = Path(CGRect(origin: .zero, size: size))
                let selection = model.selection.map(model.displayRect)
                let preview = model.windowPreview.map(model.displayRect)
                if let rect = model.selection { drawArrows(context, in: rect) }
                if let visible = selection ?? preview { mask.addRect(visible) }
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
            }.allowsHitTesting(false).accessibilityHidden(true)
            SelectionPointer(onDrag: model.drag, onHover: model.hover)
            if let selection = model.selection {
                let bounds = model.displayRect(selection)
                let toolbar = toolbarFrame(around: bounds)
                let labelY = max(safeArea.minY + 4, bounds.minY - 29)
                Text("\(Int(selection.width)) × \(Int(selection.height)) px")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
                    .offset(x: max(safeArea.minX, min(bounds.minX, safeArea.maxX - 128)),
                            y: (toolbar.minY - 23...toolbar.maxY).contains(labelY)
                                ? max(safeArea.minY + 4, bounds.minY + 4) : labelY)
                    .allowsHitTesting(false)
                if model.flags & KIKI_DRAG_ACTIVE == 0 {
                    toolbarView.frame(width: toolbar.width, height: toolbar.height)
                        .position(x: toolbar.midX, y: toolbar.midY)
                }
                if let message = model.outputMessage {
                    Text(message)
                        .font(.callout)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                        .position(x: safeArea.midX, y: safeArea.minY + 35)
                        .allowsHitTesting(false)
                }
            } else {
                Text("单击选窗 · 拖动框选 · F 选整屏 · Esc 退出")
                    .font(.callout)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .offset(x: safeArea.minX + 16, y: safeArea.minY + 12)
                    .allowsHitTesting(false)
            }
        }.ignoresSafeArea()
    }

    private var toolbarView: some View {
        HStack(spacing: 2) {
            ForEach(CaptureAction.toolbar, id: \.self) { action in
                if action == .save || action == .cancel {
                    Divider().frame(height: 18).padding(.horizontal, 2)
                }
                Button { model.perform(action) } label: {
                    Image(systemName: action.icon)
                        .frame(width: 35, height: 32)
                        .contentShape(Rectangle())
                        .background {
                            if action == .arrow, model.flags & KIKI_ARROW_ACTIVE != 0 {
                                RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.22))
                            }
                        }
                }
                .buttonStyle(.plain)
                .disabled(model.busy || (action == .undo && model.flags & KIKI_CAN_UNDO == 0))
                .accessibilityLabel(action.label)
                .help(action.label)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
    }

    private func toolbarFrame(around rect: CGRect) -> CGRect {
        let width: CGFloat = 207
        let height: CGFloat = 42
        let gap: CGFloat = 10
        let x = max(safeArea.minX, min(safeArea.maxX - width, rect.midX - width / 2))
        let below = rect.maxY + gap
        let above = rect.minY - gap - height
        let y = below + height <= safeArea.maxY ? below : above >= safeArea.minY
            ? above : max(safeArea.minY, safeArea.maxY - height - gap)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func drawArrows(_ context: GraphicsContext, in rect: CGRect) {
        var drawing = context
        drawing.scaleBy(x: model.screenSize.width / CGFloat(model.frame.width),
                        y: model.screenSize.height / CGFloat(model.frame.height))
        drawing.clip(to: Path(rect))
        for arrow in model.arrows {
            let color = Color(red: Double((arrow.rgb >> 16) & 255) / 255,
                              green: Double((arrow.rgb >> 8) & 255) / 255, blue: Double(arrow.rgb & 255) / 255)
            let shaft = Path { path in path.move(to: arrow.start.point); path.addLine(to: arrow.stem.point) }
            drawing.stroke(shaft, with: .color(color), lineWidth: arrow.width)
            let head = Path { path in
                path.move(to: arrow.tip.point)
                path.addLine(to: arrow.left.point)
                path.addLine(to: arrow.right.point)
                path.closeSubpath()
            }
            drawing.fill(head, with: .color(color))
            if arrow.selected != 0 {
                for point in [arrow.start.point, arrow.tip.point] {
                    let grip = Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
                    drawing.fill(grip, with: .color(accent))
                    drawing.stroke(grip, with: .color(.white), lineWidth: 1.5)
                }
            }
        }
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

private struct SelectionPointer: NSViewRepresentable {
    let onDrag: (Int, CGPoint) -> Void
    let onHover: (CGPoint?) -> Void

    func makeNSView(context: Context) -> PointerView {
        let view = PointerView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: PointerView, context: Context) {
        view.onDrag = onDrag
        view.onHover = onHover
    }

    final class PointerView: NSView {
        var onDrag: ((Int, CGPoint) -> Void)?
        var onHover: ((CGPoint?) -> Void)?
        private var hoverArea: NSTrackingArea?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func mouseDown(with event: NSEvent) { send(KIKI_DRAG_BEGIN, event) }
        override func mouseDragged(with event: NSEvent) { send(KIKI_DRAG_UPDATE, event) }
        override func mouseUp(with event: NSEvent) { send(KIKI_DRAG_END, event) }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverArea { removeTrackingArea(hoverArea) }
            let area = NSTrackingArea(rect: .zero,
                options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved],
                owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverArea = area
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseMoved(with event: NSEvent) { onHover?(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { onHover?(nil) }

        private func send(_ phase: Int, _ event: NSEvent) {
            onDrag?(phase, convert(event.locationInWindow, from: nil))
        }
    }
}
