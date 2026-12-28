import AppKit
import KikiRust
import SwiftUI

struct ScrollProgress {
    let phase: Int
    let width: Int
    let height: Int
    let top: Int
    let visible: Int
    let preview: CGImage?

    init(_ update: KikiLongProgress) throws {
        let thumbnail = try update.thumbnail.map { try CaptureFrame(owning: $0) }
        preview = thumbnail?.makeImage()
        phase = Int(update.phase)
        width = Int(update.width)
        height = Int(update.height)
        top = Int(update.top)
        visible = Int(update.visible)
        guard width > 0, visible > 0, top + visible <= height else { throw EngineFailure.invalid }
    }

    var isLive: Bool { phase == KIKI_STREAM_CAPTURING || phase == KIKI_STREAM_RECOVERING }

    var message: String {
        switch phase {
        case KIKI_STREAM_CAPTURING: return "在选区内向下滚动"
        case KIKI_STREAM_RECOVERING: return "暂未对齐，请缓慢滚回预览中的位置。点完成可保留已拼部分。"
        case KIKI_STREAM_UNMATCHED: return "已保留对齐部分"
        case KIKI_STREAM_LIMIT: return "已达到长图上限"
        case KIKI_STREAM_FINISHED: return "已停止采集"
        default: return "采集中断，已保留拼接部分"
        }
    }
}

@MainActor
final class ScrollCapture: ObservableObject {
    @Published var previewOffset: CGFloat = 0
    @Published private(set) var progress: ScrollProgress?
    @Published private(set) var failure: String?
    @Published private(set) var finishing = false
    private let engine: RustEngineClient
    private let session: UInt64
    private var task: Task<Void, Never>?
    var onComplete: ((CaptureFrame) throws -> Void)?
    var onCancel: (() -> Void)?

    init(engine: RustEngineClient, session: UInt64) {
        self.engine = engine
        self.session = session
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            guard let self else { return }
            do {
                // A cancelled stream may still be detaching its callbacks on the worker.
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(6)
                while true {
                    try Task.checkCancellation()
                    do {
                        try engine.startStream(session: session)
                        break
                    } catch EngineFailure.busy where clock.now < deadline {
                        try await Task.sleep(for: .milliseconds(40))
                    }
                }
                while !Task.isCancelled {
                    if let latest = try engine.streamProgress(session: session) {
                        progress = latest
                        if !latest.isLive {
                            let requested = finishing
                            finishing = false
                            if requested { finish() }
                            return
                        }
                    }
                    try await Task.sleep(for: .milliseconds(40))
                }
            } catch EngineFailure.tooLarge {
                failure = "选区超过长图上限，请取消后缩小范围。"
            } catch is CancellationError {
                return
            } catch {
                finishing = false
                failure = "采集失败，请取消并重新框选单屏正文。"
            }
        }
    }

    func finish() {
        guard let progress, !finishing, failure == nil else { return }
        do {
            finishing = true
            if progress.isLive {
                try engine.finishStream(session: session)
            } else {
                try onComplete?(engine.streamResult(session: session))
            }
        } catch {
            finishing = false
            failure = "暂时无法读取长图，请取消后重试。"
        }
    }

    func invalidate() {
        task?.cancel()
        task = nil
        onComplete = nil
        onCancel = nil
    }

    static func panelFrame(selection: CGRect, safe: CGRect) -> CGRect {
        let width = min(212, safe.width)
        let height = min(max(selection.height, 340), 600, safe.height)
        return CGRect(x: min(safe.maxX - width, max(safe.minX, selection.maxX + 12)),
                      y: max(safe.minY, min(selection.maxY - height, safe.maxY - height)),
                      width: width, height: height)
    }
}

struct ScrollMask: View {
    let output: CGRect
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            var mask = Path(CGRect(origin: .zero, size: size))
            mask.addRect(output)
            context.fill(mask, with: .color(.black.opacity(0.43)), style: FillStyle(eoFill: true))
            context.stroke(Path(output), with: .color(.white.opacity(0.85)), lineWidth: 2)
            context.stroke(Path(output), with: .color(.kikiAccent(scheme)), lineWidth: 1)
        }
        .ignoresSafeArea()
    }
}

struct ScrollPanel: View {
    @ObservedObject var capture: ScrollCapture
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("长图预览").font(.headline)
            GeometryReader { proxy in
                if let update = capture.progress, let image = update.preview {
                    let scale = min(proxy.size.width / CGFloat(update.width), 1)
                    let height = CGFloat(update.height) * scale
                    let maximum = max(0, height - proxy.size.height)
                    ZStack(alignment: .top) {
                        Image(decorative: image, scale: 1).resizable()
                        Rectangle().strokeBorder(Color.kikiAccent(scheme), lineWidth: 2)
                            .frame(height: max(2, CGFloat(update.visible) * scale))
                            .offset(y: CGFloat(update.top) * scale)
                    }
                    .frame(width: CGFloat(update.width) * scale, height: height)
                    .offset(y: -min(maximum, capture.previewOffset))
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                    .clipped()
                    .overlay(PreviewWheel { delta in
                        capture.previewOffset = max(0, min(maximum, capture.previewOffset - delta))
                    })
                    .onChange(of: update.top, initial: true) { _, _ in
                        capture.previewOffset = min(maximum, max(0, CGFloat(update.top + update.visible / 2) * scale - proxy.size.height / 2))
                    }
                } else if capture.failure == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            if let progress = capture.progress {
                Text("\(progress.width) × \(progress.height) px").font(.caption.monospacedDigit())
            }
            Text(capture.failure ?? (capture.finishing ? "正在结束采集…" : capture.progress?.message ?? "正在准备…"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("完成") { capture.finish() }
                    .buttonStyle(.borderedProminent).tint(Color.kikiAccent(scheme))
                    .disabled(capture.progress == nil || capture.finishing || capture.failure != nil)
                Spacer()
                Button("取消") { capture.onCancel?() }
            }.controlSize(.large)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.12)))
    }
}

