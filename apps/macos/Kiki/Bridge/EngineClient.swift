import CoreGraphics
import Foundation
import KikiRust

struct CaptureShortcut: Equatable {
    static let standard = Self(keyCode: 18, modifiers: 1 << 12)
    let keyCode: UInt32
    let modifiers: UInt32
}

enum EngineFailure: Error, Equatable {
    case invalid, busy, stale, noPermission, shortcutUnavailable, tooLarge, unsupportedCaptureColor, failed

    static func check(_ status: KikiStatus) throws {
        switch Int(status) {
        case KIKI_OK: return
        case KIKI_INVALID: throw Self.invalid
        case KIKI_BUSY: throw Self.busy
        case KIKI_STALE: throw Self.stale
        case KIKI_NO_PERMISSION: throw Self.noPermission
        case KIKI_HOTKEY_UNAVAILABLE: throw Self.shortcutUnavailable
        case KIKI_TOO_LARGE: throw Self.tooLarge
        case KIKI_UNSUPPORTED_CAPTURE_COLOR: throw Self.unsupportedCaptureColor
        default: throw Self.failed
        }
    }
}

final class CaptureAnnotations {
    private let handle: OpaquePointer
    private let view: KikiAnnotationsView
    let items: [KikiAnnotation]

    init(owning handle: OpaquePointer, view: KikiAnnotationsView) {
        self.handle = handle
        self.view = view
        items = Array(UnsafeBufferPointer(start: view.items, count: view.count))
    }

    deinit { kiki_annotations_release(handle) }

    var layout: KikiRenderLayout { view.layout }
    var flags: Int { Int(view.flags) }
    var width: Int { Int(view.width) }
    var textSize: Int { Int(view.text_size) }
    var mosaicSize: Int { Int(view.mosaic_size) }
    var sequenceSize: Int { Int(view.sequence_size) }
    var nextSequence: Int { Int(view.next_sequence) }
    var rgb: UInt32 { view.rgb }

    func drawText(of item: KikiAnnotation, in context: CGContext) {
        withExtendedLifetime(self) {
            _ = kiki_annotations_draw_text(handle, item.text_index, Unmanaged.passUnretained(context).toOpaque())
        }
    }

    func drawSequence(at index: Int, in context: CGContext) {
        withExtendedLifetime(self) {
            _ = kiki_annotations_draw_sequence(handle, index, Unmanaged.passUnretained(context).toOpaque())
        }
    }

    func withVertices<T>(of item: KikiAnnotation, _ body: (UnsafeBufferPointer<KikiVertex>) -> T) -> T {
        withExtendedLifetime(self) {
            guard item.first >= 0, item.count > 0, item.count <= view.vertex_count,
                  item.first <= view.vertex_count - item.count, let vertices = view.vertices else {
                return body(UnsafeBufferPointer(start: nil, count: 0))
            }
            return body(UnsafeBufferPointer(start: vertices.advanced(by: item.first), count: item.count))
        }
    }
}

struct CaptureTextDraft {
    let id = UUID()
    let origin: CGPoint
    let width: Double
    let height: Double
    let fontSize: Double
    let rgb: UInt32
    let content: String
}

final class CaptureFrame {
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.union(
        CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
    )

    let width: Int
    let height: Int
    let rowBytes: Int
    let displayID: UInt32
    let bounds: CGRect
    let rotation: Double
    private let handle: OpaquePointer
    private let bytes: UnsafePointer<UInt8>
    private let length: Int
    @MainActor private var mosaicThumbnails: [(tileWidth: Int, tileHeight: Int, preview: MosaicPreview)] = []

    init(owning handle: OpaquePointer) throws {
        var view = KikiFrameView()
        do {
            try EngineFailure.check(kiki_frame_view(handle, &view))
            guard let bytes = view.bytes else { throw EngineFailure.invalid }
            self.bytes = bytes
        } catch {
            kiki_frame_release(handle)
            throw error
        }
        self.handle = handle
        length = view.length
        width = Int(view.width)
        height = Int(view.height)
        rowBytes = Int(view.row_bytes)
        displayID = view.display_id
        bounds = CGRect(x: view.x, y: view.y, width: view.point_width, height: view.point_height)
        rotation = view.rotation
    }

