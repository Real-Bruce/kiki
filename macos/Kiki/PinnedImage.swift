import AppKit
import SwiftUI

struct PinnedImageLayout {
    let pixels: CGSize
    let backingScale: CGFloat
    let zoom: CGFloat

    init(pixels: CGSize, backingScale: CGFloat, visible: CGSize, requestedZoom: CGFloat? = nil) {
        self.pixels = pixels
        self.backingScale = backingScale
        let fit = min(1, visible.width * backingScale / pixels.width, visible.height * backingScale / pixels.height)
        // Bound the window's backing bitmap even when an original spans several displays.
        let upper = min(4, 8192 / max(pixels.width, pixels.height), sqrt(33_554_432 / (pixels.width * pixels.height)))
        zoom = min(upper, max(min(0.01, fit), requestedZoom ?? fit))
    }

    var imageSize: CGSize {
        CGSize(width: pixels.width * zoom / backingScale, height: pixels.height * zoom / backingScale)
    }

    var windowSize: CGSize {
        CGSize(width: max(108, imageSize.width), height: max(40, imageSize.height))
    }

    func frame(centeredAt point: CGPoint, inside visible: CGRect) -> CGRect {
        let size = windowSize
        return CGRect(
            x: max(visible.minX, min(point.x - size.width / 2, visible.maxX - size.width)),
            y: max(visible.minY, min(point.y - size.height / 2, visible.maxY - size.height)),
            width: size.width, height: size.height
        )
    }

    func frame(after oldLayout: Self, from oldFrame: CGRect, around point: CGPoint, in visible: CGRect) -> CGRect {
        let size = windowSize
        let oldSize = oldLayout.imageSize
        let newSize = imageSize
        let x = point.x - (point.x - oldFrame.midX) * newSize.width / oldSize.width - size.width / 2
        let y = point.y - (point.y - oldFrame.midY) * newSize.height / oldSize.height - size.height / 2
        let reachableWidth = min(108, size.width, visible.width)
        let reachableHeight = min(40, size.height, visible.height)
        return CGRect(
            x: max(visible.minX + reachableWidth - size.width, min(x, visible.maxX - reachableWidth)),
            y: max(visible.minY + reachableHeight - size.height, min(y, visible.maxY - reachableHeight)),
            width: size.width, height: size.height
        )
    }
}

@MainActor
final class PinnedImages: ObservableObject {
    @Published private var windows: [UUID: PinnedImagePanel] = [:]
    var isEmpty: Bool { windows.isEmpty }

    func show(_ image: CGImage, centeredAt center: CGPoint, on screen: NSScreen, outputTasks: OutputTasks,
              chooseDestination: @escaping (NSWindow) async -> ScreenshotSaveDestination?,
              onSaved: @escaping (URL) -> Void) throws {
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        guard image.width > 0, image.height > 0, !visible.isEmpty else { throw EngineFailure.failed }
        let id = UUID()
        let panel = PinnedImagePanel(image: image, center: center, backingScale: screen.backingScaleFactor,
                                     visible: visible, outputTasks: outputTasks,
                                     chooseDestination: chooseDestination, onSaved: onSaved)
        panel.onClosed = { [weak self] in self?.windows.removeValue(forKey: id) }
        windows[id] = panel
        panel.orderFrontRegardless()
        guard panel.isVisible else {
            panel.close()
            throw EngineFailure.failed
        }
    }

    func closeAll() {
        for window in Array(windows.values) { window.close() }
    }
}

private enum PinAction: CaseIterable {
    case copy, save, close

    var label: String {
        switch self {
        case .copy: return "复制（⌘C）"
        case .save: return "保存（⌘S）"
        case .close: return "关闭（Esc / ⌘W）"
        }
    }

    var symbol: String {
        switch self {
        case .copy: return "square.on.square"
        case .save: return "square.and.arrow.down"
        case .close: return "xmark"
        }
    }
}

@MainActor
private final class PinnedImageContent: ObservableObject {
    let image: CGImage
    @Published var layout: PinnedImageLayout
    @Published var hovered = false
    @Published var busy = false
    @Published var notice: String?
    @Published var toolbarOffset = CGSize.zero

