import Foundation
import KikiRust
import ServiceManagement
import Testing
#if SWIFT_PACKAGE
@testable import KikiLogic
#endif

@MainActor
struct PreferencesTests {
    @Test func settingsReopenFromChineseDirectoryAndResetOnlyScreenshotDefaults() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = PreferencesFile(directory: directory)
        let store = PreferencesStore(storage: file)
        await store.load()
        #expect(store.values == KikiPreferences())
        #expect(CaptureAction.toolbar(for: store.values.screenshot).count == 9)

        let destination = directory.appending(path: "截图归档", directoryHint: .isDirectory).path
        store.update {
            $0.appearance = .dark
            $0.lastPane = .pinned
            $0.saveDirectory = destination
            $0.screenshot.tools = 0
            $0.screenshot.showsHints = false
            $0.screenshot.penWidth = 31
            $0.screenshot.color = 0x007AFF
            $0.screenshot.setCornerRadius(79)
        }
        await store.flush()
        #expect(store.status == .saved)

        let reopened = PreferencesStore(storage: PreferencesFile(directory: directory))
        await reopened.load()
        #expect(reopened.values == store.values)
        #expect(CaptureAction.toolbar(for: reopened.values.screenshot) == [.undo, .pin, .save, .copy, .cancel])
        reopened.resetScreenshot()
        await reopened.flush()
        #expect(reopened.values.screenshot == ScreenshotPreferences())
        #expect(reopened.values.appearance == .dark)
        #expect(reopened.values.lastPane == .pinned)
        #expect(reopened.values.saveDirectory == destination)
        let persisted = try await file.read()
        #expect(persisted == .loaded(reopened.values))
    }

    @Test func legacyOutputPreferencesLoadAndDefaultJPEGClearsTheRadiusOnDisk() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = PreferencesFile(directory: directory)
        let path = try await file.prepareDirectory().appending(path: "preferences.json")
        let legacy = """
        {"version":1,"appearance":"dark","lastPane":"capture","screenshot":{
          "tools":15,"showsHints":true,"color":16726848,"rectangleWidth":8,
          "arrowWidth":11,"penWidth":14,"textSize":36
        }}
        """
        try Data(legacy.utf8).write(to: path)
        let store = PreferencesStore(storage: file)
        await store.load()
        #expect(store.status == .saved)
        #expect(store.values.version == KikiPreferences.currentVersion)
        #expect(try Data(contentsOf: path) == Data(legacy.utf8))
        #expect(store.values.screenshot.outputFormat == .png)
        #expect(store.values.screenshot.cornerRadius == 0)
        #expect(store.values.screenshot.rectangleWidth == 8)

        let slider = SettingsSizeSlider.Control(parameter: .cornerRadius, preferences: store)
        #expect(slider.minValue == 0 && slider.maxValue == 256)
        slider.doubleValue = 128
        slider.sizeChanged(slider)
        await store.flush()
        #expect(store.values.screenshot.cornerRadius == 128)
        #expect(try await file.read() == .loaded(store.values))

        store.update { $0.screenshot.setOutputFormat(.jpeg) }
        slider.sizeChanged(slider)
        await store.flush()
        let reopened = PreferencesStore(storage: file)
        await reopened.load()
        #expect(reopened.values.screenshot.outputFormat == .jpeg)
        #expect(reopened.values.screenshot.cornerRadius == 0)
        #expect(reopened.values.appearance == .dark)
        reopened.update { $0.screenshot.setOutputFormat(.png) }
        await reopened.flush()
        #expect(reopened.values.screenshot.outputFormat == .png && reopened.values.screenshot.cornerRadius == 0)
        #expect(try await file.read() == .loaded(reopened.values))
    }

    @Test func changingSaveFormatOnlyReplacesRecognizedImageSuffixes() {
        #expect(ScreenshotFormat.jpeg.fileName(for: "截图.png") == "截图.jpeg")
        #expect(ScreenshotFormat.png.fileName(for: "截图.JPEG") == "截图.png")
        #expect(ScreenshotFormat.jpeg.fileName(for: "截图.v2") == "截图.v2.jpeg")
        #expect(!ScreenshotFormat.jpeg.matchesFileExtension(of: URL(fileURLWithPath: "/tmp/截图.jpg")))
    }

    @Test func loginItemReadsApprovalAndExternalChangesWithoutRegisteringAtStartup() {
        let service = FakeLoginItemService()
        let loginItem = LoginItemSettings(service: service)
        loginItem.refresh()
        #expect(loginItem.status == .notRegistered)
        #expect(service.registrationCount == 0)

        loginItem.setEnabled(true)
        #expect(loginItem.status == .requiresApproval)
        #expect(loginItem.errorMessage == nil)
        loginItem.setEnabled(true)
        #expect(service.registrationCount == 1)

        service.status = .enabled
        loginItem.refresh()
        #expect(loginItem.status == .enabled)
        service.status = .requiresApproval
        loginItem.refresh()
        #expect(loginItem.status == .requiresApproval)
        loginItem.setEnabled(false)
        #expect(loginItem.status == .notRegistered)
        #expect(service.unregistrationCount == 1)
    }

    @Test func loginItemFailuresKeepTheStatusReportedByTheSystem() {
        let service = FakeLoginItemService()
        let loginItem = LoginItemSettings(service: service)
        service.status = .notFound
        service.fail = true
        loginItem.setEnabled(true)
        #expect(loginItem.status == .notFound)
        #expect(loginItem.errorMessage == "无法开启登录启动。")

        service.fail = false
        service.statusAfterRegistration = .notRegistered
        loginItem.setEnabled(true)
        #expect(loginItem.status == .notRegistered)
        #expect(loginItem.errorMessage == "系统尚未确认更改，请重新检查。")

        service.status = .enabled
        loginItem.refresh()
        #expect(loginItem.errorMessage == nil)
        service.fail = true
        loginItem.setEnabled(false)
        #expect(loginItem.status == .enabled)
        #expect(loginItem.errorMessage == "无法关闭登录启动。")
    }

    @Test func damagedPreferencesAreKeptAndFutureFilesAreNeverReplaced() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = PreferencesFile(directory: directory)
        _ = try await file.prepareDirectory()
        let path = directory.appending(path: "preferences.json")
        let damaged = Data("{损坏".utf8)
        try damaged.write(to: path)
        let store = PreferencesStore(storage: file)
        await store.load()
        #expect(store.status == .damaged)
        #expect(store.values == KikiPreferences())
        store.update { $0.screenshot.showsHints = false }
        await store.flush()
        #expect(store.status == .saved)
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("preferences-damaged-") }
        #expect(backups.count == 1)
        let backup = try #require(backups.first)
        #expect(try Data(contentsOf: backup) == damaged)

        let future = Data(#"{"version":42,"other":"保留原文"}"#.utf8)
        try future.write(to: path, options: .atomic)
        store.update { $0.appearance = .dark }
        await store.flush()
        #expect(store.status == .protectedVersion(42))
        #expect(!store.canEdit)
        #expect(try Data(contentsOf: path) == future)
        let reopened = PreferencesStore(storage: file)
        await reopened.load()
        #expect(reopened.status == .protectedVersion(42))
        reopened.resetScreenshot()
        await reopened.flush()
        #expect(try Data(contentsOf: path) == future)
    }

    @Test(.timeLimit(.minutes(1))) func rapidChangesMergeAndEditsDuringWriteReachDisk() async {
        let storage = RecordingPreferencesStorage(holdFirst: true)
        let store = PreferencesStore(storage: storage, debounce: .milliseconds(15))
        await store.load()
        for width in 4...44 { store.update { $0.screenshot.penWidth = UInt8(width) } }
        let flush = Task { await store.flush() }
        await storage.waitForWrites(1)
        store.update { $0.screenshot.penWidth = 18; $0.lastPane = .appearance }
        await storage.releaseFirst()
        await flush.value
        let writes = await storage.writes
        #expect(writes.map(\.screenshot.penWidth) == [44, 18])
        #expect(writes.last?.lastPane == .appearance)
        #expect(store.status == .saved)
        #expect(!store.needsFlush)
    }

    @Test(.timeLimit(.minutes(1))) func aWriteFailureRetriesWithThePendingValues() async {
        let storage = RecordingPreferencesStorage(failCount: 1)
        let store = PreferencesStore(storage: storage, debounce: .zero)
        await store.load()
        store.update { $0.screenshot.arrowWidth = 29 }
        await storage.waitForWrites(2)
        await store.flush()
        #expect(store.status == .saved)
        let writes = await storage.writes
        #expect(writes.map(\.screenshot.arrowWidth) == [29, 29])
        #expect(!store.needsFlush)
    }

    @Test func unreadableSettingsCanBeReadAgainWithoutOverwritingDefaults() async throws {
        var recovered = KikiPreferences()
        recovered.appearance = .light
        let storage = RecordingPreferencesStorage(readFailure: true, stored: recovered)
        let store = PreferencesStore(storage: storage)
        await store.load()
        #expect(store.status == .readFailed)
        store.update { $0.appearance = .dark }
        await store.flush()
        #expect(store.values == KikiPreferences())
        await store.reloadAfterReadFailure()
        #expect(store.values == recovered)
        #expect(store.status == .saved)
        let writes = await storage.writes
        #expect(writes.isEmpty)
    }

    @Test func captureUsesSettingsAndOnlyExplicitChangesUpdateDefaults() async throws {
        let storage = RecordingPreferencesStorage()
        let store = PreferencesStore(storage: storage)
        await store.load()
        store.update {
            $0.screenshot.tools = DrawingTool.pen.rawValue
            $0.screenshot.penWidth = 14
            $0.screenshot.color = 0x007AFF
        }
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture()
        let desktop = try engine.takeDesktop(session: session)
        let frames = try #require(desktop)
        let preferences = store.values.screenshot
        try engine.applyCapturePreferences(session: session, preferences)
        #expect(throws: EngineFailure.invalid) { try engine.edit(session: session, action: KIKI_TEXT) }

        let model = CaptureEditorModel(engine: engine, session: session, frames: frames, initialDisplay: 41,
                                       preferences: preferences, outputTasks: OutputTasks())
        model.onStrokeWidthChanged = { tool, width in store.setScreenshotSize(Int(width), for: tool) }
        model.onAnnotationColorChanged = { rgb in store.update { $0.screenshot.color = rgb } }
        #expect(model.toolbarActions == [.pen, .undo, .pin, .save, .copy, .cancel])
        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: -100, y: 0))
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 100, y: 100))
        model.perform(.pen)
        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: -50, y: 40))
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 50, y: 40))
        #expect(model.annotations?.items.first?.width == 14)
        #expect(model.annotations?.items.first?.rgb == 0x007AFF)

        model.setParameterValue(65)
        #expect(model.strokeWidth == 14 && store.values.screenshot.penWidth == 14)
        model.setParameterValue(23)
        model.finishSizeAdjustment()
        model.perform(.undo)
        #expect(model.annotations?.items.first?.width == 14 && store.values.screenshot.penWidth == 23)
        model.perform(.pen)
        model.perform(.pen)
        let onStroke = CGPoint(x: -30, y: 40)
        model.drag(KIKI_DRAG_BEGIN, point: onStroke)
        model.drag(KIKI_DRAG_END, point: onStroke)
        #expect(model.strokeWidth == 14 && store.values.screenshot.penWidth == 23)
        model.setParameterValue(23)
        model.finishSizeAdjustment()
        model.setAnnotationColor(0x34C759)
        #expect(store.values.screenshot.penWidth == 23 && store.values.screenshot.color == 0x34C759)
        #expect(store.values.screenshot.arrowWidth == 3 && store.values.screenshot.rectangleWidth == 3)
        model.perform(.undo)
        #expect(model.annotations?.items.first?.rgb == 0x007AFF)
        #expect(store.values.screenshot.color == 0x34C759)
        store.resetScreenshot()
        #expect(model.annotations?.items.first?.width == 23)
        #expect(model.toolbarActions == [.pen, .undo, .pin, .save, .copy, .cancel])
        #expect(throws: EngineFailure.busy) { try engine.applyCapturePreferences(session: session, store.values.screenshot) }
        await store.flush()
    }

    @Test func settingsSlidersWriteOnlyTheirOwnToolAndReload() async throws {
        let storage = RecordingPreferencesStorage()
        let store = PreferencesStore(storage: storage)
        await store.load()
        let tools = DrawingTool.allCases
        let sliders = tools.map { SettingsSizeSlider.Control(parameter: .annotation($0), preferences: store) }
        var expected = [3, 3, 3, 24, 12, 28]

        for (index, value) in [6, 16, 21, 91, 37, 56].enumerated() {
            let slider = sliders[index]
            slider.doubleValue = Double(value)
            #expect(slider.target === slider)
            #expect(slider.action == #selector(SettingsSizeSlider.Control.sizeChanged(_:)))
            slider.sizeChanged(slider)
            expected[index] = value
            #expect(tools.map { store.values.screenshot[size: $0] } == expected)
        }
        await store.flush()
        let reopened = PreferencesStore(storage: storage)
        await reopened.load()
        #expect(tools.map { reopened.values.screenshot[size: $0] } == expected)

        store.resetScreenshot()
        sliders.forEach { $0.syncFromPreferences() }
        #expect(sliders.map(\.integerValue) == [3, 3, 3, 24, 12, 28])
        await store.flush()
    }

    @Test func versionThreeKeepsMosaicAndDefaultsNewToolsOff() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = PreferencesFile(directory: directory)
        let path = try await file.prepareDirectory().appending(path: "preferences.json")
        let version3 = """
        {"version":3,"appearance":"dark","lastPane":"capture","screenshot":{
          "tools":31,"showsHints":true,"color":16726848,"rectangleWidth":3,
          "arrowWidth":3,"penWidth":3,"textSize":24,"mosaicSize":18
        }}
        """
        try Data(version3.utf8).write(to: path)
        let store = PreferencesStore(storage: file)
        await store.load()
        #expect(store.values.screenshot.includes(.mosaic))
        #expect(store.values.screenshot.mosaicSize == 18)
        #expect(!store.values.screenshot.includes(.sequence))
        #expect(!store.values.screenshot.longCaptureEnabled)
        #expect(!store.values.screenshot.pickerEnabled)
        #expect(store.values.screenshot.sequenceSize == 28)
        #expect(!CaptureAction.toolbar(for: store.values.screenshot).contains(.sequence))
        store.update {
            $0.screenshot.set(.sequence, enabled: true)
            $0.screenshot.longCaptureEnabled = true
            $0.screenshot.pickerEnabled = true
        }
        let slider = SettingsSizeSlider.Control(parameter: .annotation(.sequence), preferences: store)
        slider.doubleValue = 43
        slider.sizeChanged(slider)
        #expect(slider.integerValue == 44)
        await store.flush()
        let reopened = PreferencesStore(storage: file)
        await reopened.load()
        #expect(reopened.values.screenshot.sequenceSize == 44)
        let actions = CaptureAction.toolbar(for: reopened.values.screenshot)
        #expect(actions == [.rectangle, .arrow, .pen, .text, .mosaic, .sequence, .longCapture, .picker, .undo, .pin, .save, .copy, .cancel])
        #expect(reopened.values.screenshot.pickerEnabled)
        reopened.resetScreenshot()
        #expect(reopened.values.screenshot.sequenceSize == 28)
        #expect(!reopened.values.screenshot.includes(.sequence))
        #expect(!reopened.values.screenshot.longCaptureEnabled)
        #expect(!reopened.values.screenshot.pickerEnabled)
        await reopened.flush()
    }

    @Test func mosaicDefaultsOffAndRemembersGranularityAcrossSettingsRestart() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = PreferencesFile(directory: directory)
        let path = try await file.prepareDirectory().appending(path: "preferences.json")
        let version2 = """
        {"version":2,"appearance":"dark","lastPane":"pinned","screenshot":{
          "tools":15,"showsHints":false,"color":16726848,"rectangleWidth":8,
          "arrowWidth":11,"penWidth":14,"textSize":36,"outputFormat":"jpeg","cornerRadius":0
        }}
        """
        try Data(version2.utf8).write(to: path)
        let store = PreferencesStore(storage: file)
        await store.load()
        #expect(!store.values.screenshot.includes(.mosaic))
        #expect(store.values.screenshot.mosaicSize == 12)
        #expect(!CaptureAction.toolbar(for: store.values.screenshot).contains(.mosaic))

        store.update { $0.screenshot.set(.mosaic, enabled: true) }
        store.setScreenshotSize(2, for: .mosaic)
        await store.flush()
        let reopened = PreferencesStore(storage: file)
        await reopened.load()
        #expect(CaptureAction.toolbar(for: reopened.values.screenshot) ==
                [.rectangle, .arrow, .pen, .text, .mosaic, .undo, .pin, .save, .copy, .cancel])
        #expect(reopened.values.screenshot.mosaicSize == 2)
        #expect(reopened.values.screenshot.outputFormat == .jpeg)
        #expect(reopened.values.lastPane == .pinned)
        reopened.update { $0.screenshot.set(.mosaic, enabled: false) }
        #expect(reopened.values.screenshot.mosaicSize == 2)
        reopened.resetScreenshot()
        #expect(reopened.values.screenshot == ScreenshotPreferences())
        await reopened.flush()
    }

    @Test func screenshotResetLeavesTheCurrentTextDraftAndItsSizeIntact() async throws {
        let store = PreferencesStore(storage: RecordingPreferencesStorage())
        await store.load()
        store.update { $0.screenshot.textSize = 36; $0.screenshot.color = 0x007AFF }
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture()
        _ = try engine.takeDesktop(session: session)
        try engine.applyCapturePreferences(session: session, store.values.screenshot)
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: CGPoint(x: -100, y: 0))
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: CGPoint(x: 100, y: 100))
        try engine.edit(session: session, action: KIKI_TEXT)
        let origin = CGPoint(x: -45, y: 30)
        try engine.drag(session: session, phase: KIKI_DRAG_BEGIN, point: origin)
        try engine.drag(session: session, phase: KIKI_DRAG_END, point: origin)

        store.resetScreenshot()
        let draft = try engine.textDraft(session: session)
        #expect(draft?.origin == origin)
        #expect(draft?.fontSize == 18 && draft?.rgb == 0x007AFF)
        #expect(store.values.screenshot.textSize == 24)
        #expect(throws: EngineFailure.busy) { try engine.applyCapturePreferences(session: session, store.values.screenshot) }
        try engine.commitText(session: session, content: "保留草稿")
        #expect(try engine.annotations(session: session).items.first?.rgb == 0x007AFF)
        await store.flush()
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "kiki-设置-\(UUID().uuidString)", directoryHint: .isDirectory)
    }
}