    deinit { kiki_frame_release(handle) }

    func makeImage() -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let owner = Unmanaged.passRetained(self)
        guard let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: bytes, size: length,
                                             releaseData: { context, _, _ in
            if let context { Unmanaged<CaptureFrame>.fromOpaque(context).release() }
        }) else {
            owner.release()
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: rowBytes, space: colorSpace, bitmapInfo: Self.bitmapInfo,
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    @MainActor
    func mosaicThumbnail(grain: Double, outputScale: CGSize) -> MosaicPreview? {
        let nativeX = Double(width) / bounds.width
        let nativeY = Double(height) / bounds.height
        // Bound the thumbnail work even on Retina screens at the smallest grain size.
        let limit = 256
        let tileWidth = max((width + limit - 1) / limit, Int((grain * nativeX / outputScale.width).rounded()))
        let tileHeight = max((height + limit - 1) / limit, Int((grain * nativeY / outputScale.height).rounded()))
        if let cached = mosaicThumbnails.first(where: { $0.tileWidth == tileWidth && $0.tileHeight == tileHeight }) {
            return cached.preview
        }

        let columns = (width + tileWidth - 1) / tileWidth
        let rows = (height + tileHeight - 1) / tileHeight
        let stride = columns * 4
        var pixels = [UInt8](repeating: 0, count: rows * stride)
        for row in 0..<rows {
            let y = row * tileHeight
            let visibleHeight = min(tileHeight, height - y)
            let upper = (y + visibleHeight / 4) * rowBytes
            let lower = (y + visibleHeight - 1 - visibleHeight / 4) * rowBytes
            for column in 0..<columns {
                let x = column * tileWidth
                let visibleWidth = min(tileWidth, width - x)
                let left = (x + visibleWidth / 4) * 4
                let right = (x + visibleWidth - 1 - visibleWidth / 4) * 4
                let destination = row * stride + column * 4
                // Four samples approximate each tile; the frozen channels are premultiplied BGRA.
                for channel in 0..<4 {
                    let sum = Int(bytes[upper + left + channel]) + Int(bytes[upper + right + channel])
                        + Int(bytes[lower + left + channel]) + Int(bytes[lower + right + channel])
                    pixels[destination + channel] = UInt8((sum + 2) / 4)
                }
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: stride, space: space, bitmapInfo: Self.bitmapInfo, provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        // The last row and column are clipped by the display canvas instead of shrinking every tile.
        let preview = MosaicPreview(image: image, bounds: CGRect(x: 0, y: 0,
            width: Double(columns * tileWidth) / nativeX, height: Double(rows * tileHeight) / nativeY))
        if mosaicThumbnails.count == 8 { mosaicThumbnails.removeFirst() }
        mosaicThumbnails.append((tileWidth, tileHeight, preview))
        return preview
    }
}

@MainActor
protocol EngineClient: AnyObject {
    func hasPermission() -> Bool
    func requestPermission() -> Bool
    func loadShortcut() -> CaptureShortcut
    func setShortcut(_ shortcut: CaptureShortcut, handler: @escaping KikiHotkeyCallback) throws
    func beginCapture() throws -> UInt64
    func takeDesktop(session: UInt64) throws -> [CaptureFrame]?
    func cancel(session: UInt64)
    func close()
}

@MainActor
final class RustEngineClient: EngineClient {
    private var handle: OpaquePointer?

    init() throws {
        guard kiki_abi_version() == 17, let handle = kiki_engine_create() else { throw EngineFailure.failed }
        self.handle = handle
    }

    deinit { kiki_engine_destroy(handle) }

    func close() {
        kiki_engine_destroy(handle)
        handle = nil
    }

    func hasPermission() -> Bool { kiki_screen_permission() == KIKI_OK }

    func requestPermission() -> Bool { kiki_request_screen_permission() == KIKI_OK }

    func loadShortcut() -> CaptureShortcut {
        var result = KikiShortcut()
        guard kiki_load_shortcut(&result) == KIKI_OK else { return .standard }
        return CaptureShortcut(keyCode: result.key_code, modifiers: result.modifiers)
    }

    func setShortcut(_ shortcut: CaptureShortcut, handler: @escaping KikiHotkeyCallback) throws {
        let value = KikiShortcut(key_code: shortcut.keyCode, modifiers: shortcut.modifiers)
        try EngineFailure.check(kiki_engine_set_shortcut(handle, value, handler))
    }

    func beginCapture() throws -> UInt64 {
        var session: UInt64 = 0
        try EngineFailure.check(kiki_engine_begin_capture(handle, &session))
        return session
    }

    func takeDesktop(session: UInt64) throws -> [CaptureFrame]? {
        var desktop: OpaquePointer?
        let status = kiki_engine_take_desktop(handle, session, &desktop)
        if status == KIKI_PENDING { return nil }
        try EngineFailure.check(status)
        guard let desktop else { throw EngineFailure.failed }
        defer { kiki_desktop_release(desktop) }
        let count = kiki_desktop_count(desktop)
        guard (1...16).contains(count) else { throw EngineFailure.failed }
        return try (0..<count).map { index in
            var frame: OpaquePointer?
            try EngineFailure.check(kiki_desktop_frame(desktop, index, &frame))
            guard let frame else { throw EngineFailure.failed }
            return try CaptureFrame(owning: frame)
        }
    }

    func cancel(session: UInt64) { _ = kiki_engine_cancel(handle, session) }

    func enterLongCapture(session: UInt64, reference: Bool) throws -> KikiLongSetup {
        var setup = KikiLongSetup()
        try EngineFailure.check(kiki_engine_enter_long(handle, session, reference ? 1 : 0, &setup))
        return setup
    }

    func selectLongRegion(session: UInt64, rect: CGRect) throws -> KikiLongSetup {
        let area = KikiSelection(left: rect.minX, top: rect.minY, right: rect.maxX, bottom: rect.maxY)
        var setup = KikiLongSetup()
        try EngineFailure.check(kiki_engine_select_long(handle, session, area, &setup))
        return setup
    }

    func startStream(session: UInt64) throws {
        try EngineFailure.check(kiki_engine_start_stream(handle, session))
    }

    func finishStream(session: UInt64) throws {
        try EngineFailure.check(kiki_engine_finish_stream(handle, session))
    }

    func streamProgress(session: UInt64) throws -> ScrollProgress? {
        var update = KikiLongProgress()
        let status = kiki_engine_stream_progress(handle, session, &update)
        if status == KIKI_PENDING { return nil }
        try EngineFailure.check(status)
        return try ScrollProgress(update)
    }

    func streamResult(session: UInt64) throws -> CaptureFrame {
        var frame: OpaquePointer?
        try EngineFailure.check(kiki_engine_stream_result(handle, session, &frame))
        guard let frame else { throw EngineFailure.failed }
        return try CaptureFrame(owning: frame)
    }

    func attachDisplay(session: UInt64, id: UInt32, size: CGSize) throws {
        try EngineFailure.check(kiki_engine_attach_display(handle, session, id, size.width, size.height))
    }

    func drag(session: UInt64, phase: Int, point: CGPoint, moveSelection: Bool = false) throws {
        try EngineFailure.check(kiki_engine_drag(handle, session, UInt32(phase), point.x, point.y,
                                                moveSelection ? 1 : 0))
    }

    func selection(session: UInt64) throws -> CGRect? {
        var rect = KikiSelection()
        try EngineFailure.check(kiki_engine_selection(handle, session, &rect))
        return rect.bounds
    }

    func hoveredWindow(session: UInt64, at point: CGPoint) throws -> CGRect? {
        var rect = KikiSelection()
        try EngineFailure.check(kiki_engine_hover(handle, session, point.x, point.y, &rect))
        return rect.bounds
    }

    func pickSample(session: UInt64, at point: CGPoint) throws -> KikiPickSample? {
        var sample = KikiPickSample()
        let status = kiki_engine_pick_sample(handle, session, point.x, point.y, &sample)
        if status == KIKI_PENDING { return nil }
        try EngineFailure.check(status)
        return sample
    }

    func cancelGesture(session: UInt64) -> Bool {
        var changed: UInt8 = 0
        return kiki_engine_cancel_gesture(handle, session, &changed) == KIKI_OK && changed != 0
    }

    func edit(session: UInt64, action: Int, display: UInt32 = 0) throws {
        try EngineFailure.check(kiki_engine_edit(handle, session, UInt32(action), display))
    }

    func applyCapturePreferences(session: UInt64, _ preferences: ScreenshotPreferences, longImage: Bool = false) throws {
        let native = KikiCapturePreferences(rgb: preferences.color, text_size: preferences.textSize,
            mosaic_size: preferences.mosaicSize, sequence_size: preferences.sequenceSize,
            rectangle_width: preferences.rectangleWidth, arrow_width: preferences.arrowWidth,
            pen_width: preferences.penWidth, tools: preferences.tools)
        try EngineFailure.check(longImage
            ? kiki_engine_edit_long(handle, session, native)
            : kiki_engine_apply_capture_preferences(handle, session, native))
    }

    func strokeWidth(session: UInt64, width: UInt8) throws {
        try EngineFailure.check(kiki_engine_stroke_width(handle, session, width))
    }

    func setTextSize(session: UInt64, size: UInt16) throws {
        try EngineFailure.check(kiki_engine_text_size(handle, session, size))
    }

    func setMosaicSize(session: UInt64, size: UInt16) throws {
        try EngineFailure.check(kiki_engine_mosaic_size(handle, session, size))
    }

    func setSequenceSize(session: UInt64, size: UInt16) throws {
        try EngineFailure.check(kiki_engine_sequence_size(handle, session, size))
    }

    func mosaicPreview(session: UInt64) throws -> CaptureExport? {
        var snapshot: OpaquePointer?
        let result = kiki_engine_mosaic_preview(handle, session, &snapshot)
        if result == KIKI_PENDING { return nil }
        try EngineFailure.check(result)
        guard let snapshot else { throw EngineFailure.failed }
        return CaptureExport(owning: snapshot)
    }

    func annotationColor(session: UInt64, rgb: UInt32) throws {
        try EngineFailure.check(kiki_engine_annotation_color(handle, session, rgb))
    }

    func annotations(session: UInt64) throws -> CaptureAnnotations {
        var snapshot: OpaquePointer?
        var view = KikiAnnotationsView()
        try EngineFailure.check(kiki_engine_annotations(handle, session, &snapshot, &view))
        guard let snapshot else { throw EngineFailure.failed }
        return CaptureAnnotations(owning: snapshot, view: view)
    }

    func textDraft(session: UInt64) throws -> CaptureTextDraft? {
        var view = KikiTextDraft()
        let result = kiki_engine_text_draft(handle, session, &view)
        if result == KIKI_PENDING { return nil }
        try EngineFailure.check(result)
        guard let bytes = view.bytes, view.length >= 0 else { throw EngineFailure.failed }
        let content = String(decoding: UnsafeBufferPointer(start: bytes, count: view.length), as: UTF8.self)
        return CaptureTextDraft(origin: CGPoint(x: view.x, y: view.y), width: view.width,
                                height: view.height, fontSize: view.font_size, rgb: view.rgb, content: content)
    }

    func commitText(session: UInt64, content: String) throws {
        let bytes = Array(content.utf8)
        let result = bytes.withUnsafeBufferPointer {
            kiki_engine_commit_text(handle, session, $0.baseAddress, $0.count)
        }
        try EngineFailure.check(result)
    }

    func export(session: UInt64, draftText: String? = nil) throws -> CaptureExport {
        var snapshot: OpaquePointer?
        if let draftText {
            let bytes = Array(draftText.utf8)
            try bytes.withUnsafeBufferPointer { buffer in
                var text = KikiTextInput(bytes: buffer.baseAddress, length: buffer.count)
                try EngineFailure.check(kiki_engine_export(handle, session, &text, &snapshot))
            }
        } else {
            try EngineFailure.check(kiki_engine_export(handle, session, nil, &snapshot))
        }
        guard let snapshot else { throw EngineFailure.failed }
        return CaptureExport(owning: snapshot)
    }

    #if DEBUG
    func takeFrame(session: UInt64) throws -> CaptureFrame? { try takeDesktop(session: session)?.first }

    func beginStreamFixture(session: UInt64) throws {
        try EngineFailure.check(kiki_engine_begin_stream_fixture(handle, session))
    }

    func beginMixedFixture(withGap: Bool = false) throws -> UInt64 {
        var session: UInt64 = 0
        try EngineFailure.check(kiki_engine_begin_mixed_fixture(handle, withGap ? 1 : 0, &session))
        return session
    }

    func beginEditorFixture(width: UInt32 = 64, height: UInt32 = 48) throws -> UInt64 {
        var session: UInt64 = 0
        try EngineFailure.check(kiki_engine_begin_editor_fixture(handle, width, height, &session))
        return session
    }

    func beginFixture(label: String) throws -> UInt64 {
        var session: UInt64 = 0
        let bytes = Array(label.utf8)
        let status = bytes.withUnsafeBufferPointer {
            kiki_engine_begin_fixture(handle, $0.baseAddress, $0.count, &session)
        }
        try EngineFailure.check(status)
        return session
    }
    #endif
}

extension KikiSelection {
    var bounds: CGRect? {
        guard right > left, bottom > top else { return nil }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

// Rust snapshots and encoded buffers are immutable and own their data across worker calls.
final class CaptureExport: @unchecked Sendable {
    private let handle: OpaquePointer
    init(owning handle: OpaquePointer) { self.handle = handle }
    deinit { kiki_export_release(handle) }

    func encode(format: ScreenshotFormat = .png, cornerRadius: UInt16 = 0) throws -> EncodedScreenshot {
        try render(cornerRadius: cornerRadius).encode(format: format)
    }

    func render(cornerRadius: UInt16 = 0) throws -> CGImage {
        var image: Unmanaged<CGImage>?
        try EngineFailure.check(kiki_export_render(handle, cornerRadius, &image))
        guard let image else { throw EngineFailure.failed }
        return image.takeRetainedValue()
    }

    func renderMosaics() throws -> MosaicPreview? {
        var bounds = KikiSelection()
        var image: Unmanaged<CGImage>?
        let result = kiki_export_render_mosaics(handle, &bounds, &image)
        if result == KIKI_PENDING { return nil }
        try EngineFailure.check(result)
        guard let image else { throw EngineFailure.failed }
        let bitmap = image.takeRetainedValue()
        guard let frame = bounds.bounds else { throw EngineFailure.failed }
        return MosaicPreview(image: bitmap, bounds: frame)
    }
}

struct MosaicPreview: Sendable {
    let image: CGImage
    let bounds: CGRect
}

extension CGImage {
    func prepareOutput(to destination: ScreenshotSaveDestination?) throws -> EncodedScreenshot? {
        guard let destination else { return try encode() }
        let encoded = try encode(format: destination.format)
        try encoded.save(to: destination.url.path)
        return nil
    }

    func encode(format: ScreenshotFormat = .png) throws -> EncodedScreenshot {
        let formatID = UInt32(format == .png ? KIKI_FORMAT_PNG : KIKI_FORMAT_JPEG)
        var encoded: OpaquePointer?
        try EngineFailure.check(kiki_image_encode(self, formatID, &encoded))
        guard let encoded else { throw EngineFailure.failed }
        return EncodedScreenshot(owning: encoded)
    }
}

final class EncodedScreenshot: @unchecked Sendable {
    private let handle: OpaquePointer
    init(owning handle: OpaquePointer) { self.handle = handle }
    deinit { kiki_encoded_image_release(handle) }

    func save(to path: String) throws {
        let bytes = Array(path.utf8)
        let status = bytes.withUnsafeBufferPointer { kiki_encoded_image_save(handle, $0.baseAddress, $0.count) }
        try EngineFailure.check(status)
    }

    @MainActor func publish() throws { try EngineFailure.check(kiki_encoded_image_publish(handle)) }
}
