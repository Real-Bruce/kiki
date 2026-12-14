import CoreGraphics
import Foundation
import ImageIO
import KikiRust
import Testing
#if SWIFT_PACKAGE
@testable import KikiLogic
#endif

@MainActor
struct CaptureTests {
    @Test func realABITransfersFrameAndKeepsItAfterEngineClose() throws {
        let engine = try RustEngineClient()
        let id = try engine.beginFixture(label: "截图🙂")
        var frame = try engine.takeFrame(session: id)
        engine.close()
        #expect(frame?.displayID == 42)
        #expect(frame?.width == 1 && frame?.height == 1 && frame?.rowBytes == 8)
        let image = try #require(frame?.makeImage())
        frame = nil
        let data = try #require(image.dataProvider?.data)
        try #require(CFDataGetLength(data) == 8)
        let bytes = try #require(CFDataGetBytePtr(data))
        #expect(Array(UnsafeBufferPointer(start: bytes, count: 8)) == [3, 64, 128, 255, 0, 0, 0, 0])
    }

    @Test func realABIRejectsNullAndOversizeInputs() throws {
        var session: UInt64 = 0
        #expect(kiki_engine_begin_fixture(nil, nil, 0, &session) == KIKI_INVALID)
        #expect(kiki_frame_view(nil, nil) == KIKI_INVALID)
        let rawEngine = try #require(kiki_engine_create())
        defer { kiki_engine_destroy(rawEngine) }
        let invalid = [UInt8](repeating: 0xff, count: 65)
        invalid.withUnsafeBufferPointer { bytes in
            #expect(kiki_engine_begin_fixture(rawEngine, bytes.baseAddress, 65, &session) == KIKI_INVALID)
            #expect(kiki_engine_begin_fixture(rawEngine, bytes.baseAddress, 1, &session) == KIKI_INVALID)
        }
    }

    @Test func realABICancelSuppressesFrameAndOldSession() throws {
        let engine = try RustEngineClient()
        let first = try engine.beginFixture(label: "旧")
        engine.cancel(session: first)
        let second = try engine.beginFixture(label: "新")
        #expect(second > first)
        #expect(throws: EngineFailure.stale) { try engine.takeFrame(session: first) }
        #expect(try engine.takeFrame(session: second) != nil)
    }

    @Test func permissionRequestFollowsTheUsersCaptureAction() throws {
        let engine = FakeEngine()
        let state = CaptureState(engine: engine)
        state.prepare(handler: {})
        #expect(engine.permissionRequests == 0)
        #expect(throws: EngineFailure.noPermission) { try state.begin() }
        #expect(throws: EngineFailure.noPermission) { try state.begin() }
        #expect(engine.permissionRequests == 1)
        engine.allowed = true
        #expect(try state.begin() == 42)
        #expect(throws: EngineFailure.busy) { try state.begin() }
        state.cancel()
        #expect(engine.cancelled == 42)
        #expect(throws: EngineFailure.stale) { try state.takeDesktop(for: 42) }
    }

    @Test func shortcutConflictPreservesCurrentValue() {
        let engine = FakeEngine()
        let state = CaptureState(engine: engine)
        state.prepare(handler: {})
        let candidate = CaptureShortcut(keyCode: 19, modifiers: 1 << 12)
        engine.rejectShortcut = true
        state.changeShortcut(candidate, handler: {})
        #expect(state.shortcut == .standard)
        #expect(state.shortcutError != nil)
        engine.rejectShortcut = false
        state.changeShortcut(candidate, handler: {})
        #expect(state.shortcut == candidate)
        #expect(state.shortcutError == nil)
    }

