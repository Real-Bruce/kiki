import CoreGraphics
import KikiRust

struct CaptureShortcut: Equatable {
    static let standard = Self(keyCode: 18, modifiers: 1 << 12)
    let keyCode: UInt32
    let modifiers: UInt32
}

enum EngineFailure: Error, Equatable {
    case invalid, busy, stale, noPermission, shortcutUnavailable, failed

    static func check(_ status: KikiStatus) throws {
        switch Int(status) {
        case KIKI_OK: return
        case KIKI_INVALID: throw Self.invalid
        case KIKI_BUSY: throw Self.busy
        case KIKI_STALE: throw Self.stale
        case KIKI_NO_PERMISSION: throw Self.noPermission
        case KIKI_HOTKEY_UNAVAILABLE: throw Self.shortcutUnavailable
        default: throw Self.failed
        }
    }
}

final class CaptureFrame {
    let width: Int
    let height: Int
    let rowBytes: Int
    let displayID: UInt32
    private let handle: OpaquePointer
    private let bytes: UnsafePointer<UInt8>
    private let length: Int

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
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
        )
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: rowBytes, space: colorSpace, bitmapInfo: bitmapInfo,
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

@MainActor
protocol EngineClient: AnyObject {
    func hasPermission() -> Bool
    func requestPermission() -> Bool
    func loadShortcut() -> CaptureShortcut
    func setShortcut(_ shortcut: CaptureShortcut, handler: @escaping KikiHotkeyCallback) throws
    func beginCapture() throws -> UInt64
    func takeFrame(session: UInt64) throws -> CaptureFrame?
    func cancel(session: UInt64)
    func close()
}

@MainActor
final class RustEngineClient: EngineClient {
    private var handle: OpaquePointer?

    init() throws {
        guard kiki_abi_version() == 3, let handle = kiki_engine_create() else { throw EngineFailure.failed }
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

    func takeFrame(session: UInt64) throws -> CaptureFrame? {
        var frame: OpaquePointer?
        let status = kiki_engine_take_frame(handle, session, &frame)
        if status == KIKI_PENDING { return nil }
        try EngineFailure.check(status)
        guard let frame else { throw EngineFailure.failed }
        return try CaptureFrame(owning: frame)
    }

    func cancel(session: UInt64) { _ = kiki_engine_cancel(handle, session) }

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

    func cancelGesture(session: UInt64) -> Bool {
        var changed: UInt8 = 0
        return kiki_engine_cancel_gesture(handle, session, &changed) == KIKI_OK && changed != 0
    }

    func edit(session: UInt64, action: Int) throws {
        try EngineFailure.check(kiki_engine_edit(handle, session, UInt32(action)))
    }

    func arrows(session: UInt64) throws -> ([KikiArrow], Int) {
        var count = 0
        var flags: UInt32 = 0
        try EngineFailure.check(kiki_engine_arrows(handle, session, nil, 0, &count, &flags))
        guard (0...1024).contains(count) else { throw EngineFailure.invalid }
        var arrows = [KikiArrow](repeating: KikiArrow(), count: count)
        if count > 0 {
            try arrows.withUnsafeMutableBufferPointer { buffer in
                try EngineFailure.check(kiki_engine_arrows(handle, session, buffer.baseAddress,
                                                           buffer.count, &count, &flags))
            }
        }
        return (arrows, Int(flags))
    }

    func export(session: UInt64) throws -> CaptureExport {
        var snapshot: OpaquePointer?
        try EngineFailure.check(kiki_engine_export(handle, session, &snapshot))
        guard let snapshot else { throw EngineFailure.failed }
        return CaptureExport(owning: snapshot)
    }

    #if DEBUG
    func beginEditorFixture() throws -> UInt64 {
        var session: UInt64 = 0
        try EngineFailure.check(kiki_engine_begin_editor_fixture(handle, &session))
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

private extension KikiSelection {
    var bounds: CGRect? {
        guard right > left, bottom > top else { return nil }
        return CGRect(x: Int(left), y: Int(top), width: Int(right) - Int(left), height: Int(bottom) - Int(top))
    }
}

// Rust snapshots and encoded buffers are immutable and own their data across worker calls.
final class CaptureExport: @unchecked Sendable {
    private let handle: OpaquePointer
    init(owning handle: OpaquePointer) { self.handle = handle }
    deinit { kiki_export_release(handle) }

    func encode() throws -> CapturePNG {
        var png: OpaquePointer?
        try EngineFailure.check(kiki_export_encode(handle, &png))
        guard let png else { throw EngineFailure.failed }
        return CapturePNG(owning: png)
    }
}

final class CapturePNG: @unchecked Sendable {
    private let handle: OpaquePointer
    init(owning handle: OpaquePointer) { self.handle = handle }
    deinit { kiki_png_release(handle) }

    func save(to path: String) throws {
        let bytes = Array(path.utf8)
        let status = bytes.withUnsafeBufferPointer { kiki_png_save(handle, $0.baseAddress, $0.count) }
        try EngineFailure.check(status)
    }

    @MainActor func publish() throws { try EngineFailure.check(kiki_png_publish(handle)) }
}
