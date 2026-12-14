import AppKit
import KikiRust
import SwiftUI

@MainActor
final class CaptureEditorModel: ObservableObject {
    @Published private(set) var selection: CGRect?
    let engine: RustEngineClient
    let session: UInt64
    let frame: CaptureFrame
    let screenSize: CGSize

    init(engine: RustEngineClient, session: UInt64, frame: CaptureFrame, screenSize: CGSize) throws {
        self.engine = engine
        self.session = session
        self.frame = frame
        self.screenSize = screenSize
        try engine.attachDisplay(session: session, id: frame.displayID, size: screenSize)
    }

    func drag(_ phase: Int, point: CGPoint) {
        do {
            try engine.drag(session: session, phase: phase, point: point)
            selection = try engine.selection(session: session)
        } catch {
            if engine.cancelGesture(session: session) {
                selection = try? engine.selection(session: session)
            }
        }
    }

    func cancelGesture() -> Bool {
        guard engine.cancelGesture(session: session) else { return false }
        selection = try? engine.selection(session: session)
        return true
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
                if let selection { mask.addRect(selection) }
                context.fill(mask, with: .color(.black.opacity(0.43)), style: FillStyle(eoFill: true))
                guard let selection else { return }
                context.stroke(Path(selection), with: .color(.white.opacity(0.85)), lineWidth: 2)
                context.stroke(Path(selection), with: .color(accent), lineWidth: 1)
                for point in handles(of: selection) {
                    let grip = Path(roundedRect: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6),
                                    cornerRadius: 1)
                    context.fill(grip, with: .color(.white))
                    context.stroke(grip, with: .color(accent), lineWidth: 1)
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
            SelectionPointer(onDrag: model.drag)
            if let selection = model.selection {
                let bounds = model.displayRect(selection)
                Text("\(Int(selection.width)) × \(Int(selection.height)) px")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
                    .offset(x: max(safeArea.minX, min(bounds.minX, safeArea.maxX - 128)),
                            y: max(safeArea.minY + 4, bounds.minY - 29))
                    .allowsHitTesting(false)
            } else {
                Text("拖动框选 · Esc 退出")
                    .font(.callout)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .offset(x: safeArea.minX + 16, y: safeArea.minY + 12)
                    .allowsHitTesting(false)
            }
        }.ignoresSafeArea()
    }

    private func handles(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY)]
    }
}

private struct SelectionPointer: NSViewRepresentable {
    let onDrag: (Int, CGPoint) -> Void

    func makeNSView(context: Context) -> PointerView {
        let view = PointerView()
        view.onDrag = onDrag
        return view
    }

    func updateNSView(_ view: PointerView, context: Context) { view.onDrag = onDrag }

    final class PointerView: NSView {
        var onDrag: ((Int, CGPoint) -> Void)?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func mouseDown(with event: NSEvent) { send(KIKI_DRAG_BEGIN, event) }
        override func mouseDragged(with event: NSEvent) { send(KIKI_DRAG_UPDATE, event) }
        override func mouseUp(with event: NSEvent) { send(KIKI_DRAG_END, event) }

        private func send(_ phase: Int, _ event: NSEvent) {
            onDrag?(phase, convert(event.locationInWindow, from: nil))
        }
    }
}
