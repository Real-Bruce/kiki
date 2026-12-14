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
    @Published private(set) var layout = KikiRenderLayout()
    @Published private(set) var controlDisplay: UInt32
    @Published private(set) var flags = 0
    @Published private(set) var outputMessage: String?
    @Published private(set) var busy = false {
        didSet { onBusyChange?(busy) }
    }
    let engine: RustEngineClient
    let session: UInt64
    let frames: [CaptureFrame]
    private var hoverDisplay: UInt32?
    var moveSelection = false
    var chooseSavePath: (() async -> String?)?
    var onClose: (() -> Void)?
    var onBusyChange: ((Bool) -> Void)?
    private var outputTask: Task<Void, Never>?

    init(engine: RustEngineClient, session: UInt64, frames: [CaptureFrame], initialDisplay: UInt32) {
        self.engine = engine
        self.session = session
        self.frames = frames
        controlDisplay = initialDisplay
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
            if phase == KIKI_DRAG_END {
                if let selection {
                    let underPointer = frames.first { $0.bounds.contains(point) && $0.bounds.intersects(selection) }
                    let intersecting = frames.first { $0.bounds.intersects(selection) }
                    if let host = underPointer ?? intersecting { controlDisplay = host.displayID }
                } else if let display = frames.first(where: { $0.bounds.contains(point) }) {
                    hover(at: point, display: display.displayID)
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
        try? refresh()
        return true
    }

    private func refresh() throws {
        selection = try engine.selection(session: session)
        (arrows, flags, layout) = try engine.arrows(session: session)
    }

    func perform(_ action: CaptureAction, display: UInt32? = nil) {
        guard !busy else { return }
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
        colorScheme == .dark ? Color(red: 160 / 255, green: 206 / 255, blue: 187 / 255)
                             : Color(red: 54 / 255, green: 95 / 255, blue: 86 / 255)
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
                if let selection { drawArrows(context, in: selection) }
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
                onHover: { point in model.hover(at: point.map(desktopPoint), display: frame.displayID) }
            )
            if model.controlDisplay == frame.displayID, let selection = model.selection,
               selection.intersects(frame.bounds) {
                let bounds = localRect(selection.intersection(frame.bounds))
                let toolbar = toolbarFrame(around: bounds)
                let labelY = max(safeArea.minY + 4, bounds.minY - 29)
                Text("\(model.layout.width) × \(model.layout.height) px")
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
            } else if model.controlDisplay == frame.displayID && model.selection == nil {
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
        let layout = model.layout
        guard layout.width > 0 && layout.sx > 0 && layout.sy > 0 else { return }
        var drawing = context
        drawing.clip(to: Path(rect))
        drawing.translateBy(x: layout.x - frame.bounds.minX, y: layout.y - frame.bounds.minY)
        drawing.scaleBy(x: 1 / layout.sx, y: 1 / layout.sy)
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