    @Test func cropsPaddedFrameAndWritesCleanPNGWithRetry() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture()
        let optionalFrame = try engine.takeFrame(session: session)
        let frame = try #require(optionalFrame)
        #expect(frame.rowBytes == 264)
        try engine.attachDisplay(session: session, id: frame.displayID, size: CGSize(width: 64, height: 48))
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: CGPoint(x: 10, y: 8))
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: CGPoint(x: 60, y: 44))
        try engine.edit(session: session, action: KIKI_ARROW)
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: CGPoint(x: 24, y: 25))
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: CGPoint(x: 47, y: 25))
        let selection = CGRect(x: 10, y: 8, width: 50, height: 36)
        #expect(try engine.selection(session: session) == selection)
        #expect(try engine.arrows(session: session).0.count == 1)
        try engine.edit(session: session, action: KIKI_UNDO)
        #expect(try engine.arrows(session: session).0.isEmpty)
        try engine.edit(session: session, action: KIKI_REDO)
        let png = try engine.export(session: session).encode()

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let existing = folder.appendingPathComponent("已有.png")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
        let marker = existing.appendingPathComponent("保留.txt")
        let original = Data([9, 8, 7])
        try original.write(to: marker)
        #expect(throws: EngineFailure.failed) { try png.save(to: existing.path) }
        #expect(try Data(contentsOf: marker) == original)
        #expect(try engine.selection(session: session) == selection)
        #expect(try engine.arrows(session: session).0.count == 1)

        let first = folder.appendingPathComponent("选区.png")
        try png.save(to: first.path)
        let data = try Data(contentsOf: first)
        #expect(data.prefix(8) == Data([137, 80, 78, 71, 13, 10, 26, 10]))
        let image = try decode(data)
        #expect(image.width == 50 && image.height == 36)
        #expect(try rgba(image, x: 2, y: 6) == [100, 14, 12, 255])
        #expect(try rgba(image, x: 19, y: 17) == [255, 59, 64, 255])

        // Toggle the tool off to hide the two selected endpoint handles before taking a new snapshot.
        try engine.edit(session: session, action: KIKI_ARROW)
        let second = folder.appendingPathComponent("无手柄.png")
        try engine.export(session: session).encode().save(to: second.path)
        let withoutHandles = try decode(Data(contentsOf: second))
        #expect(image.dataProvider?.data.map { $0 as Data } == withoutHandles.dataProvider?.data.map { $0 as Data })
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() ==
                ["已有.png", "无手柄.png", "选区.png"].sorted())
    }

    @Test func windowPreviewSnapsAboveOverlappingWindowsAndFullScreenUsesBackingPixels() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture()
        let captured = try engine.takeFrame(session: session)
        let frame = try #require(captured)
        #expect(throws: EngineFailure.stale) {
            try engine.attachDisplay(session: session, id: frame.displayID, size: CGSize(width: 48, height: 64))
        }
        try engine.attachDisplay(session: session, id: frame.displayID, size: CGSize(width: 64, height: 48))
        let overlap = CGPoint(x: 20, y: 14)
        let front = CGRect(x: 4, y: 4, width: 20, height: 16)
        let back = CGRect(x: 18, y: 12, width: 24, height: 24)
        #expect(try engine.hoveredWindow(session: session, at: overlap) == front)
        #expect(try engine.hoveredWindow(session: session, at: CGPoint(x: 35, y: 30)) == back)
        #expect(try engine.hoveredWindow(session: session, at: CGPoint(x: 62, y: 45)) == nil)
        #expect(try engine.selection(session: session) == nil)

        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: overlap)
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: overlap)
        #expect(try engine.selection(session: session) == front)
        #expect(try engine.hoveredWindow(session: session, at: overlap) == nil)
        try engine.edit(session: session, action: KIKI_FULL_SCREEN, display: frame.displayID)
        #expect(try engine.selection(session: session) == CGRect(x: 0, y: 0, width: 64, height: 48))

        engine.cancel(session: session)
        #expect(throws: EngineFailure.stale) { try engine.hoveredWindow(session: session, at: overlap) }
    }

    @Test func draggingOverWindowKeepsAnExactOnePixelSelection() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture()
        _ = try engine.takeFrame(session: session)
        try engine.attachDisplay(session: session, id: 42, size: CGSize(width: 64, height: 48))
        let start = CGPoint(x: 10, y: 10)
        let end = CGPoint(x: 11, y: 11)
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: start)
        try engine.drag(session: session, phase: KIKI_DRAG_UPDATE, point: end)
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: end)
        #expect(try engine.selection(session: session) == CGRect(x: 10, y: 10, width: 1, height: 1))
    }

    @Test func mixedDisplaysExportSharedSeamAndKeepArrowAnchoredWhenSelectionScaleChanges() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture()
        let capture = try engine.takeDesktop(session: session)
        let frames = try #require(capture)
        #expect(frames.map(\.displayID) == [41, 42])
        #expect(frames.map(\.width) == [100, 200])
        #expect(frames.map { $0.bounds.minX } == [-100, 0])
        for frame in frames { try engine.attachDisplay(session: session, id: frame.displayID, size: frame.bounds.size) }

        func drag(from start: CGPoint, to end: CGPoint) throws {
            try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: start)
            try engine.drag(session: session, phase: KIKI_DRAG_UPDATE, point: end)
            try engine.drag(session: session, phase: KIKI_DRAG_END, point: end)
        }
        try drag(from: CGPoint(x: -100, y: 0), to: CGPoint(x: 100, y: 100))
        let extent = try engine.arrows(session: session).2
        #expect(extent.width == 400 && extent.height == 200)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("跨屏.png")
        try engine.export(session: session).encode().save(to: file.path)
        let image = try decode(Data(contentsOf: file))
        #expect(image.width == 400 && image.height == 200)
        #expect(try rgba(image, x: 199, y: 80) == [45, 40, 10, 255])
        #expect(try rgba(image, x: 200, y: 80) == [180, 40, 10, 255])

        try engine.edit(session: session, action: KIKI_ARROW)
        try drag(from: CGPoint(x: -30, y: 50), to: CGPoint(x: 30, y: 50))
        let initial = try engine.arrows(session: session).0
        let original = try #require(initial.first)
        #expect(original.start.x == 140 && original.tip.x == 260)
        try drag(from: CGPoint(x: 100, y: 50), to: CGPoint(x: 0, y: 50))
        let clipped = try engine.arrows(session: session)
        #expect(clipped.2.width == 100 && clipped.2.height == 100)
        #expect(clipped.0.first?.start.x == 70)
        try drag(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 100, y: 50))
        let restored = try engine.arrows(session: session).0
        #expect(restored.first?.start.x == original.start.x && restored.first?.tip.x == original.tip.x)

        try engine.edit(session: session, action: KIKI_FULL_SCREEN, display: 42)
        let full = try engine.arrows(session: session).2
        #expect(full.width == 200 && full.height == 200)
    }

    @Test func anArrowCrossingThePhysicalGapLeavesTransparentPNGColumns() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture(withGap: true)
        _ = try engine.takeDesktop(session: session)
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: CGPoint(x: -100, y: 0))
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: CGPoint(x: 120, y: 100))
        try engine.edit(session: session, action: KIKI_ARROW)
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: CGPoint(x: -35, y: 50))
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: CGPoint(x: 55, y: 50))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("透明间隙.png")
        try engine.export(session: session).encode().save(to: file.path)
        let image = try decode(Data(contentsOf: file))
        #expect(image.width == 440 && image.height == 200)
        #expect(try rgba(image, x: 199, y: 100) == [255, 59, 64, 255])
        #expect(try rgba(image, x: 200, y: 100) == [0, 0, 0, 0])
        #expect(try rgba(image, x: 239, y: 100) == [0, 0, 0, 0])
        #expect(try rgba(image, x: 240, y: 100) == [255, 59, 64, 255])
    }

    private func decode(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func rgba(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes: [UInt8] = [0, 0, 0, 0]
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
    }
}

@MainActor
private final class FakeEngine: EngineClient {
    var allowed = false
    var permissionRequests = 0
    var rejectShortcut = false
    var cancelled: UInt64?

    func hasPermission() -> Bool { allowed }
    func requestPermission() -> Bool {
        permissionRequests += 1
        return allowed
    }
    func loadShortcut() -> CaptureShortcut { .standard }
    func setShortcut(_ shortcut: CaptureShortcut, handler: @escaping KikiHotkeyCallback) throws {
        if rejectShortcut { throw EngineFailure.shortcutUnavailable }
    }
    func beginCapture() throws -> UInt64 { 42 }
    func takeDesktop(session: UInt64) throws -> [CaptureFrame]? { nil }
    func cancel(session: UInt64) { cancelled = session }
    func close() {}
}
