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
        #expect(try engine.annotations(session: session).items.count == 1)
        try engine.edit(session: session, action: KIKI_UNDO)
        #expect(try engine.annotations(session: session).items.isEmpty)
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
        #expect(try engine.annotations(session: session).items.count == 1)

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
        let extent = try engine.annotations(session: session).layout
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
        let initial = try engine.annotations(session: session)
        let original = try vertices(initial, index: 0)
        #expect(original[0].x == 140 && original[1].x == 260)
        try drag(from: CGPoint(x: 100, y: 50), to: CGPoint(x: 0, y: 50))
        let clipped = try engine.annotations(session: session)
        #expect(clipped.layout.width == 100 && clipped.layout.height == 100)
        #expect(try vertices(clipped, index: 0)[0].x == 70)
        try drag(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 100, y: 50))
        let restored = try engine.annotations(session: session)
        #expect(try vertices(restored, index: 0) == original)

        try engine.edit(session: session, action: KIKI_FULL_SCREEN, display: 42)
        let full = try engine.annotations(session: session).layout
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

    @Test func nestedRectanglesHitFrontmostOutlineAndKeepHandlesOverOtherTools() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture()
        _ = try engine.takeDesktop(session: session)
        try drag(engine, session, from: CGPoint(x: -95, y: 5), to: CGPoint(x: 95, y: 95))
        try engine.edit(session: session, action: KIKI_RECTANGLE)
        try drag(engine, session, from: CGPoint(x: -80, y: 15), to: CGPoint(x: 80, y: 85))
        try drag(engine, session, from: CGPoint(x: -50, y: 28), to: CGPoint(x: 50, y: 72))
        try drag(engine, session, from: CGPoint(x: -30, y: 40), to: CGPoint(x: 63, y: 76))
        let original = try engine.annotations(session: session)
        #expect(original.items.map(\.kind) == Array(repeating: UInt32(KIKI_SHAPE_RECTANGLE), count: 3))
        #expect(original.items.map(\.count) == [8, 8, 8])

        try engine.edit(session: session, action: KIKI_PEN)
        try drag(engine, session, from: CGPoint(x: -70, y: 40), to: CGPoint(x: 72, y: 40))
        try engine.edit(session: session, action: KIKI_RECTANGLE)
        let intersection = CGPoint(x: 50, y: 40)
        try drag(engine, session, from: intersection, to: CGPoint(x: 54, y: 44))
        let moved = try engine.annotations(session: session)
        let before = try vertices(original, index: 2)
        #expect(try vertices(moved, index: 1) == vertices(original, index: 1))
        #expect(try vertices(moved, index: 2) == before.map { CGPoint(x: $0.x + 8, y: $0.y + 8) })
        try engine.edit(session: session, action: KIKI_UNDO)
        #expect(try vertices(engine.annotations(session: session), index: 2) == before)

        let corner = CGPoint(x: 63, y: 40)
        let newCorner = CGPoint(x: 71, y: 36)
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: corner)
        try engine.drag(session: session, phase: KIKI_DRAG_UPDATE, point: newCorner)
        #expect(try vertices(engine.annotations(session: session), index: 2)[2] == CGPoint(x: 332, y: 62))
        #expect(engine.cancelGesture(session: session))
        #expect(try vertices(engine.annotations(session: session), index: 2) == before)
        try drag(engine, session, from: corner, to: newCorner)
        let resized = try engine.annotations(session: session)
        #expect(try vertices(resized, index: 2)[6] == before[6])
        #expect(try vertices(resized, index: 3) == vertices(moved, index: 3))

        try drag(engine, session, from: CGPoint(x: 95, y: 50), to: CGPoint(x: 0, y: 50))
        #expect(try engine.annotations(session: session).layout.width == 95)
        try drag(engine, session, from: CGPoint(x: 0, y: 50), to: CGPoint(x: 95, y: 50))
        #expect(try vertices(engine.annotations(session: session), index: 2) == vertices(resized, index: 2))
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: CGPoint(x: -35, y: 40), moveSelection: true)
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: CGPoint(x: -32, y: 42), moveSelection: true)
        #expect(try engine.selection(session: session) == CGRect(x: -92, y: 7, width: 190, height: 90))
        #expect(try engine.annotations(session: session).items.count == 4)
    }

    @Test func penWidthDuringGestureMovesAndUndoesAsOneStroke() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture()
        _ = try engine.takeDesktop(session: session)
        try drag(engine, session, from: CGPoint(x: -100, y: 0), to: CGPoint(x: 100, y: 100))
        try engine.edit(session: session, action: KIKI_PEN)
        let start = CGPoint(x: -60, y: 25)
        let turn = CGPoint(x: 0, y: 40)
        let end = CGPoint(x: 60, y: 55)
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: start)
        try engine.drag(session: session, phase: KIKI_DRAG_UPDATE, point: turn)
        try engine.strokeWidth(session: session, width: 12)
        #expect(try engine.annotations(session: session).items.first?.width == 12)
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: end)
        let original = try engine.annotations(session: session)
        let points = try vertices(original, index: 0)
        #expect(points == [CGPoint(x: 80, y: 50), CGPoint(x: 200, y: 80), CGPoint(x: 320, y: 110)])
        try engine.edit(session: session, action: KIKI_UNDO)
        #expect(try engine.annotations(session: session).items.isEmpty)
        try engine.edit(session: session, action: KIKI_REDO)
        #expect(try engine.annotations(session: session).items.first?.width == 12)

        let movedTurn = CGPoint(x: 6, y: 50)
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: turn)
        try engine.drag(session: session, phase: KIKI_DRAG_UPDATE, point: movedTurn)
        #expect(engine.cancelGesture(session: session))
        #expect(try vertices(engine.annotations(session: session), index: 0) == points)
        try drag(engine, session, from: turn, to: movedTurn)
        let shifted = points.map { CGPoint(x: $0.x + 12, y: $0.y + 20) }
        #expect(try vertices(engine.annotations(session: session), index: 0) == shifted)
        try engine.strokeWidth(session: session, width: 16)
        try engine.strokeWidth(session: session, width: 20)
        try engine.strokeWidth(session: session, width: 0)
        try engine.edit(session: session, action: KIKI_UNDO)
        #expect(try engine.annotations(session: session).items.first?.width == 12)
        #expect(try vertices(engine.annotations(session: session), index: 0) == shifted)
        try engine.edit(session: session, action: KIKI_DELETE)
        #expect(try engine.annotations(session: session).items.isEmpty)
        try engine.edit(session: session, action: KIKI_UNDO)
        #expect(try vertices(engine.annotations(session: session), index: 0) == shifted)

        engine.close()
        #expect(try vertices(original, index: 0) == points)
    }

    @Test func rectanglePenAndDotCompositeInOrderWithoutFillingTheDisplayGap() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture(withGap: true)
        _ = try engine.takeDesktop(session: session)
        try drag(engine, session, from: CGPoint(x: -100, y: 0), to: CGPoint(x: 120, y: 100))
        try engine.edit(session: session, action: KIKI_RECTANGLE)
        try drag(engine, session, from: CGPoint(x: -75, y: 20), to: CGPoint(x: 85, y: 80))
        try engine.edit(session: session, action: KIKI_PEN)
        try engine.strokeColor(session: session, rgb: 0x007AFF)
        try engine.strokeWidth(session: session, width: 9)
        try drag(engine, session, from: CGPoint(x: -60, y: 20), to: CGPoint(x: 65, y: 20))
        try engine.edit(session: session, action: KIKI_PEN)
        try engine.edit(session: session, action: KIKI_PEN)
        try engine.strokeColor(session: session, rgb: 0x34C759)
        let dot = CGPoint(x: 60, y: 60)
        try drag(engine, session, from: dot, to: dot)
        let annotations = try engine.annotations(session: session)
        #expect(annotations.items.map(\.rgb) == [0xFF3B40, 0x007AFF, 0x34C759])
        #expect(annotations.items.map(\.count) == [8, 2, 1])

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("矩形和笔画.png")
        try engine.export(session: session).encode().save(to: file.path)
        let image = try decode(Data(contentsOf: file))
        #expect(image.width == 440 && image.height == 200)
        #expect(try rgba(image, x: 55, y: 40) == [255, 59, 64, 255])
        #expect(try rgba(image, x: 199, y: 40) == [0, 122, 255, 255])
        #expect(try rgba(image, x: 220, y: 40) == [0, 0, 0, 0])
        #expect(try rgba(image, x: 240, y: 40) == [0, 122, 255, 255])
        #expect(try rgba(image, x: 320, y: 120) == [52, 199, 89, 255])
        #expect(try rgba(image, x: 326, y: 120) == [180, 40, 10, 255])
        #expect(try rgba(image, x: 335, y: 115) == [180, 40, 10, 255])
    }

    private func drag(_ engine: RustEngineClient, _ session: UInt64, from start: CGPoint, to end: CGPoint) throws {
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: start)
        try engine.drag(session: session, phase: KIKI_DRAG_UPDATE, point: end)
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: end)
    }

    private func vertices(_ snapshot: CaptureAnnotations, index: Int) throws -> [CGPoint] {
        try #require(snapshot.items.indices.contains(index))
        return snapshot.withVertices(of: snapshot.items[index]) { $0.map { CGPoint(x: $0.x, y: $0.y) } }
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
