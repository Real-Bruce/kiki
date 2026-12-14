import CoreGraphics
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
        #expect(throws: EngineFailure.stale) { try state.takeFrame(for: 42) }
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
    func takeFrame(session: UInt64) throws -> CaptureFrame? { nil }
    func cancel(session: UInt64) { cancelled = session }
    func close() {}
}
