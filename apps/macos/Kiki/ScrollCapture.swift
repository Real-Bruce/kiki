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

    var message: String {
        switch phase {
        case KIKI_STREAM_CAPTURING: return "在选区内向下滚动"
        case KIKI_STREAM_UNMATCHED: return "无法对齐，已保留拼接部分"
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
    var onComplete: ((CaptureFrame) -> Void)?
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
                try engine.startStream(session: session)
                while !Task.isCancelled {
                    if let latest = try engine.streamProgress(session: session) {
                        progress = latest
                        if latest.phase != KIKI_STREAM_CAPTURING {
                            let requested = finishing
                            finishing = false
                            if requested && latest.phase == KIKI_STREAM_FINISHED { finish() }
                            return
                        }
                    }
                    try await Task.sleep(for: .milliseconds(40))
                }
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
            if progress.phase == KIKI_STREAM_CAPTURING {
                try engine.finishStream(session: session)
            } else {
                onComplete?(try engine.streamResult(session: session))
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
    let scroll: (CGFloat) -> Void
    func makeNSView(context: Context) -> WheelView { WheelView() }
    func updateNSView(_ view: WheelView, context: Context) { view.scroll = scroll }

    final class WheelView: NSView {
        var scroll: ((CGFloat) -> Void)?
        override func scrollWheel(with event: NSEvent) {
            scroll?(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 24))
        }
    }
}