@MainActor
private final class FakeLoginItemService: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var statusAfterRegistration: SMAppService.Status = .requiresApproval
    var fail = false
    private(set) var registrationCount = 0
    private(set) var unregistrationCount = 0

    func register() throws {
        registrationCount += 1
        if fail { throw CocoaError(.featureUnsupported) }
        status = statusAfterRegistration
    }

    func unregister() throws {
        unregistrationCount += 1
        if fail { throw CocoaError(.featureUnsupported) }
        status = .notRegistered
    }
}

private actor RecordingPreferencesStorage: PreferencesStorage {
    private var failCount: Int
    private var readFailure: Bool
    private var holdFirst: Bool
    private var stored: KikiPreferences?
    private var heldWrite: CheckedContinuation<Void, Never>?
    private var waitingForWrites: (count: Int, completion: CheckedContinuation<Void, Never>)?
    private(set) var writes: [KikiPreferences] = []

    init(failCount: Int = 0, holdFirst: Bool = false, readFailure: Bool = false, stored: KikiPreferences? = nil) {
        self.failCount = failCount
        self.holdFirst = holdFirst
        self.readFailure = readFailure
        self.stored = stored
    }

    func waitForWrites(_ count: Int) async {
        guard writes.count < count else { return }
        await withCheckedContinuation { waitingForWrites = (count, $0) }
    }

    func releaseFirst() {
        holdFirst = false
        heldWrite?.resume()
        heldWrite = nil
    }

    func read() throws -> PreferencesRead {
        if readFailure {
            readFailure = false
            throw CocoaError(.fileReadNoPermission)
        }
        return stored.map(PreferencesRead.loaded) ?? .missing
    }

    func write(_ preferences: KikiPreferences) async throws {
        writes.append(preferences)
        if let waiter = waitingForWrites, writes.count >= waiter.count {
            waiter.completion.resume()
            waitingForWrites = nil
        }
        if holdFirst && writes.count == 1 {
            await withCheckedContinuation { heldWrite = $0 }
        }
        if failCount > 0 {
            failCount -= 1
            throw CocoaError(.fileWriteNoPermission)
        }
        stored = preferences
    }

    func prepareDirectory() -> URL { FileManager.default.temporaryDirectory }
}