    init(image: CGImage, layout: PinnedImageLayout) {
        self.image = image
        self.layout = layout
    }
}

@MainActor
final class PinnedImagePanel: NSPanel, NSWindowDelegate {
    private let content: PinnedImageContent
    private let chooseDestination: (NSWindow) async -> ScreenshotSaveDestination?
    private let onSaved: (URL) -> Void
    private let outputTasks: OutputTasks
    private var outputTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    var onClosed: (() -> Void)?

    init(image: CGImage, center: CGPoint, backingScale: CGFloat, visible: CGRect, outputTasks: OutputTasks,
         chooseDestination: @escaping (NSWindow) async -> ScreenshotSaveDestination?, onSaved: @escaping (URL) -> Void) {
        let pixels = CGSize(width: image.width, height: image.height)
        let layout = PinnedImageLayout(pixels: pixels, backingScale: backingScale, visible: visible.size)
        let initialFrame = layout.frame(centeredAt: center, inside: visible)
        content = PinnedImageContent(image: image, layout: layout)
        self.chooseDestination = chooseDestination
        self.onSaved = onSaved
        self.outputTasks = outputTasks
        // The screen-taking convenience initializer redispatches to the subclass's window initializer.
        super.init(contentRect: initialFrame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "kiki 贴图"
        isReleasedWhenClosed = false
        isRestorable = false
        isMovable = true
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        canHide = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        delegate = self
        let host = PinnedImageHost(rootView: PinnedImageView(content: content) { [weak self] in self?.perform($0) })
        host.sizingOptions = []
        contentView = host
        setFrame(initialFrame, display: false)
        updateToolbarPosition()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard attachedSheet == nil,
              event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": perform(.copy)
        case "s": perform(.save)
        case "w": perform(.close)
        case "0": resize(zoom: 1, around: CGPoint(x: frame.midX, y: frame.midY), showPercent: true)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, attachedSheet == nil { perform(.close) }
        else { super.keyDown(with: event) }
    }

    override func sendEvent(_ event: NSEvent) {
        guard attachedSheet == nil else {
            super.sendEvent(event)
            return
        }
        let multiplier: CGFloat
        switch event.type {
        case .scrollWheel:
            let delta = event.scrollingDeltaY
            guard event.momentumPhase.isEmpty, delta.isFinite, abs(delta) > abs(event.scrollingDeltaX) else { return }
            multiplier = event.hasPreciseScrollingDeltas
                ? exp(max(-1, min(1, delta / 120)))
                : (delta > 0 ? 1.1 : 1 / 1.1)
        case .magnify:
            guard event.magnification.isFinite else { return }
            multiplier = max(0.1, 1 + event.magnification)
        default:
            super.sendEvent(event)
            return
        }
        let pointer = convertPoint(toScreen: event.locationInWindow)
        resize(zoom: content.layout.zoom * multiplier, around: pointer, showPercent: true)
    }

    override func close() {
        outputTask?.cancel()
        noticeTask?.cancel()
        if let sheet = attachedSheet { endSheet(sheet, returnCode: .cancel) }
        super.close()
    }

    func windowWillClose(_ notification: Notification) { onClosed?() }

    func windowDidMove(_ notification: Notification) { updateToolbarPosition() }

    func windowDidChangeScreen(_ notification: Notification) { updateBackingScale() }

    func windowDidChangeBackingProperties(_ notification: Notification) { updateBackingScale() }

    private func updateBackingScale() {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        resize(zoom: content.layout.zoom, around: center, showPercent: false)
    }

    private func updateToolbarPosition() {
        guard let screen else { return }
        let visible = frame.intersection(screen.visibleFrame)
        guard !visible.isEmpty else { return }
        let offset = CGSize(width: frame.maxX - visible.maxX, height: frame.maxY - visible.maxY)
        if offset != content.toolbarOffset { content.toolbarOffset = offset }
    }

    private func resize(zoom: CGFloat, around point: CGPoint, showPercent: Bool) {
        guard let screen = screen ?? NSScreen.main else { return }
        let previous = content.layout
        let visible = screen.visibleFrame
        let layout = PinnedImageLayout(pixels: previous.pixels, backingScale: screen.backingScaleFactor,
                                       visible: visible.size, requestedZoom: zoom)
        if layout.zoom != previous.zoom || layout.backingScale != previous.backingScale {
            content.layout = layout
            let newFrame = layout.frame(after: previous, from: frame, around: point, in: visible)
            setFrame(newFrame, display: true)
        } else if frame.intersection(visible).isEmpty {
            setFrame(layout.frame(centeredAt: CGPoint(x: visible.midX, y: visible.midY), inside: visible), display: true)
        }
        updateToolbarPosition()
        if showPercent { showNotice("\(max(1, Int((layout.zoom * 100).rounded())))%", transient: true) }
    }

    private func perform(_ action: PinAction) {
        if action == .close { close(); return }
        guard outputTask == nil else { return }
        content.busy = true
        showNotice(nil)
        outputTask = outputTasks.start { [weak self] in
            guard let self else { return }
            defer { outputTask = nil; content.busy = false }
            do {
                try Task.checkCancellation()
                let destination: ScreenshotSaveDestination?
                if action == .save {
                    guard let selected = await chooseDestination(self) else { return }
                    destination = selected
                } else {
                    destination = nil
                }
                try Task.checkCancellation()
                let image = content.image
                let clipboard = try await Task.detached(priority: .userInitiated) {
                    try image.prepareOutput(to: destination)
                }.value
                try Task.checkCancellation()
                try clipboard?.publish()
                if let destination { onSaved(destination.url.deletingLastPathComponent()) }
                showNotice(action == .save ? "已保存" : "已复制", transient: true)
            } catch is CancellationError {
                return
            } catch {
                showNotice(action == .save ? "保存失败" : "复制失败")
            }
        }
    }

    private func showNotice(_ text: String?, transient: Bool = false) {
        noticeTask?.cancel()
        noticeTask = nil
        content.notice = text
        if transient {
            noticeTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.content.notice = nil
            }
        }
    }
}