private struct PreviewWheel: NSViewRepresentable {
    var position: ((CGFloat) -> Void)? = nil
    let scroll: (CGFloat) -> Void
    func makeNSView(context: Context) -> WheelView { WheelView() }
    func updateNSView(_ view: WheelView, context: Context) {
        view.position = position
        view.scroll = scroll
    }

    final class WheelView: NSView {
        var position: ((CGFloat) -> Void)?
        var scroll: ((CGFloat) -> Void)?
        override var isFlipped: Bool { true }
        override func mouseDown(with event: NSEvent) { mouseDragged(with: event) }
        override func mouseDragged(with event: NSEvent) {
            position?(convert(event.locationInWindow, from: nil).y / max(1, bounds.height))
        }
        override func scrollWheel(with event: NSEvent) {
            scroll?(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 24))
        }
    }
}

// Keep fractional wheel deltas, but sample and paint the same integer rows.
struct LongViewport {
    enum Movement { case scroll(CGFloat), center(CGFloat), progress(CGFloat) }
    let document: CGSize
    let canvas: CGRect
    let navigator: CGRect
    let scale: CGFloat
    let rows: CGFloat
    private var offset: CGFloat = 0
    var top: CGFloat { offset.rounded() }
    var source: CGRect { CGRect(x: 0, y: top, width: document.width, height: rows) }

    init(document: CGSize, safe: CGRect) throws {
        let area = safe.insetBy(dx: 12, dy: 12)
        let side = min(156, area.width / 3)
        let width = area.width - side - 12
        let height = area.height - 100
        guard width >= 1, height >= 1, document.width > 0, document.height > 0 else {
            throw EngineFailure.invalid
        }
        self.document = document
        scale = min(1, width / document.width)
        rows = min(document.height, floor(height / scale))
        canvas = CGRect(x: area.minX + (width - document.width * scale) / 2, y: area.minY + 100,
                        width: document.width * scale, height: rows * scale)
        navigator = CGRect(x: area.maxX - side, y: canvas.minY, width: side, height: height)
    }

    mutating func move(_ movement: Movement) {
        let maximum = document.height - rows
        switch movement {
        case .scroll(let delta): offset -= delta / scale
        case .center(let fraction): offset = fraction * document.height - rows / 2
        case .progress(let fraction): offset = fraction * maximum
        }
        offset = min(maximum, max(0, offset))
    }

    func pixel(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - canvas.minX) / scale, y: (point.y - canvas.minY) / scale + top)
    }

    func local(_ rect: CGRect) -> CGRect {
        CGRect(x: canvas.minX + rect.minX * scale, y: canvas.minY + (rect.minY - top) * scale,
               width: rect.width * scale, height: rect.height * scale)
    }
}

struct LongNavigator: View {
    let viewport: LongViewport
    let preview: CGImage?
    let move: (LongViewport.Movement) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let document = viewport.document
        VStack(spacing: 8) {
            Text("\(Int(document.width)) × \(Int(document.height)) px")
                .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            GeometryReader { proxy in
                let height = proxy.size.height
                let width = max(1, proxy.size.width - 19)
                let scale = min(width / document.width, height / document.height)
                let thumb = min(height, max(16, height * viewport.rows / document.height))
                let travel = max(0, height - thumb)
                HStack(spacing: 5) {
                    ZStack(alignment: .top) {
                        if let preview {
                            Image(decorative: preview, scale: 1).resizable()
                        }
                        Rectangle().strokeBorder(Color.kikiAccent(scheme), lineWidth: 2)
                            .frame(height: max(2, viewport.rows * scale))
                            .offset(y: viewport.top * scale)
                    }
                    .frame(width: document.width * scale, height: document.height * scale)
                    .frame(width: width)
                    .overlay(PreviewWheel(position: { move(.center($0)) }, scroll: { move(.scroll($0)) }))
                    ZStack(alignment: .top) {
                        Capsule().fill(.secondary.opacity(0.15))
                        Capsule().fill(.secondary).frame(height: thumb)
                            .offset(y: travel * viewport.top / max(1, document.height - viewport.rows))
                    }
                    .frame(width: 7)
                    .frame(width: 14)
                    .overlay(PreviewWheel(position: { move(.progress(($0 * height - thumb / 2) / max(1, travel))) },
                                          scroll: { move(.scroll($0)) }))
                }
            }
        }
        .padding(9)
        .frame(width: viewport.navigator.width, height: viewport.navigator.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .position(x: viewport.navigator.midX, y: viewport.navigator.midY)
    }
}