private struct PinnedImageView: View {
    @ObservedObject var content: PinnedImageContent
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let onAction: (PinAction) -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(decorative: content.image, scale: 1)
                .resizable().interpolation(.high)
                .frame(width: content.layout.imageSize.width, height: content.layout.imageSize.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if content.layout.imageSize != content.layout.windowSize {
                        RoundedRectangle(cornerRadius: 6).fill(.regularMaterial)
                    }
                }
                .accessibilityLabel("置顶截图")
            PinnedDragSurface().accessibilityHidden(true)
            if content.hovered {
                HStack(spacing: 2) {
                    ForEach(PinAction.allCases, id: \.self) { action in
                        Button { onAction(action) } label: {
                            Image(systemName: action.symbol)
                                .font(.system(size: 12))
                                .frame(width: 27, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.primary)
                        .disabled(content.busy && action != .close)
                        .accessibilityLabel(action.label)
                        .help(action.label)
                    }
                }
                .padding(3)
                .background {
                    if reduceTransparency { Capsule().fill(.background) }
                    else { Capsule().fill(.regularMaterial) }
                }
                .overlay { Capsule().strokeBorder(.primary.opacity(0.14)).allowsHitTesting(false) }
                .padding(.top, content.toolbarOffset.height + 5)
                .padding(.trailing, content.toolbarOffset.width + 5)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("kiki 贴图")
        .accessibilityAction(named: Text("复制")) { onAction(.copy) }
        .accessibilityAction(named: Text("保存")) { onAction(.save) }
        .accessibilityAction(named: Text("关闭")) { onAction(.close) }
        .overlay(alignment: .bottom) {
            if let notice = content.notice {
                Text(notice).font(.caption.monospacedDigit())
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.regularMaterial, in: Capsule()).padding(5)
                    .allowsHitTesting(false)
            }
        }
    }
}

private final class PinnedImageHost: NSHostingView<PinnedImageView> {
    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { rootView.content.hovered = true }
    override func mouseExited(with event: NSEvent) { rootView.content.hovered = false }
}

private struct PinnedDragSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
}
