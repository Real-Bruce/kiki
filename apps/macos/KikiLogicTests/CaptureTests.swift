import AppKit
import CoreGraphics
import Foundation
import ImageIO
import KikiRust
import SwiftUI
import Testing
import UniformTypeIdentifiers
#if SWIFT_PACKAGE
@testable import KikiLogic
#endif

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct CaptureTests {
    @Test(.timeLimit(.minutes(1))) func shutdownCancelsOutputAndWaitsForBackgroundWork() async {
        let output = OutputTasks()
        let (started, signalStart) = AsyncStream<Void>.makeStream()
        let (cancelled, signalCancellation) = AsyncStream<Void>.makeStream()
        let (released, releaseWork) = AsyncStream<Void>.makeStream()
        var finished = false

        _ = output.start {
            await withTaskCancellationHandler {
                await Task.detached {
                    signalStart.finish()
                    for await _ in released {}
                }.value
                finished = true
            } onCancel: {
                signalCancellation.finish()
            }
        }
        for await _ in started {}
        let shutdown = Task {
            await output.cancelAndDrain()
            #expect(finished)
        }
        for await _ in cancelled {}
        #expect(!finished)
        releaseWork.finish()
        await shutdown.value
    }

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

    @Test func alignmentHintKeepsPollingUntilTheStreamStops() throws {
        for phase in [KIKI_STREAM_CAPTURING, KIKI_STREAM_RECOVERING, KIKI_STREAM_UNMATCHED,
                      KIKI_STREAM_LIMIT, KIKI_STREAM_LOST, KIKI_STREAM_FINISHED] {
            let value = KikiLongProgress(phase: UInt32(phase), width: 400, height: 900, top: 300,
                                         visible: 600, thumbnail: nil)
            let progress = try ScrollProgress(value)
            #expect(progress.isLive == (phase == KIKI_STREAM_CAPTURING || phase == KIKI_STREAM_RECOVERING))
            if phase == KIKI_STREAM_RECOVERING {
                #expect(progress.message.contains("滚回"))
            }
        }
    }

    @Test func streamPreviewAndFinishedImageOwnIndependentPixels() async throws {
        let engine = try RustEngineClient()
        let id = try engine.beginEditorFixture(width: 96, height: 100)
        let frames = try #require(try engine.takeDesktop(session: id))
        var preferences = ScreenshotPreferences()
        preferences.longCaptureEnabled = true
        preferences.pickerEnabled = true
        try engine.applyCapturePreferences(session: id, preferences)
        let model = CaptureEditorModel(engine: engine, session: id, frames: frames, initialDisplay: 42,
                                       preferences: preferences, outputTasks: OutputTasks())
        model.perform(.fullScreen)
        model.perform(.longCapture)
        try engine.beginStreamFixture(session: id)
        // The suite bounds the wait. Other main-actor tests may run between polls.
        var last: ScrollProgress?
        while !Task.isCancelled {
            if let next = try engine.streamProgress(session: id) {
                last = next
                if next.height == 150 { break }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let preview = try #require(last)
        #expect(preview.phase == KIKI_STREAM_CAPTURING && preview.width == 96)
        #expect(preview.height == 150 && preview.top == 50 && preview.visible == 100)
        try engine.finishStream(session: id)
        var phase = preview.phase
        while phase == KIKI_STREAM_CAPTURING {
            if let next = try engine.streamProgress(session: id) { phase = next.phase }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(phase == KIKI_STREAM_FINISHED)
        let frame = try engine.streamResult(session: id)
        try model.openLongImage(frame, preview: preview.preview, safeArea: CGRect(x: 0, y: 0, width: 480, height: 152))
        #expect(model.selection == frame.bounds && model.longViewport?.top == 0)
        #expect(!model.toolbarActions.contains(.longCapture))
        #expect(throws: EngineFailure.invalid) { try engine.enterLongCapture(session: id, reference: false) }
        model.drag(KIKI_DRAG_BEGIN, point: .zero)
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 36, y: 39))
        #expect(model.selection == frame.bounds)
        model.perform(.rectangle)
        for row in [0, 50, 100] {
            model.navigate(.progress(CGFloat(row) / 100))
            let viewport = try #require(model.longViewport)
            #expect(viewport.top == CGFloat(row))
            model.drag(KIKI_DRAG_BEGIN, point: viewport.pixel(CGPoint(x: viewport.canvas.minX + 10, y: viewport.canvas.minY + 10)))
            model.drag(KIKI_DRAG_END, point: viewport.pixel(CGPoint(x: viewport.canvas.minX + 65, y: viewport.canvas.minY + 32)))
        }
        model.perform(.undo)
        #expect(model.annotations?.items.count == 2)
        model.perform(.redo)
        #expect(model.annotations?.items.count == 3)
        model.perform(.picker)
        model.hover(at: CGPoint(x: 21, y: 149), display: 42)
        #expect(model.pickerReadout?.rgb == 0x150095)
        let output = try engine.export(session: id).render()
        #expect(output.width == 96 && output.height == 150)
        for y in [10, 60, 110] {
            #expect(try rgba(output, x: 30, y: y) == [255, 59, 64, 255])
        }
        #expect(try rgba(output, x: 21, y: 149) == [21, 0, 149, 255])
        try await checkLongOutput(model)
        engine.cancel(session: id)
        #expect(throws: EngineFailure.stale) { try engine.streamProgress(session: id) }
        let image = try #require(frame.makeImage())
        let thumb = try #require(preview.preview)
        for y in [0, 49, 99, 100, 149] {
            #expect(try rgba(image, x: 21, y: y) == [21, 0, UInt8(y), 255])
            #expect(try rgba(thumb, x: 21, y: y) == [21, 0, UInt8(y), 255])
        }
    }

    private func checkLongOutput(_ model: CaptureEditorModel) async throws {
        var closed = false
        model.onClose = { closed = true }
        model.chooseSaveDestination = { nil }
        model.perform(.save)
        try await waitForOutput(model)
        model.onPin = { _ in throw EngineFailure.failed }
        model.perform(.pin)
        try await waitForOutput(model)
        #expect(!closed && model.annotations?.items.count == 3 && model.longViewport?.top == 100)
        model.perform(.undo)
        #expect(model.annotations?.items.count == 2)
        model.perform(.redo)
        var pinned: CGImage?
        model.onPin = { pinned = $0 }
        model.perform(.pin)
        try await waitForOutput(model)
        let image = try #require(pinned)
        #expect(closed && image.width == 96 && image.height == 150)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try #require(try image.prepareOutput(to: nil))
        let file = folder.appendingPathComponent("长图.png")
        try copy.save(to: file.path)
        let png = try decode(Data(contentsOf: file))
        let jpeg = folder.appendingPathComponent("长图.jpeg")
        _ = try image.prepareOutput(to: ScreenshotSaveDestination(url: jpeg, format: .jpeg))
        let decoded = try decode(Data(contentsOf: jpeg))
        #expect(png.width == 96 && png.height == 150 && decoded.width == 96 && decoded.height == 150)
        for y in [10, 60, 110] {
            #expect(try rgba(png, x: 30, y: y) == [255, 59, 64, 255])
            #expect(try rgba(decoded, x: 30, y: y)[0] > 180)
        }
    }

    @Test func compactPreviewUsesSelectionPointsAndStaysInsideTheActiveScreen() throws {
        let visible = CGRect(x: -1512, y: 36, width: 1512, height: 904)
        let selection = CGRect(x: -800, y: 700, width: 784, height: 240)
        let image = CGSize(width: 1568, height: 4876)
        let layout = LongWindowLayout(selection: selection, document: image, visible: visible, titleHeight: 28)
        #expect(layout.frame.width == 784)
        #expect(layout.frame.height < visible.height * 0.8)
        #expect(visible.contains(layout.frame))
        let area = CGRect(x: 0, y: 0, width: layout.frame.width, height: layout.frame.height - 28)
        var compact = try LongViewport(document: image, safe: area, compact: true)
        #expect(compact.top == 0 && compact.navigator.width == 14)
        #expect(compact.scale < 0.5 && compact.scale > 0.45)
        #expect(abs(compact.canvas.height / compact.rows - compact.canvas.width / image.width) < 0.00001)
        #expect(area.contains(compact.canvas) && !compact.canvas.intersects(compact.navigator))
        for fraction in [CGFloat(0), 0.5, 1] {
            compact.move(.progress(fraction))
            let full = try compact.resized(safe: CGRect(origin: .zero, size: visible.size), compact: false)
            #expect(full.scale > compact.scale && full.navigator.width > compact.navigator.width)
            let restored = try full.resized(safe: area, compact: true)
            #expect(restored.source == compact.source)
            if fraction == 1 { #expect(full.source.maxY == image.height) }
            let pixel = CGPoint(x: 1510, y: compact.source.midY)
            let location = restored.local(CGRect(origin: pixel, size: .zero)).origin
            #expect(abs(restored.pixel(location).y - pixel.y) < 0.001)
        }
        for width in [CGFloat(90), visible.width] {
            let nearEdge = CGRect(x: visible.minX, y: visible.minY, width: width, height: 140)
            let result = LongWindowLayout(selection: nearEdge, document: image, visible: visible, titleHeight: 28)
            #expect(visible.contains(result.frame))
            #expect(result.frame.width >= 340 && result.frame.width <= visible.width * 0.60)
        }
    }

    private func makeLongEditorWindow(width: UInt32 = 480, selectionWidth: CGFloat = 480)
        async throws -> (LongEditorWindow, CaptureEditorModel) {
        _ = NSApplication.shared
        let engine = try RustEngineClient()
        let id = try engine.beginEditorFixture(width: width, height: 200)
        let frames = try #require(try engine.takeDesktop(session: id))
        var preferences = ScreenshotPreferences()
        preferences.longCaptureEnabled = true
        try engine.applyCapturePreferences(session: id, preferences)
        let model = CaptureEditorModel(engine: engine, session: id, frames: frames, initialDisplay: 42,
                                       preferences: preferences, outputTasks: OutputTasks())
        model.perform(.fullScreen)
        model.perform(.longCapture)
        try engine.beginStreamFixture(session: id)
        while try engine.streamProgress(session: id)?.height != 300 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try engine.finishStream(session: id)
        var final: ScrollProgress?
        repeat {
            try await Task.sleep(for: .milliseconds(10))
            final = try engine.streamProgress(session: id)
        } while final?.isLive != false
        let frame = try engine.streamResult(session: id)
        let image = try #require(frame.makeImage())
        let window = try LongEditorWindow(model: model, frame: frame, image: image, preview: final?.preview,
            selection: CGRect(x: 100, y: 100, width: selectionWidth, height: 200),
            visible: CGRect(x: 0, y: 0, width: 1200, height: 400))
        return (window, model)
    }

    @Test func longEditorWindowStartsOffscreenWithNormalLevelAndPreservesEditsOnResize() async throws {
        let (window, model) = try await makeLongEditorWindow()
        let engine = model.engine
        let id = model.session
        defer {
            window.close()
            model.invalidate()
            engine.cancel(session: id)
        }
        #expect(!window.isVisible && window.level == .normal && !window.ignoresMouseEvents)
        #expect(window.styleMask.contains([.titled, .closable, .resizable]))
        #expect(!window.styleMask.contains(.fullScreen))
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(!window.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(window.frame.width == 480 && window.frame.height < 400)
        #expect(model.longViewport?.compact == true)
        model.navigate(.progress(1))
        model.perform(.rectangle)
        let compact = try #require(model.longViewport)
        let start = compact.local(CGRect(x: 32, y: 250, width: 120, height: 32))
        model.drag(KIKI_DRAG_BEGIN, point: compact.pixel(start.origin))
        model.drag(KIKI_DRAG_END, point: compact.pixel(CGPoint(x: start.maxX, y: start.maxY)))
        model.resizeLongImage(size: CGSize(width: 1400, height: 1100), compact: false)
        #expect(model.longViewport?.rows == 300)
        model.resizeLongImage(size: compact.safe.size, compact: true)
        #expect(model.longViewport?.source == compact.source)
        #expect(model.annotations?.items.count == 1)
        let output = try engine.export(session: id).render()
        #expect(output.width == 480 && output.height == 300)
        #expect(try rgba(output, x: 90, y: 250) == [255, 59, 64, 255])
        model.perform(.undo)
        #expect(model.annotations?.items.isEmpty == true)
        var closed = false
        model.onClose = { closed = true }
        #expect(!window.windowShouldClose(window))
        #expect(closed)
    }

    private func layoutEditor(_ host: NSView) async {
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        host.layoutSubtreeIfNeeded()
    }

    private func findInput(_ view: NSView) -> CaptureTextView? {
        if let input = view as? CaptureTextView { return input }
        for child in view.subviews {
            if let input = findInput(child) { return input }
        }
        return nil
    }

    @Test(arguments: [false, true])
    func ordinaryTextFitsContentOnRetinaAndAcrossDisplays(crossScreen: Bool) async throws {
        _ = NSApplication.shared
        let engine = try RustEngineClient()
        let id = try engine.beginMixedFixture()
        let frames = try #require(try engine.takeDesktop(session: id))
        let frame = try #require(frames.first { $0.displayID == (crossScreen ? 41 : 42) })
        let image = try #require(frame.makeImage())
        let model = CaptureEditorModel(engine: engine, session: id, frames: frames, initialDisplay: frame.displayID,
                                       preferences: ScreenshotPreferences(), outputTasks: OutputTasks())
        let bounds = CGRect(origin: .zero, size: frame.bounds.size)
        let safe = bounds.insetBy(dx: 3, dy: 4)
        let window = CaptureWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.close()
            model.invalidate()
            engine.cancel(session: id)
        }
        let host = NSHostingView(rootView: CaptureEditor(model: model, image: image, frame: frame, safeArea: safe))
        host.sizingOptions = []
        window.contentView = host
        model.drag(KIKI_DRAG_BEGIN, point: frame.bounds.origin)
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 100, y: 100))
        model.perform(.text)
        let point = CGPoint(x: frame.bounds.minX + 20, y: 18)
        model.drag(KIKI_DRAG_BEGIN, point: point)
        model.drag(KIKI_DRAG_END, point: point)
        let draft = try #require(model.textDraft)
        await layoutEditor(host)
        let input = try #require(findInput(host))
        let scroll = try #require(input.enclosingScrollView)
        let empty = host.convert(scroll.bounds, from: scroll)
        #expect(!window.isVisible && !input.drawsBackground && !scroll.drawsBackground)
        #expect(empty.width < 32 && empty.height < 36)
        #expect(abs(empty.minX + 6 - 20) < 1 && abs(empty.minY + 6 - 18) < 1)
        #expect((input.typingAttributes[.font] as? NSFont)?.pointSize == 12)
        input.insertText("截图", replacementRange: input.selectedRange())
        await layoutEditor(host)
        let short = scroll.frame.size
        #expect(short.width > empty.width && short.width < 55)
        model.setParameterValue(40)
        await layoutEditor(host)
        #expect(scroll.frame.width > short.width && scroll.frame.height > short.height)
        let single = scroll.frame.size
        input.insertText("\n第二行\n第三行", replacementRange: input.selectedRange())
        await layoutEditor(host)
        #expect(scroll.frame.height > single.height)
        #expect(safe.insetBy(dx: -1, dy: -1).contains(host.convert(scroll.bounds, from: scroll)))
        input.insertText("字", replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        await layoutEditor(host)
        #expect(scroll.frame.width < single.width && scroll.frame.height == single.height)
        #expect(model.textDraft?.id == draft.id && model.finishTextEditing())
        let output = try engine.export(session: id).render()
        #expect(output.width == (crossScreen ? 400 : 200) && output.height == 200)
    }

    @Test func longTextFitsNativeInputWithoutChangingExportScale() async throws {
        let (window, model) = try await makeLongEditorWindow(width: 1314, selectionWidth: 657)
        defer {
            window.close()
            model.invalidate()
            model.engine.cancel(session: model.session)
        }
        let host = try #require(window.contentView)
        let viewport = try #require(model.longViewport)
        model.perform(.text)
        model.setParameterValue(30)
        let start = CGPoint(x: 75, y: 35)
        model.drag(KIKI_DRAG_BEGIN, point: start)
        model.drag(KIKI_DRAG_END, point: start)
        let draft = try #require(model.textDraft)
        await layoutEditor(host)
        let input = try #require(findInput(host))
        let scroll = try #require(input.enclosingScrollView)
        #expect(!window.isVisible && !input.drawsBackground && !scroll.drawsBackground)
        #expect(scroll.frame.width < 35 && scroll.frame.height < 38)
        let anchor = viewport.local(CGRect(origin: start, size: .zero)).origin
        let initial = host.convert(scroll.bounds, from: scroll)
        #expect(abs(initial.minX + 6 - anchor.x) < 1 && abs(initial.minY + 6 - anchor.y) < 1)
        #expect(abs((input.textContainer?.containerSize.width ?? 0) - draft.width * viewport.scale) < 0.01)
        let empty = scroll.frame.size
        input.insertText("长截图", replacementRange: input.selectedRange())
        await layoutEditor(host)
        let short = scroll.frame.size
        #expect(short.width > empty.width && short.width < 80)
        #expect(input.frame.width >= short.width - 1)
        input.setMarkedText("ceshi", selectedRange: NSRange(location: 5, length: 0),
                            replacementRange: input.selectedRange())
        await layoutEditor(host)
        #expect(input.hasMarkedText() && scroll.frame.width > short.width)
        input.insertText("测试", replacementRange: input.markedRange())
        await layoutEditor(host)
        let before = scroll.frame.size
        let selection = input.selectedRange()
        model.setParameterValue(40)
        await layoutEditor(host)
        #expect(input.selectedRange() == selection && scroll.frame.width > before.width)
        #expect(scroll.frame.height > before.height)
        let single = scroll.frame.size
        input.insertText("\n", replacementRange: input.selectedRange())
        await layoutEditor(host)
        #expect(scroll.frame.height > single.height)
        input.insertText(String(repeating: "标注", count: 120), replacementRange: input.selectedRange())
        await layoutEditor(host)
        #expect(scroll.frame.width <= viewport.canvas.width + 1)
        #expect(scroll.frame.height <= viewport.canvas.height + 1)
        #expect(input.frame.height > scroll.frame.height)
        #expect(viewport.canvas.insetBy(dx: -1, dy: -1).contains(host.convert(scroll.bounds, from: scroll)))
        input.insertText("长图", replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        await layoutEditor(host)
        #expect(scroll.frame.width < single.width && scroll.frame.height == single.height)
        #expect(model.textDraft?.id == draft.id && input.resolvedText == "长图")
        #expect(abs(((input.typingAttributes[.font] as? NSFont)?.pointSize ?? 0) - 40 * viewport.scale) < 0.01)
        let output = try model.engine.export(session: model.session, draftText: input.string).render()
        model.resizeLongImage(size: CGSize(width: 1550, height: 900), compact: false)
        await layoutEditor(host)
        #expect(input.string == "长图" && scroll.frame.width > 80)
        #expect((input.typingAttributes[.font] as? NSFont)?.pointSize == 40)
        #expect(model.finishTextEditing())
        let committed = try model.engine.export(session: model.session).render()
        let area = CGRect(x: start.x, y: start.y, width: 90, height: 52)
        func ink(_ image: CGImage) throws -> Int {
            try pixelCount(image, area) { r, g, b, a in r > 230 && g < 100 && b < 100 && a == 255 }
        }
        #expect(try ink(output) > 100)
        #expect(try ink(output) == ink(committed))
    }

    @Test func longViewportMapsScaledPointsAndClampsBothNavigationControls() throws {
        let safe = CGRect(x: 10, y: 30, width: 992, height: 624)
        var viewport = try LongViewport(document: CGSize(width: 1600, height: 32768), safe: safe)
        #expect(viewport.scale == 0.5 && viewport.rows == 1000)
        #expect(safe.contains(viewport.canvas) && safe.contains(viewport.navigator))
        #expect(!viewport.canvas.intersects(viewport.navigator))
        viewport.move(.center(0.5))
        #expect(viewport.top == 15884)
        viewport.move(.scroll(-12.5))
        #expect(viewport.top == 15909)
        viewport.move(.progress(1.2))
        #expect(viewport.source.maxY == 32768)
        let pixel = CGRect(x: 1599, y: 32767, width: 1, height: 1)
        let point = viewport.local(pixel).origin
        #expect(viewport.canvas.contains(point))
        #expect(viewport.pixel(point) == pixel.origin)
        viewport.move(.center(-1))
        #expect(viewport.top == 0)
    }

    @Test func floatingPreviewPrefersTheRightSideAndClampsToTheVisibleScreen() {
        let safe = CGRect(x: -1200, y: 40, width: 1100, height: 760)
        let selection = CGRect(x: -1150, y: 700, width: 400, height: 80)
        let first = ScrollCapture.panelFrame(selection: selection, safe: safe)
        #expect(first.minX > selection.maxX && safe.contains(first))
        let large = ScrollCapture.panelFrame(selection: safe, safe: safe)
        #expect(large.maxX == safe.maxX && safe.contains(large))
    }

    @Test func longCaptureDropsDraftAndHistoryBeforeCrossDisplayReselection() throws {
        let (model, input) = try liveTextEditor("已有文字")
        model.perform(.arrow)
        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: 20, y: 20))
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 70, y: 80))
        try #require(model.annotations?.items.count == 2)
        model.perform(.undo)
        model.perform(.text)
        let point = CGPoint(x: 40, y: 45)
        model.drag(KIKI_DRAG_BEGIN, point: point)
        model.drag(KIKI_DRAG_END, point: point)
        let draft = try #require(model.textDraft)
        model.connectTextInput(input, draftID: draft.id)
        input.string = "未提交的草稿"
        input.undoManager?.registerUndo(withTarget: input) { view in view.string = "旧内容" }
        try #require(model.flags & KIKI_CAN_UNDO != 0 && input.undoManager?.canUndo == true)

        try model.enterLongCapture(reference: true)
        #expect(model.longSetup?.phase == UInt32(KIKI_LONG_SELECT_OUTPUT))
        #expect(model.selection == nil && model.annotations == nil && model.textDraft == nil)
        #expect(input.string.isEmpty && input.undoManager?.canUndo == false)
        #expect(throws: EngineFailure.stale) { try model.engine.edit(session: model.session, action: KIKI_UNDO) }
        #expect(throws: EngineFailure.stale) { try model.engine.edit(session: model.session, action: KIKI_REDO) }
        #expect(throws: EngineFailure.stale) { try model.engine.export(session: model.session) }
        try model.selectLongRegion(CGRect(x: -10, y: 10, width: 40, height: 20))
        #expect(model.longSetup?.phase == UInt32(KIKI_LONG_SELECT_OUTPUT))
        let output = CGRect(x: 10, y: 30, width: 60, height: 30)
        try model.selectLongRegion(output)
        #expect(model.longSetup?.phase == UInt32(KIKI_LONG_SELECT_REFERENCE) && model.selection == output)
        try model.selectLongRegion(CGRect(x: 15, y: 5, width: 70, height: 80))
        #expect(model.longSetup?.phase == UInt32(KIKI_LONG_SELECT_REFERENCE) && model.selection == output)
        try model.selectLongRegion(CGRect(x: 5, y: 5, width: 80, height: 80))
        let setup = try #require(model.longSetup)
        #expect(setup.phase == UInt32(KIKI_LONG_READY) && setup.display_id == 42)
        #expect(setup.width == 120 && setup.height == 60 && setup.capture_height == 160)
        #expect(model.selection == output && model.controlDisplay == 42)
        #expect(throws: EngineFailure.busy) { try model.selectLongRegion(output) }
        #expect(throws: EngineFailure.busy) { try model.enterLongCapture(reference: false) }
    }

    @Test func cancelLongCaptureReopensOrdinaryEditorAndRejectsLateSelection() throws {
        let engine = try RustEngineClient()
        let id = try engine.beginEditorFixture()
        let frames = try #require(try engine.takeDesktop(session: id))
        let model = CaptureEditorModel(engine: engine, session: id, frames: frames,
                                       initialDisplay: 42, outputTasks: OutputTasks())
        model.perform(.fullScreen)
        model.perform(.arrow)
        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: 10, y: 10))
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 50, y: 35))
        try #require(model.annotations?.items.count == 1)
        try model.enterLongCapture(reference: false)
        #expect(model.longSetup?.phase == UInt32(KIKI_LONG_READY) && model.longSetup?.capture_height == 48)
        #expect(model.annotations == nil && !model.isToolbarActionEnabled(.undo))
        model.onClose = { engine.cancel(session: id) }
        model.perform(.cancel)
        let next = try engine.beginMixedFixture()
        _ = try engine.takeDesktop(session: next)
        #expect(throws: EngineFailure.stale) {
            try model.selectLongRegion(CGRect(x: 0, y: 0, width: 30, height: 30))
        }
        try drag(engine, next, from: CGPoint(x: -80, y: 10), to: CGPoint(x: 80, y: 90))
        try engine.edit(session: next, action: KIKI_REDO)
        let fresh = try engine.annotations(session: next)
        #expect(fresh.items.isEmpty && fresh.flags & KIKI_CAN_UNDO == 0)
        #expect(fresh.layout.width == 320 && fresh.layout.height == 160)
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

    @Test func functionKeysRecordAloneOrWithModifiers() {
        let codes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        let recorded = codes.map { CaptureShortcut.recorded(code: $0, flags: [.control, .function]) }
        let single = codes.map { CaptureShortcut.recorded(code: $0, flags: [.function]) }
        #expect(single.allSatisfy { $0.modifiers == 0 && $0.isFunctionKey })
        #expect(single.map(\.displayName) == (1...12).map { "F\($0)" })
        #expect(CaptureShortcut.recorded(code: 122, flags: []) == single[0])
        #expect(recorded.map(\.displayName) == (1...12).map { "⌃F\($0)" })
        #expect(CaptureShortcut.recorded(code: 122, flags: [.command, .function]).displayName == "⌘F1")
        #expect(CaptureShortcut.recorded(code: 100, flags: [.option, .shift]).displayName == "⌥⇧F8")
    }

    @Test func controlFunctionKeyConflictKeepsWorkingShortcutAndAllowsRetry() {
        let engine = FakeEngine()
        let state = CaptureState(engine: engine)
        state.prepare(handler: {})
        for code: UInt16 in [122, 100] {
            let candidate = CaptureShortcut.recorded(code: code, flags: [.control, .function])
            let previous = state.shortcut
            engine.rejectShortcut = true
            state.changeShortcut(candidate, handler: {})
            #expect(state.shortcut == previous)
            #expect(state.shortcutRegistered)
            #expect(state.shortcutError?.contains(candidate.displayName) == true)
            engine.rejectShortcut = false
            state.changeShortcut(candidate, handler: {})
            #expect(state.shortcut == candidate)
            #expect(state.shortcutError == nil)
        }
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

    @Test func unsupportedCaptureColorIsReportedAndCanBeRetried() throws {
        let engine = FakeEngine()
        engine.allowed = true
        let state = CaptureState(engine: engine)
        let id = try state.begin()
        do {
            try EngineFailure.check(KikiStatus(KIKI_UNSUPPORTED_CAPTURE_COLOR))
            Issue.record("Expected a capture color error")
        } catch {
            #expect(error as? EngineFailure == .unsupportedCaptureColor)
            state.cancel()
            state.report(error)
        }
        #expect(engine.cancelled == id)
        #expect(state.permissionGranted)
        #expect(state.statusMessage?.contains("HDR") == true)
        _ = try state.begin()
        #expect(state.statusMessage == nil)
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

    @Test func roundedCompositeKeepsInkInsideMaskAndMatchesSavedPNG() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture(withGap: true)
        _ = try engine.takeDesktop(session: session)
        try drag(engine, session, from: CGPoint(x: -100, y: 0), to: CGPoint(x: 120, y: 100))
        try engine.edit(session: session, action: KIKI_PEN)
        try drag(engine, session, from: CGPoint(x: -92, y: 8), to: CGPoint(x: -30, y: 75))
        let snapshot = try engine.export(session: session)
        let square = try snapshot.render()
        let rounded = try snapshot.render(cornerRadius: 79)
        engine.close()
        #expect(rounded.width == 440 && rounded.height == 200)
        #expect(rounded.colorSpace?.name == CGColorSpace.sRGB)
        #expect(try rgba(square, x: 16, y: 16) == [255, 59, 64, 255])
        #expect(try rgba(rounded, x: 16, y: 16) == [0, 0, 0, 0])
        #expect(try rgba(rounded, x: 140, y: 150) == [255, 59, 64, 255])
        let edge = try rgba(rounded, x: 416, y: 23)
        #expect(edge[3] > 0 && edge[3] < 255)
        #expect(abs(Int(edge[0]) - (180 * Int(edge[3]) + 127) / 255) <= 1)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("圆角.png")
        try rounded.encode().save(to: file.path)
        let decoded = try decode(Data(contentsOf: file))
        #expect(decoded.width == 440 && decoded.height == 200)
        for (x, y) in [(16, 16), (140, 150), (416, 23), (220, 100), (439, 199)] {
            let expected = try rgba(rounded, x: x, y: y)
            let actual = try rgba(decoded, x: x, y: y)
            #expect(actual[3] == expected[3])
            #expect(zip(actual, expected).allSatisfy { abs(Int($0.0) - Int($0.1)) <= 1 })
        }
        #expect(try rgba(decoded, x: 220, y: 100) == [0, 0, 0, 0])

        let jpegFile = folder.appendingPathComponent("圆角.jpeg")
        let jpeg = try rounded.encode(format: .jpeg)
        #expect(throws: EngineFailure.invalid) { try jpeg.publish() }
        try jpeg.save(to: jpegFile.path)
        let jpegBytes = try Data(contentsOf: jpegFile)
        #expect(Array(jpegBytes.prefix(3)) == [0xff, 0xd8, 0xff])
        let reference = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(reference as CFMutableData,
                                                                        UTType.jpeg.identifier as CFString,
                                                                        1, nil))
        CGImageDestinationAddImage(destination, rounded, [kCGImageDestinationLossyCompressionQuality: 0.90] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        #expect(jpegBytes == reference as Data)
        let decodedJPEG = try decode(jpegBytes)
        #expect(decodedJPEG.width == 440 && decodedJPEG.height == 200)
        for (x, y) in [(1, 1), (220, 100), (439, 199)] {
            let background = try rgba(decodedJPEG, x: x, y: y)
            #expect(background[3] == 255)
            #expect(background.prefix(3).allSatisfy { $0 >= 250 }, "JPEG white background at (\(x), \(y))")
        }
        let color = try rgba(decodedJPEG, x: 350, y: 100)
        #expect(zip(color, [180, 40, 10, 255]).allSatisfy { abs(Int($0.0) - $0.1) <= 3 })
    }

    @Test func roundedSelectionPreviewUsesOutputPixelsAcrossDisplays() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture()
        let frames = try #require(try engine.takeDesktop(session: session))
        var preferences = ScreenshotPreferences()
        preferences.setCornerRadius(256)
        let model = CaptureEditorModel(engine: engine, session: session, frames: frames, initialDisplay: 41,
                                       preferences: preferences, outputTasks: OutputTasks())
        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: -80, y: 10))
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 80, y: 89))
        #expect(model.layout.width == 320 && model.layout.height == 158)
        let left = try #require(model.selectionPath(on: CGRect(x: -100, y: 0, width: 100, height: 100)))
        let right = try #require(model.selectionPath(on: CGRect(x: 0, y: 0, width: 100, height: 100)))
        #expect(!left.contains(CGPoint(x: 21, y: 11)))
        #expect(left.contains(CGPoint(x: 99, y: 11)))
        #expect(right.contains(CGPoint(x: 1, y: 11)))
        #expect(!right.contains(CGPoint(x: 79, y: 11)))
    }

    @Test func roundedOnePixelAppliesCoverageOnceAcrossFourCorners() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginFixture(label: "012")
        let frame = try #require(try engine.takeFrame(session: session))
        try engine.edit(session: session, action: KIKI_FULL_SCREEN, display: frame.displayID)
        let rounded = try engine.export(session: session).render(cornerRadius: 256)
        #expect(rounded.width == 1 && rounded.height == 1)
        #expect(try rgba(rounded, x: 0, y: 0) == [101, 50, 2, 200])
    }

    @Test(arguments: [UInt32(4096), 4097])
    func roundedWidePNGKeepsSamplesAtTheRightEdge(_ width: UInt32) throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture(width: width, height: 159)
        let frame = try #require(try engine.takeFrame(session: session))
        try engine.edit(session: session, action: KIKI_FULL_SCREEN, display: frame.displayID)
        let wide = try engine.export(session: session).render(cornerRadius: 256)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("宽图.png")
        try wide.encode().save(to: file.path)
        let decoded = try decode(Data(contentsOf: file))
        #expect(decoded.width == Int(width) && decoded.height == 159)
        #expect(try rgba(decoded, x: Int(width) - 1, y: 0) == [0, 0, 0, 0])
        for x in (Int(width) - 2)..<Int(width) {
            #expect(try rgba(decoded, x: x, y: 79) == [100, 79, UInt8(truncatingIfNeeded: x), 255])
        }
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
        try engine.annotationColor(session: session, rgb: 0x007AFF)
        try engine.strokeWidth(session: session, width: 9)
        try drag(engine, session, from: CGPoint(x: -60, y: 20), to: CGPoint(x: 65, y: 20))
        try engine.edit(session: session, action: KIKI_PEN)
        try engine.edit(session: session, action: KIKI_PEN)
        try engine.annotationColor(session: session, rgb: 0x34C759)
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

    @Test func textToolUsesTheSameDrawnIconInChineseAndEnglish() throws {
        #expect(CaptureAction.text.systemSymbol == nil)
        func render(_ language: String) throws -> CGImage {
            let renderer = ImageRenderer(content: TextToolIcon()
                .foregroundStyle(.black).background(.white)
                .environment(\.locale, Locale(identifier: language)))
            renderer.scale = 2
            return try #require(renderer.cgImage)
        }
        let chinese = try render("zh_CN")
        let english = try render("en_US")
        #expect(chinese.dataProvider?.data.map { $0 as Data } == english.dataProvider?.data.map { $0 as Data })
        #expect(try pixelCount(chinese, CGRect(x: 14, y: 12, width: 2, height: 9)) { r, _, _, a in
            r < 128 && a == 255
        } > 10)
    }

    @Test func textInputShortcutsLeaveCandidateKeysAndNativeEditingToAppKit() {
        for key: UInt16 in [36, 49, 51, 53, 76, 123, 124, 125, 126] {
            #expect(TextAnnotationKey.action(code: key, flags: [], marked: true) == .native)
            #expect(TextAnnotationKey.action(code: key, flags: .command, marked: true) == .native)
        }
        #expect(TextAnnotationKey.action(code: 36, flags: [], marked: false) == .native)
        #expect(TextAnnotationKey.action(code: 49, flags: [], marked: false) == .native)
        #expect(TextAnnotationKey.action(code: 6, flags: .command, marked: false) == .native)
        #expect(TextAnnotationKey.action(code: 36, flags: [.command, .shift], marked: false) == .native)
        #expect(TextAnnotationKey.action(code: 36, flags: .command, marked: false) == .commit)
        #expect(TextAnnotationKey.action(code: 76, flags: .command, marked: false) == .commit)
        #expect(TextAnnotationKey.action(code: 53, flags: [], marked: false) == .cancel)
    }

    @Test func textDraftCommitRotateAndReeditPreserveContentAndAnchor() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture()
        _ = try engine.takeDesktop(session: session)
        try drag(engine, session, from: CGPoint(x: -100, y: 0), to: CGPoint(x: 100, y: 100))
        try engine.edit(session: session, action: KIKI_TEXT)
        let start = CGPoint(x: -45, y: 31)
        try drag(engine, session, from: start, to: start)
        let initialDraft = try engine.textDraft(session: session)
        #expect(initialDraft?.origin == start && initialDraft?.fontSize == 12)
        #expect(initialDraft?.content == "")
        #expect(throws: EngineFailure.busy) { try engine.export(session: session) }
        let content = "中文 A😀\n换行"
        try engine.commitText(session: session, content: content)
        #expect(try engine.textDraft(session: session) == nil)
        let unrotated = try engine.annotations(session: session)
        #expect(unrotated.items.first?.kind == UInt32(KIKI_SHAPE_TEXT))
        let frame = try vertices(unrotated, index: 0)
        try #require(frame.count == 6)
        let center = midpoint(frame[0], frame[2])
        let centerInPoints = desktopPoint(center, unrotated.layout)
        let turn = CGPoint(x: center.x - (frame[5].y - center.y), y: center.y + (frame[5].x - center.x))
        try drag(engine, session, from: desktopPoint(frame[5], unrotated.layout),
                 to: desktopPoint(turn, unrotated.layout))
        let rotated = try engine.annotations(session: session)
        let rotatedFrame = try vertices(rotated, index: 0)
        try #require(rotatedFrame.count == 6)
        #expect(abs(rotatedFrame[1].x - rotatedFrame[0].x) < 1)
        #expect(midpoint(rotatedFrame[0], rotatedFrame[2]) == center)

        try drag(engine, session, from: centerInPoints, to: centerInPoints)
        let inside = try engine.textDraft(session: session)
        #expect(inside?.content == content)
        let horizontalOrigin = try #require(inside?.origin)
        let beforeRotation = desktopPoint(frame[0], unrotated.layout)
        #expect(abs(horizontalOrigin.x - beforeRotation.x - 5) < 0.02)
        #expect(abs(horizontalOrigin.y - beforeRotation.y - 5) < 0.02)
        #expect(try engine.annotations(session: session).items.isEmpty)
        #expect(engine.cancelGesture(session: session))
        #expect(try vertices(engine.annotations(session: session), index: 0) == rotatedFrame)

        try drag(engine, session, from: centerInPoints, to: centerInPoints)
        try engine.commitText(session: session, content: "重编后的文字😀\n新行")
        let reedited = try vertices(engine.annotations(session: session), index: 0)
        try #require(reedited.count == 6)
        #expect(midpoint(reedited[0], reedited[2]) == center)
        #expect(abs(reedited[1].x - reedited[0].x) < 1)
        try engine.edit(session: session, action: KIKI_UNDO)
        #expect(try vertices(engine.annotations(session: session), index: 0) == rotatedFrame)
        try engine.edit(session: session, action: KIKI_REDO)
        #expect(try vertices(engine.annotations(session: session), index: 0) == reedited)

        let border = desktopPoint(midpoint(reedited[0], reedited[1]), unrotated.layout)
        try drag(engine, session, from: border, to: CGPoint(x: border.x + 7, y: border.y + 9))
        let moved = try vertices(engine.annotations(session: session), index: 0)
        #expect(moved.count == reedited.count)
        for (a, b) in zip(moved, reedited) {
            #expect(abs(a.x - b.x - 14) < 0.02 && abs(a.y - b.y - 18) < 0.02)
        }
    }

    @Test func selectedTextSizeAndColorPreserveRotationAndUndoSeparately() throws {
        let (model, _) = try liveTextEditor("Aa中")
        let engine = model.engine
        let session = model.session
        try engine.commitText(session: session, content: "Aa中")
        let original = try engine.annotations(session: session)
        let frame = try vertices(original, index: 0)
        try #require(frame.count == 6)
        let center = midpoint(frame[0], frame[2])
        let turn = CGPoint(x: center.x - (frame[5].y - center.y), y: center.y + (frame[5].x - center.x))
        try drag(engine, session, from: desktopPoint(frame[5], original.layout), to: desktopPoint(turn, original.layout))
        let rotated = try vertices(engine.annotations(session: session), index: 0)

        #expect(throws: EngineFailure.invalid) { try engine.setTextSize(session: session, size: 257) }
        try engine.setTextSize(session: session, size: 40)
        try engine.setTextSize(session: session, size: 52)
        try engine.strokeWidth(session: session, width: 0)
        try engine.annotationColor(session: session, rgb: 0xAF52DE)
        let styled = try engine.annotations(session: session)
        let resized = try vertices(styled, index: 0)
        #expect(styled.textSize == 52 && styled.rgb == 0xAF52DE && styled.items.first?.rgb == 0xAF52DE)
        #expect(abs(resized[1].x - resized[0].x) < 1)
        let resizedCenter = midpoint(resized[0], resized[2])
        #expect(abs(resizedCenter.x - center.x) < 0.02 && abs(resizedCenter.y - center.y) < 0.02)
        #expect(abs(resized[1].y - resized[0].y) > abs(rotated[1].y - rotated[0].y))

        try engine.edit(session: session, action: KIKI_UNDO)
        let uncolored = try engine.annotations(session: session)
        #expect(uncolored.items.first?.rgb == original.items.first?.rgb)
        #expect(try vertices(uncolored, index: 0) == resized)
        try engine.edit(session: session, action: KIKI_UNDO)
        #expect(try vertices(engine.annotations(session: session), index: 0) == rotated)

        let inside = desktopPoint(center, original.layout)
        try drag(engine, session, from: inside, to: inside)
        #expect(try engine.textDraft(session: session)?.fontSize == 12)
        #expect(engine.cancelGesture(session: session))
        let fresh = CGPoint(x: 70, y: 25)
        try drag(engine, session, from: fresh, to: fresh)
        let draft = try engine.textDraft(session: session)
        #expect(draft?.fontSize == 26 && draft?.rgb == 0xAF52DE)
    }

    @Test func liveTextStylePreservesInputAndAppearsInDirectExport() throws {
        let (model, input) = try liveTextEditor("测试 ABC")
        let draftID = try #require(model.textDraft?.id)
        let range = NSRange(location: 1, length: 2)
        input.setSelectedRange(range)
        var savedSize: UInt16?
        var savedColor: UInt32?
        model.onTextSizeChanged = { savedSize = $0 }
        model.onAnnotationColorChanged = { savedColor = $0 }
        #expect(model.hasTextTool && model.hasSizeParameter && model.textSize == 24)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("预览与成图.png")
        func exportedInk(matching color: (UInt8, UInt8, UInt8, UInt8) -> Bool) throws -> Int {
            try model.engine.export(session: model.session, draftText: input.string).encode().save(to: file.path)
            let image = try decode(Data(contentsOf: file))
            return try pixelCount(image, CGRect(x: 88, y: 55, width: 265, height: 92), where: color)
        }
        let redPixels = try exportedInk { r, g, b, a in r > 230 && g < 90 && b < 100 && a == 255 }
        #expect(redPixels > 50)
        model.setParameterValue(50)
        model.setAnnotationColor(0xAF52DE)
        #expect(savedSize == 50 && savedColor == 0xAF52DE)
        #expect(model.textDraft?.id == draftID && input.string == "测试 ABC" && input.selectedRange() == range)
        #expect((input.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 25)
        #expect((input.typingAttributes[.font] as? NSFont)?.pointSize == 25)
        let purplePixels = try exportedInk { r, g, b, a in (160...186).contains(r) && g < 100 && b > 205 && a == 255 }
        #expect(purplePixels > redPixels * 2)
        #expect(model.annotations?.items.isEmpty == true)
    }

    @Test func adjustingTextStyleWaitsForTheMarkedRange() throws {
        let (model, input) = try liveTextEditor("中文")
        let end = NSRange(location: input.string.utf16.count, length: 0)
        input.setMarkedText("ce", selectedRange: NSRange(location: 2, length: 0), replacementRange: end)
        try #require(input.hasMarkedText())
        let markedRange = input.markedRange()
        model.setParameterValue(44)
        model.setAnnotationColor(0x007AFF)
        #expect(input.markedRange() == markedRange && input.resolvedText == nil)
        input.insertText("测", replacementRange: markedRange)
        #expect(input.resolvedText == "中文测")
        #expect((input.textStorage?.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)?.pointSize == 22)
        #expect(input.insertionPointColor == NSColor(srgbRed: 0, green: 122.0 / 255, blue: 1, alpha: 1))
    }

    @Test func screenshotSizeSliderAcceptsTextBoundsWithoutLosingTheDraft() throws {
        let (model, input) = try liveTextEditor("草稿")
        let draftID = try #require(model.textDraft?.id)
        var stored: [UInt16] = []
        model.onTextSizeChanged = { stored.append($0) }
        model.setParameterValue(7)
        model.setParameterValue(257)
        #expect(model.parameterValue == 24)
        #expect(stored.isEmpty)
        model.setParameterValue(8)
        #expect(model.parameterValue == 8)
        model.setParameterValue(256)
        #expect(model.parameterValue == 256)
        #expect(stored == [8, 256])
        #expect(model.outputMessage == nil)
        #expect(input.string == "草稿" && model.textDraft?.id == draftID)
    }

    @Test func scrollingAccumulatesTrackpadMovementAndClampsPerParameter() {
        var scroll = PixelScroll()
        let range = AnnotationSize.stroke.range
        #expect(scroll.adjust(3, within: range, delta: 3, precise: true) == 3)
        #expect(scroll.adjust(3, within: range, delta: 4, precise: true) == 3)
        #expect(scroll.adjust(3, within: range, delta: 1, precise: true) == 4)
        #expect(scroll.adjust(63, within: range, delta: 25, precise: true) == 64)
        #expect(scroll.adjust(64, within: range, delta: -8, precise: true) == 63)
        #expect(scroll.adjust(63, within: range, delta: 100, precise: false) == 64)
        #expect(scroll.adjust(63, within: range, delta: -.infinity, precise: true) == 63)
        #expect(scroll.adjust(9, within: AnnotationSize.text.range, delta: -300, precise: true) == 8)
        #expect(scroll.adjust(255, within: AnnotationSize.text.range, delta: 50, precise: true) == 256)
    }

    @Test func textLimitCountsSurrogatePairsAndWindowsLineBreaksWithoutLosingDraft() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture()
        _ = try engine.takeDesktop(session: session)
        try drag(engine, session, from: CGPoint(x: -100, y: 0), to: CGPoint(x: 100, y: 100))
        try engine.edit(session: session, action: KIKI_TEXT)
        let start = CGPoint(x: -60, y: 30)
        try drag(engine, session, from: start, to: start)
        let prefix = String(repeating: "🙂", count: 8190)
        let limit = prefix + "\r\n中A"
        #expect(throws: EngineFailure.tooLarge) { try engine.commitText(session: session, content: limit + "字") }
        #expect(try engine.textDraft(session: session)?.origin == start)
        try engine.commitText(session: session, content: limit)
        #expect(try engine.annotations(session: session).items.count == 1)
        let interior = CGPoint(x: -55, y: 35)
        try drag(engine, session, from: interior, to: interior)
        #expect(try engine.textDraft(session: session)?.content == prefix + "\n中A")
        #expect(throws: EngineFailure.tooLarge) { try engine.commitText(session: session, content: limit + "🙂") }
        #expect(try engine.textDraft(session: session)?.content == prefix + "\n中A")
        #expect(engine.cancelGesture(session: session))
        #expect(try engine.annotations(session: session).items.count == 1)
    }

    @Test func aClickOrToolSwitchEndsEditingWithoutAnExtraConfirmation() throws {
        let (model, input) = try liveTextEditor("第一句")
        let initial = try #require(model.textDraft)
        let secondPoint = CGPoint(x: 40, y: 64)
        model.drag(KIKI_DRAG_BEGIN, point: secondPoint)
        model.drag(KIKI_DRAG_END, point: secondPoint)
        let next = try #require(model.textDraft)
        #expect(next.id != initial.id && next.origin == secondPoint)
        #expect(model.annotations?.items.count == 1)

        let second = CaptureTextView(frame: .zero)
        model.connectTextInput(second, draftID: next.id)
        model.connectTextInput(input, draftID: initial.id)
        second.string = "第二句"
        model.perform(.arrow)
        #expect(second.string == "第二句")
        #expect(model.textDraft == nil)
        #expect(model.flags & KIKI_ARROW_ACTIVE != 0)
        #expect(model.annotations?.items.map(\.kind) == [UInt32(KIKI_SHAPE_TEXT), UInt32(KIKI_SHAPE_TEXT)])
        model.perform(.undo)
        #expect(model.annotations?.items.count == 1)
        model.perform(.undo)
        #expect(model.annotations?.items.isEmpty == true)
    }

    @Test func saveUsesCurrentTextAndDismissingThePanelKeepsTheEditorOpen() async throws {
        var preferences = ScreenshotPreferences()
        preferences.setCornerRadius(79)
        let (model, input) = try liveTextEditor("中文 A🙂\n第二行", preferences: preferences)
        let initial = try #require(model.textDraft)
        var savedDirectory: URL?
        model.onSaved = { savedDirectory = $0 }
        model.chooseSaveDestination = { nil }
        model.perform(.save)
        try await waitForOutput(model)
        #expect(model.textDraft?.id == initial.id)
        #expect(savedDirectory == nil)
        #expect(model.annotations?.items.isEmpty == true)
        #expect(input.string == "中文 A🙂\n第二行")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("直接保存.png")
        var saved = false
        model.onClose = { saved = true }
        let original = Data([9, 8, 7])
        try original.write(to: file)
        model.chooseSaveDestination = { ScreenshotSaveDestination(url: file, format: .jpeg) }
        model.perform(.save)
        try await waitForOutput(model)
        #expect(!saved)
        #expect(model.outputMessage != nil)
        #expect(try Data(contentsOf: file) == original)
        #expect(model.textDraft?.id == initial.id)
        #expect(savedDirectory == nil)

        model.chooseSaveDestination = { ScreenshotSaveDestination(url: file, format: .png) }
        model.perform(.save)
        try await waitForOutput(model)
        #expect(saved)
        #expect(savedDirectory?.standardizedFileURL == folder.standardizedFileURL)
        #expect(input.string == "中文 A🙂\n第二行")
        let image = try decode(Data(contentsOf: file))
        #expect(try rgba(image, x: 0, y: 0) == [0, 0, 0, 0])
        #expect(try pixelCount(image, CGRect(x: 86, y: 50, width: 230, height: 70)) { r, g, b, a in
            r > 230 && g < 90 && b < 100 && a == 255
        } > 40)
    }

    @Test func temporaryJPEGUsesTheCurrentRoundedCaptureWithoutChangingItsDefaults() async throws {
        var preferences = ScreenshotPreferences()
        preferences.setCornerRadius(79)
        let (model, input) = try liveTextEditor("临时保存文字", preferences: preferences)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("临时.jpeg")
        model.chooseSaveDestination = { ScreenshotSaveDestination(url: file, format: .jpeg) }
        model.perform(.save)
        try await waitForOutput(model)
        #expect(input.string == "临时保存文字")
        #expect(model.preferences.outputFormat == .png && model.preferences.cornerRadius == 79)
        let data = try Data(contentsOf: file)
        #expect(Array(data.prefix(3)) == [0xff, 0xd8, 0xff])
        let image = try decode(data)
        #expect(try rgba(image, x: 1, y: 1) == [255, 255, 255, 255])
        #expect(try pixelCount(image, CGRect(x: 85, y: 45, width: 195, height: 65)) { r, g, b, _ in
            r > 180 && g < 115 && b < 115
        } > 40)
    }

    @Test func failedPinKeepsTheDraftAndRetryExportsOriginalPixelsAfterCaptureCloses() async throws {
        var preferences = ScreenshotPreferences()
        preferences.setCornerRadius(79)
        let (model, input) = try liveTextEditor("贴图上的中文", preferences: preferences)
        let draft = try #require(model.textDraft)
        var didClose = false
        model.onClose = { didClose = true }
        model.onPin = { _ in throw EngineFailure.failed }
        model.perform(.pin)
        try await waitForOutput(model)
        #expect(model.outputMessage?.contains("贴图") == true)
        #expect(!didClose)
        #expect(model.textDraft?.id == draft.id)
        #expect(model.annotations?.items.isEmpty == true)
        #expect(input.string == "贴图上的中文")

        var pinned: CGImage?
        model.onPin = { pinned = $0 }
        model.perform(.pin)
        try await waitForOutput(model)
        #expect(didClose)
        let expected = try #require(pinned)
        model.engine.close()

        let window = PinnedImageLayout(pixels: CGSize(width: expected.width, height: expected.height),
                                       backingScale: 2, visible: CGSize(width: 1200, height: 720), requestedZoom: 2)
        #expect(window.imageSize == CGSize(width: expected.width, height: expected.height))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("贴图.png")
        let saved = try expected.prepareOutput(to: ScreenshotSaveDestination(url: file, format: .png))
        #expect(saved == nil)
        let image = try decode(Data(contentsOf: file))
        #expect(image.width == expected.width && image.height == expected.height)
        #expect(try rgba(image, x: 0, y: 0) == [0, 0, 0, 0])
        #expect(try pixelCount(image, CGRect(x: 85, y: 45, width: 195, height: 65)) { r, g, b, _ in
            r > 230 && g < 90 && b < 100
        } > 40)
        let copyFile = folder.appendingPathComponent("复制数据.png")
        let clipboard = try #require(try expected.prepareOutput(to: nil))
        try clipboard.save(to: copyFile.path)
        #expect(try Data(contentsOf: copyFile) == Data(contentsOf: file))

        let jpeg = folder.appendingPathComponent("贴图.jpeg")
        _ = try expected.prepareOutput(to: ScreenshotSaveDestination(url: jpeg, format: .jpeg))
        let jpegImage = try decode(Data(contentsOf: jpeg))
        #expect(jpegImage.width == image.width && jpegImage.height == image.height)
        #expect(try rgba(jpegImage, x: 0, y: 0) == [255, 255, 255, 255])
    }

    @Test func constructsAndClosesTheNativePinPanelWithoutOrderingItOnscreen() async throws {
        _ = NSApplication.shared
        let (model, input) = try liveTextEditor("贴图浮窗")
        var panel: PinnedImagePanel?
        var didClose = false
        model.onPin = { image in
            panel = PinnedImagePanel(image: image, center: CGPoint(x: 240, y: 180), backingScale: 2,
                                     visible: CGRect(x: 0, y: 0, width: 640, height: 480), outputTasks: OutputTasks(),
                                     chooseDestination: { _ in nil }, onSaved: { _ in })
        }
        model.perform(.pin)
        try await waitForOutput(model)

        let created = try #require(panel)
        created.onClosed = { didClose = true }
        #expect(created.styleMask.contains(.nonactivatingPanel))
        #expect(created.frame.size == CGSize(width: 200, height: 100))
        #expect(created.contentView != nil)
        #expect(!created.isVisible)
        #expect(input.string == "贴图浮窗")
        created.close()
        #expect(didClose)
    }

    @Test func pinZoomKeepsThePointerAnchorAndAdaptsToDisplayScale() {
        let visible = CGRect(x: -1600, y: -50, width: 1600, height: 900)
        let pixels = CGSize(width: 800, height: 600)
        let retina = PinnedImageLayout(pixels: pixels, backingScale: 2, visible: visible.size)
        #expect(retina.zoom == 1)
        #expect(retina.imageSize == CGSize(width: 400, height: 300))
        let oldFrame = retina.frame(centeredAt: CGPoint(x: -800, y: 400), inside: visible)
        let anchor = CGPoint(x: oldFrame.minX + 140, y: oldFrame.minY + 100)
        let zoomed = PinnedImageLayout(pixels: pixels, backingScale: 2, visible: visible.size, requestedZoom: 2)
        let newFrame = zoomed.frame(after: retina, from: oldFrame, around: anchor, in: visible)
        #expect(anchor.x - newFrame.minX == 280)
        #expect(anchor.y - newFrame.minY == 200)

        let standard = PinnedImageLayout(pixels: pixels, backingScale: 1, visible: visible.size, requestedZoom: 1)
        #expect(standard.imageSize == pixels)
        let tiny = PinnedImageLayout(pixels: CGSize(width: 1, height: 1), backingScale: 2, visible: visible.size)
        #expect(tiny.imageSize == CGSize(width: 0.5, height: 0.5))
        #expect(tiny.windowSize == CGSize(width: 108, height: 40))
        let large = PinnedImageLayout(pixels: CGSize(width: 16384, height: 8192), backingScale: 2,
                                      visible: visible.size, requestedZoom: 4)
        #expect(large.zoom == 0.5)
        #expect(large.imageSize == CGSize(width: 4096, height: 2048))
    }

    @Test func exportedTextUsesNativeGlyphsAndLeavesPhysicalGapAndEditControlsOut() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture(withGap: true)
        _ = try engine.takeDesktop(session: session)
        try drag(engine, session, from: CGPoint(x: -100, y: 0), to: CGPoint(x: 120, y: 100))
        try engine.edit(session: session, action: KIKI_TEXT)
        let start = CGPoint(x: -45, y: 25)
        try drag(engine, session, from: start, to: start)
        let text = "中文跨屏成图测试文字\n😀"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("中文文字.png")
        try engine.export(session: session, draftText: text).encode().save(to: file.path)
        #expect(try engine.textDraft(session: session)?.content == "")
        #expect(try engine.annotations(session: session).items.isEmpty)
        let image = try decode(Data(contentsOf: file))
        #expect(image.width == 440 && image.height == 200)
        let red = { (r: UInt8, g: UInt8, b: UInt8, a: UInt8) in r > 230 && g < 90 && b < 100 && a == 255 }
        #expect(try pixelCount(image, CGRect(x: 110, y: 50, width: 90, height: 27), where: red) > 40)
        #expect(try pixelCount(image, CGRect(x: 240, y: 50, width: 100, height: 27), where: red) > 40)
        #expect(try pixelCount(image, CGRect(x: 200, y: 35, width: 40, height: 88)) { _, _, _, a in a != 0 } == 0)
        let emoji = CGRect(x: 110, y: 77, width: 30, height: 35)
        #expect(try pixelCount(image, emoji) { r, g, _, a in r > 150 && g > 110 && a == 255 } > 15)

        try engine.commitText(session: session, content: text)
        let snapshot = try engine.annotations(session: session)
        let item = try #require(snapshot.items.first)
        let preview = Canvas { context, _ in
            context.withCGContext { snapshot.drawText(of: item, in: $0) }
        }.frame(width: 440, height: 200)
        for (scheme, scale) in [(ColorScheme.light, CGFloat(1)), (.dark, 2)] {
            let renderer = ImageRenderer(content: preview.environment(\.colorScheme, scheme))
            renderer.scale = scale
            let offscreen = try #require(renderer.cgImage)
            let scaled = CGAffineTransform(scaleX: scale, y: scale)
            #expect(try pixelCount(offscreen, CGRect(x: 110, y: 50, width: 90, height: 27).applying(scaled), where: red) > 40)
            #expect(try pixelCount(offscreen, CGRect(x: 110, y: 125, width: 90, height: 50).applying(scaled), where: red) == 0)
        }

        try engine.edit(session: session, action: KIKI_TEXT)
        let other = directory.appendingPathComponent("无边框.png")
        try engine.export(session: session).encode().save(to: other.path)
        #expect(try Data(contentsOf: other) == Data(contentsOf: file))

        try engine.edit(session: session, action: KIKI_TEXT)
        let inside = CGPoint(x: -20, y: 33)
        try drag(engine, session, from: inside, to: inside)
        #expect(try engine.textDraft(session: session)?.content == text)
        let replacement = "直接修改😀"
        let edited = directory.appendingPathComponent("重编中.png")
        try engine.export(session: session, draftText: replacement).encode().save(to: edited.path)
        #expect(try engine.textDraft(session: session)?.content == text)
        #expect(try Data(contentsOf: edited) != Data(contentsOf: file))
        try engine.commitText(session: session, content: replacement)
        try engine.export(session: session).encode().save(to: other.path)
        #expect(try Data(contentsOf: other) == Data(contentsOf: edited))
    }

    @Test func mosaicMovementResizeAndGranularityUpdateTheRealEditor() async throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture(width: 100, height: 90)
        let frames = try #require(try engine.takeDesktop(session: session))
        #expect(throws: EngineFailure.invalid) { try engine.edit(session: session, action: KIKI_MOSAIC) }
        var settings = ScreenshotPreferences()
        settings.set(.mosaic, enabled: true)
        try engine.applyCapturePreferences(session: session, settings)
        let model = CaptureEditorModel(engine: engine, session: session, frames: frames,
            initialDisplay: 42, preferences: settings, outputTasks: OutputTasks())
        defer { model.invalidate() }
        model.onMosaicSizeChanged = { settings.mosaicSize = $0 }
        func dragModel(_ start: CGPoint, _ end: CGPoint) {
            model.drag(KIKI_DRAG_BEGIN, point: start)
            model.drag(KIKI_DRAG_END, point: end)
        }

        model.perform(.fullScreen)
        model.perform(.mosaic)
        #expect(model.mosaicSize == 12)
        dragModel(CGPoint(x: 14, y: 15), CGPoint(x: 40, y: 37))
        #expect(model.mosaicBounds == [CGRect(x: 14, y: 15, width: 26, height: 22)])
        let first = try engine.export(session: session).render()
        #expect(try rgba(first, x: 14, y: 15) == [100, 21, 20, 255])

        dragModel(CGPoint(x: 27, y: 26), CGPoint(x: 47, y: 34))
        #expect(model.mosaicBounds == [CGRect(x: 34, y: 23, width: 26, height: 22)])
        let moved = try engine.export(session: session).render()
        #expect(try rgba(moved, x: 14, y: 15) == [100, 15, 14, 255])

        dragModel(CGPoint(x: 60, y: 45), CGPoint(x: 68, y: 53))
        let resized = CGRect(x: 34, y: 23, width: 34, height: 30)
        #expect(model.mosaicBounds == [resized])
        model.setParameterValue(6)
        model.setParameterValue(8)
        model.finishSizeAdjustment()
        #expect(model.mosaicBounds == [resized] && model.mosaicSize == 8)
        model.perform(.undo)
        #expect(model.mosaicBounds == [resized])
        #expect(model.annotations?.items.first?.width == 12)
        #expect(settings.mosaicSize == 8)
        model.perform(.redo)
        #expect(model.annotations?.items.first?.width == 8)
        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                          wheel1: 1, wheel2: 0, wheel3: 0))
        #expect(model.scrollSize(try #require(NSEvent(cgEvent: scroll))))
        #expect(model.mosaicSize == 9 && model.mosaicBounds == [resized])
        model.perform(.undo)
        #expect(model.mosaicSize == 8)

        // A busy main actor can outlast a wall-clock polling deadline.
        // Observe the current published value or the next completed render.
        for await result in model.$mosaicPreview.values {
            if result != nil { break }
        }
        let preview = try #require(model.mosaicPreview)
        #expect(preview.bounds == resized)
        #expect(try rgba(preview.image, x: 0, y: 0) == [100, 27, 38, 255])
        let frame = try #require(frames.first)
        let frozen = try #require(frame.makeImage())
        let canvas = CaptureEditor(model: model, image: frozen, frame: frame, safeArea: frame.bounds)
        for (scheme, scale) in [(ColorScheme.light, CGFloat(1)), (.dark, 2)] {
            let renderer = ImageRenderer(content: canvas.canvas(colorScheme: scheme))
            renderer.scale = scale
            let bitmap = try #require(renderer.cgImage)
            let mosaic = try rgba(bitmap, x: Int(39 * scale), y: Int(28 * scale))
            let restored = try rgba(bitmap, x: Int(14 * scale), y: Int(15 * scale))
            #expect(mosaic == [100, 27, 38, 255])
            #expect(restored == [100, 15, 14, 255])
        }
        model.perform(.delete)
        #expect(model.mosaicBounds.isEmpty && model.mosaicPreview == nil)
    }

    @Test nonisolated func toolbarKeepsIdentityOrderDividersAndHitRectsForAllToolCombinations() throws {
        let tools: [CaptureAction] = [.rectangle, .arrow, .pen, .text, .mosaic, .sequence, .longCapture, .picker]
        let fixed: [CaptureAction] = [.undo, .pin, .save, .copy, .cancel]
        typealias Item = CaptureToolbarLayout.Item
        for mask in 0..<256 {
            var preferences = ScreenshotPreferences()
            for (index, tool) in tools.enumerated() {
                let enabled = (mask & (1 << index)) != 0
                if let drawing = tool.drawingTool { preferences.set(drawing, enabled: enabled) }
                else if tool == .longCapture { preferences.longCaptureEnabled = enabled }
                else { preferences.pickerEnabled = enabled }
            }
            let enabled = tools.enumerated().filter { (mask & (1 << $0.offset)) != 0 }.map(\.element)
            let actions = CaptureAction.toolbar(for: preferences)
            #expect(actions == enabled + fixed, "工具组合 \(mask)")
            let separateUtilities = enabled.contains { $0.drawingTool != nil }
            let groupGaps = separateUtilities ? 3 : 2
            let naturalWidth = CGFloat(actions.count * 35 + (actions.count - 1) * 2 + groupGaps * 7 + 12)
            for width in [CGFloat(800), naturalWidth, naturalWidth - 1, 370, 240, 160, 75, 40] {
                let layout = CaptureToolbarLayout(actions: actions, width: width)
                let overflows = !enabled.isEmpty && width < naturalWidth
                let expected = overflows ? [.more] + fixed.map(Item.action) : actions.map(Item.action)
                #expect(layout.buttons.map(\.id) == expected, "工具组合 \(mask)，宽度 \(width)")
                #expect(layout.overflow == (overflows ? enabled : []))
                #expect(layout.size.width <= width)
                if width >= naturalWidth {
                    #expect(layout.size == CGSize(width: naturalWidth, height: 42))
                    #expect(layout.dividers.count == groupGaps)
                }
                if overflows, width >= 253 { #expect(layout.dividers.count == 3) }
                let bar = CGRect(origin: .zero, size: layout.size)
                for (index, button) in layout.buttons.enumerated() {
                    #expect(bar.contains(button.rect))
                    #expect(button.rect.height == 32)
                    if width >= 47 { #expect(button.rect.width == 35) }
                    #expect(layout.buttons.dropFirst(index + 1).allSatisfy { !$0.rect.intersects(button.rect) })
                }
                for divider in layout.dividers {
                    #expect(bar.contains(divider))
                    #expect(layout.buttons.allSatisfy { !$0.rect.intersects(divider) })
                    #expect(layout.buttons.contains { $0.rect.maxX < divider.minX && $0.rect.midY == divider.midY })
                    #expect(layout.buttons.contains { $0.rect.minX > divider.maxX && $0.rect.midY == divider.midY })
                }
            }
        }
    }

    @Test func toolbarAndOverflowStayInTheSafeAreaOfTheActiveDisplay() throws {
        let safe = CGRect(x: 40, y: 25, width: 290, height: 210)
        let actions = CaptureAction.toolbarTools + CaptureAction.fixedToolbarActions
        let layout = CaptureToolbarLayout(actions: actions, width: safe.width)
        for origin in [CGPoint(x: 42, y: 28), CGPoint(x: 275, y: 170), CGPoint(x: 1, y: 1)] {
            let selection = CGRect(origin: origin, size: CGSize(width: 56, height: 64))
            let bar = CaptureToolbarLayout.placed(around: selection, in: safe, width: layout.size.width, height: 76)
            #expect(safe.contains(bar))
            let menu = try #require(layout.menuFrame(aboveOrBelow: bar, in: safe))
            #expect(safe.contains(menu))
            #expect(!menu.intersects(bar))
            #expect(menu.height >= 40 && menu.height <= 232)
        }
        let top = CGRect(x: 85, y: 30, width: 75, height: 30)
        let bottom = CGRect(x: 240, y: 190, width: 85, height: 34)
        let size = CGSize(width: 255, height: 76)
        #expect(CaptureToolbarLayout.placed(around: top, in: safe, width: size.width, height: size.height)
            .minY == top.maxY + 10)
        #expect(CaptureToolbarLayout.placed(around: bottom, in: safe, width: size.width, height: size.height)
            .maxY == bottom.minY - 10)
        for y in [-100, 400] {
            let outside = CGRect(x: 85, y: y, width: 75, height: 30)
            #expect(safe.contains(CaptureToolbarLayout.placed(around: outside, in: safe,
                                                               width: size.width, height: size.height)))
        }
    }

    @Test func toolbarOverflowRoutesKeysAndKeepsUndoAndFixedActionsAvailable() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture(width: 100, height: 90)
        let frames = try #require(try engine.takeDesktop(session: session))
        var preferences = ScreenshotPreferences()
        preferences.pickerEnabled = true
        try engine.applyCapturePreferences(session: session, preferences)
        let model = CaptureEditorModel(engine: engine, session: session, frames: frames,
            initialDisplay: 42, preferences: preferences, outputTasks: OutputTasks())
        let layout = CaptureToolbarLayout(actions: model.toolbarActions, width: 270)
        model.toggleMoreTools(layout.overflow)
        #expect(model.moreTools == nil)
        model.perform(.fullScreen)
        #expect(!model.isToolbarActionEnabled(.undo))
        #expect(CaptureAction.fixedToolbarActions.dropFirst().allSatisfy(model.isToolbarActionEnabled))

        var closed = false
        model.onClose = { closed = true }
        model.toggleMoreTools(layout.overflow)
        #expect(model.moreTools?.highlighted == .rectangle)
        #expect(CaptureOverflowMenu.Key(code: 36, modifiers: .command) == nil)
        let previous = try #require(CaptureOverflowMenu.Key(code: 48, modifiers: .shift))
        #expect(model.handleMoreToolsKey(previous, isRepeat: false))
        #expect(model.moreTools?.highlighted == .picker)
        #expect(model.handleMoreToolsKey(.choose, isRepeat: true))
        #expect(model.moreTools?.highlighted == .picker && !model.hasPickerTool)
        #expect(model.handleMoreToolsKey(.choose, isRepeat: false))
        #expect(model.moreTools == nil && model.hasPickerTool)
        #expect(!model.handleMoreToolsKey(.choose, isRepeat: false))
        model.toggleMoreTools(layout.overflow)
        #expect(model.moreTools?.highlighted == .picker)
        #expect(model.handleMoreToolsKey(.dismiss, isRepeat: false))
        #expect(!closed && model.moreTools == nil && model.hasPickerTool)

        model.perform(.rectangle)
        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: 20, y: 20))
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 60, y: 45))
        #expect(model.isToolbarActionEnabled(.undo) && model.annotations?.items.count == 1)
        model.toggleMoreTools(layout.overflow)
        model.perform(.undo)
        #expect(model.moreTools == nil && model.annotations?.items.isEmpty == true)
        model.toggleMoreTools(layout.overflow)
        model.perform(.cancel)
        #expect(closed && model.moreTools == nil)
    }

    @Test func compactToolbarRendersOffscreenInBothThemes() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture(width: 100, height: 90)
        let frames = try #require(try engine.takeDesktop(session: session))
        let frame = try #require(frames.first)
        let image = try #require(frame.makeImage())
        let model = CaptureEditorModel(engine: engine, session: session, frames: frames,
            initialDisplay: frame.displayID, outputTasks: OutputTasks())
        let layout = CaptureToolbarLayout(actions: model.toolbarActions, width: 260)
        let editor = CaptureEditor(model: model, image: image, frame: frame, safeArea: frame.bounds)
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: editor.toolbarView(layout).environment(\.colorScheme, scheme))
            let bitmap = try #require(renderer.cgImage)
            #expect(bitmap.width == Int(layout.size.width) && bitmap.height == Int(layout.size.height))
        }
    }

    @Test func pickerCopiesFrozenColorsAcrossFormatsAndRetriesWithoutClosingTheEditor() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture(width: 100, height: 90)
        let frames = try #require(try engine.takeDesktop(session: session))
        #expect(throws: EngineFailure.invalid) { try engine.edit(session: session, action: KIKI_PICKER) }
        var preferences = ScreenshotPreferences()
        preferences.pickerEnabled = true
        preferences.set(.mosaic, enabled: true)
        try engine.applyCapturePreferences(session: session, preferences)
        let model = CaptureEditorModel(engine: engine, session: session, frames: frames,
            initialDisplay: 42, preferences: preferences, outputTasks: OutputTasks())
        var published: [String] = []
        var succeeds = true
        var closed = false
        model.publishPickedColor = { value in published.append(value); return succeeds }
        model.onClose = { closed = true }
        func gesture(_ start: CGPoint, _ end: CGPoint) {
            model.drag(KIKI_DRAG_BEGIN, point: start)
            model.drag(KIKI_DRAG_END, point: end)
        }
        model.perform(.fullScreen)
        model.perform(.mosaic)
        gesture(CGPoint(x: 12, y: 12), CGPoint(x: 60, y: 36))
        model.perform(.rectangle)
        gesture(CGPoint(x: 20, y: 20), CGPoint(x: 57, y: 35))
        let point = CGPoint(x: 32.9, y: 20.4)
        let selection = model.selection
        #expect(model.annotations?.items.count == 2)
        #expect(try rgba(engine.export(session: session).render(), x: 32, y: 20) != [100, 20, 32, 255])
        model.pickerShiftChanged(true)
        model.perform(.picker)
        model.hover(at: point, display: 42)
        #expect(model.pickerReadout?.rgb == 0x64_14_20)
        #expect(published.isEmpty && model.pickerFormat == .hex)
        model.pickerShiftChanged(true)
        #expect(model.pickerFormat == .hex)
        model.pickerShiftChanged(false)
        model.pickerShiftChanged(true)
        model.pickerShiftChanged(true)
        model.pickerShiftChanged(false)
        #expect(model.pickerFormat == .rgb)
        gesture(point, point)
        #expect(published == ["RGB(100, 20, 32)"] && model.pickerNotice == "颜色已复制")

        model.pickerShiftChanged(true)
        model.pickerShiftChanged(false)
        succeeds = false
        let another = CGPoint(x: 67, y: 42)
        gesture(another, another)
        #expect(published.last == "#642A43" && model.pickerNotice == "复制失败，请单击重试")
        succeeds = true
        gesture(another, another)
        #expect(published == ["RGB(100, 20, 32)", "#642A43", "#642A43"])
        gesture(point, another)
        #expect(published.count == 3 && !closed && model.selection == selection)
        #expect(model.annotations?.items.count == 2)

        model.pickerShiftChanged(true)
        model.pickerShiftChanged(false)
        model.perform(.arrow)
        #expect(model.pickerReadout == nil)
        model.perform(.picker)
        #expect(model.pickerFormat == .hex)
        let edge = CGPoint(x: 50, y: 0)
        gesture(edge, CGPoint(x: 50, y: 8))
        #expect(model.selection?.minY == 8 && published.count == 3)
    }

    @Test func pickerReportsNoPixelInDisplayGapsAndLeavesTheClipboardAlone() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture(withGap: true)
        let frames = try #require(try engine.takeDesktop(session: session))
        var preferences = ScreenshotPreferences()
        preferences.pickerEnabled = true
        try engine.applyCapturePreferences(session: session, preferences)
        let model = CaptureEditorModel(engine: engine, session: session, frames: frames,
            initialDisplay: 41, preferences: preferences, outputTasks: OutputTasks())
        var published: [String] = []
        model.publishPickedColor = { value in published.append(value); return true }
        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: -100, y: 0))
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 120, y: 100))
        model.perform(.picker)
        model.hover(at: CGPoint(x: -0.01, y: 42), display: 41)
        #expect(model.pickerReadout?.rgb == 0x2D_28_0A)
        let gap = CGPoint(x: 10, y: 42)
        model.hover(at: gap, display: 41)
        let readout = try #require(model.pickerReadout)
        #expect(readout.rgb == nil)
        model.drag(KIKI_DRAG_BEGIN, point: gap)
        model.drag(KIKI_DRAG_END, point: gap)
        #expect(published.isEmpty)
        model.hover(at: nil, display: 41)
        let right = CGPoint(x: 20.1, y: 42)
        model.hover(at: right, display: 42)
        #expect(model.pickerReadout?.rgb == 0xB4_28_0A)
        model.hover(at: nil, display: 41)
        #expect(model.pickerReadout?.display == 42)
        model.hover(at: CGPoint(x: 120, y: 42), display: 42)
        #expect(model.pickerReadout == nil)
    }

    @Test func sequenceRenumbersThroughDeletionHistoryAndStartsOverInANewSession() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture(width: 300, height: 180)
        let frames = try #require(try engine.takeDesktop(session: session))
        #expect(throws: EngineFailure.invalid) { try engine.edit(session: session, action: KIKI_SEQUENCE) }
        var preferences = ScreenshotPreferences()
        preferences.set(.sequence, enabled: true)
        try engine.applyCapturePreferences(session: session, preferences)
        let model = CaptureEditorModel(engine: engine, session: session, frames: frames,
            initialDisplay: 42, preferences: preferences, outputTasks: OutputTasks())
        model.perform(.fullScreen)
        model.perform(.sequence)
        #expect(model.nextSequence == 1 && model.sequenceSize == 28)
        func gesture(_ start: CGPoint, _ end: CGPoint) {
            model.drag(KIKI_DRAG_BEGIN, point: start)
            model.drag(KIKI_DRAG_END, point: end)
        }
        let points = (0..<12).map { index -> CGPoint in
            let x = 30 + (index % 4) * 60
            let y = 30 + (index / 4) * 50
            return CGPoint(x: x, y: y)
        }
        for point in points { gesture(point, point) }
        #expect(model.annotations?.items.map(\.number) == Array(1...12).map(UInt32.init))
        #expect(model.nextSequence == 13)
        gesture(points[4], points[4])
        model.perform(.delete)
        #expect(model.annotations?.items.map(\.number) == Array(1...11).map(UInt32.init))
        #expect(model.nextSequence == 12)
        let removed = try #require(model.annotations)
        let shiftedCenter = removed.withVertices(of: removed.items[4]) { vertices in
            vertices.first.map { CGPoint(x: $0.x, y: $0.y) }
        }
        #expect(shiftedCenter == points[5])
        model.perform(.undo)
        let restored = try #require(model.annotations)
        #expect(restored.nextSequence == 13)
        let restoredCenter = restored.withVertices(of: restored.items[4]) { vertices in
            vertices.first.map { CGPoint(x: $0.x, y: $0.y) }
        }
        #expect(restoredCenter == points[4])
        model.perform(.redo)
        #expect(model.nextSequence == 12)
        let last = CGPoint(x: 250, y: 148)
        gesture(last, last)
        #expect(model.annotations?.items.last?.number == 12)
        #expect(model.nextSequence == 13)

        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                          wheel1: 1, wheel2: 0, wheel3: 0))
        model.onSequenceSizeChanged = { preferences.sequenceSize = $0 }
        #expect(model.scrollSize(try #require(NSEvent(cgEvent: scroll))))
        #expect(model.sequenceSize == 30 && preferences.sequenceSize == 30 && model.nextSequence == 13)
        model.perform(.undo)
        #expect(model.sequenceSize == 28 && preferences.sequenceSize == 30)
        #expect(throws: EngineFailure.invalid) { try engine.setSequenceSize(session: session, size: 129) }
        model.perform(.sequence)
        #expect(!model.hasSequenceTool && model.annotations?.items.count == 12)

        engine.cancel(session: session)
        let next = try engine.beginEditorFixture(width: 100, height: 90)
        _ = try engine.takeDesktop(session: next)
        try engine.applyCapturePreferences(session: next, preferences)
        try engine.edit(session: next, action: KIKI_FULL_SCREEN, display: 42)
        try engine.edit(session: next, action: KIKI_SEQUENCE)
        let center = CGPoint(x: 40, y: 40)
        try drag(engine, next, from: center, to: center)
        let fresh = try engine.annotations(session: next)
        #expect(fresh.items.first?.number == 1 && fresh.items.first?.width == 30)
    }

    @Test func sequenceRendersCenteredDigitsAndClipsTransparentBadges() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture(width: 300, height: 180)
        let frames = try #require(try engine.takeDesktop(session: session))
        let frame = try #require(frames.first)
        let frozen = try #require(frame.makeImage())
        var preferences = ScreenshotPreferences()
        preferences.set(.sequence, enabled: true)
        preferences.sequenceSize = 32
        try engine.applyCapturePreferences(session: session, preferences)
        let model = CaptureEditorModel(engine: engine, session: session, frames: frames,
            initialDisplay: 42, preferences: preferences, outputTasks: OutputTasks())
        model.perform(.fullScreen)
        model.perform(.sequence)
        for index in 0..<10 {
            let x = 30 + (index % 5) * 52
            let y = 35 + (index / 5) * 58
            let center = CGPoint(x: x, y: y)
            model.drag(KIKI_DRAG_BEGIN, point: center)
            model.drag(KIKI_DRAG_END, point: center)
        }
        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: 30, y: 35))
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 2, y: 35))
        let history = try #require(model.annotations)
        #expect(history.withVertices(of: history.items[0]) { $0.first?.x } == 2)
        model.perform(.sequence)

        let red = { (r: UInt8, g: UInt8, b: UInt8, a: UInt8) in r > 165 && g < 100 && b < 130 && a > 235 }
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let export = try engine.export(session: session)
        let path = dir.appending(path: "编号.png")
        try export.encode().save(to: path.path)
        let image = try decode(Data(contentsOf: path))
        // Badge 10 is centered at (238, 93). Both sides of the inner area contain glyph ink.
        let leftDigit = CGRect(x: 228, y: 86, width: 10, height: 14)
        let rightDigit = CGRect(x: 238, y: 86, width: 10, height: 14)
        #expect(try pixelCount(image, leftDigit, where: red) > 12)
        #expect(try pixelCount(image, rightDigit, where: red) > 12)
        #expect(try rgba(image, x: 238, y: 82) == rgba(frozen, x: 238, y: 82))
        #expect(try pixelCount(image, CGRect(x: 252, y: 89, width: 2, height: 8), where: red) > 2)
        #expect(try pixelCount(image, CGRect(x: 0, y: 19, width: 8, height: 3), where: red) > 0)
        #expect(image.width == 300 && image.height == 180)

        let editor = CaptureEditor(model: model, image: frozen, frame: frame, safeArea: frame.bounds)
        for (scheme, scale) in [(ColorScheme.light, CGFloat(1)), (.dark, 2)] {
            let renderer = ImageRenderer(content: editor.canvas(colorScheme: scheme))
            renderer.scale = scale
            let bitmap = try #require(renderer.cgImage)
            let transform = CGAffineTransform(scaleX: scale, y: scale)
            #expect(try pixelCount(bitmap, leftDigit.applying(transform), where: red) > 12)
            #expect(try pixelCount(bitmap, rightDigit.applying(transform), where: red) > 12)
            #expect(try rgba(bitmap, x: Int(238 * scale), y: Int(82 * scale)) == rgba(image, x: 238, y: 82))
        }
        let jpegPath = dir.appending(path: "编号.jpeg")
        try export.encode(format: .jpeg).save(to: jpegPath.path)
        let jpeg = try decode(Data(contentsOf: jpegPath))
        #expect(jpeg.width == image.width && jpeg.height == image.height)
        #expect(try pixelCount(jpeg, leftDigit, where: red) > 0)
        #expect(try pixelCount(jpeg, rightDigit, where: red) > 0)
    }

    @Test func movingAndResizingMosaicShowsPixelationBeforeTheExactPreviewArrives() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture(width: 100, height: 90)
        let frames = try #require(try engine.takeDesktop(session: session))
        let frame = try #require(frames.first)
        let frozen = try #require(frame.makeImage())
        var preferences = ScreenshotPreferences()
        preferences.set(.mosaic, enabled: true)
        try engine.applyCapturePreferences(session: session, preferences)
        let model = CaptureEditorModel(engine: engine, session: session, frames: frames,
            initialDisplay: 42, preferences: preferences, outputTasks: OutputTasks())
        defer { model.invalidate() }
        model.perform(.fullScreen)
        model.perform(.mosaic)
        let editor = CaptureEditor(model: model, image: frozen, frame: frame, safeArea: frame.bounds)

        func sampleDrag(_ x: Int, _ y: Int) throws -> CGImage {
            #expect(model.mosaicPreview == nil)
            let renderer = ImageRenderer(content: editor.canvas(colorScheme: .light))
            let drawn = try #require(renderer.cgImage)
            let first = try rgba(drawn, x: x, y: y)
            let second = try rgba(drawn, x: x + 1, y: y)
            #expect(first.first == 100 && first.last == 255)
            #expect(first == second)
            return drawn
        }

        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: 14, y: 15))
        model.drag(KIKI_DRAG_UPDATE, point: CGPoint(x: 42, y: 39))
        _ = try sampleDrag(18, 19)
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 42, y: 39))

        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: 28, y: 27))
        model.drag(KIKI_DRAG_UPDATE, point: CGPoint(x: 64, y: 46))
        let moved = try sampleDrag(55, 41)
        #expect(try rgba(moved, x: 19, y: 19) == [100, 19, 19, 255])
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 64, y: 46))

        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: 78, y: 58))
        model.drag(KIKI_DRAG_UPDATE, point: CGPoint(x: 92, y: 74))
        _ = try sampleDrag(86, 64)
    }

    @Test func overlappingMosaicsReadFrozenPixelsAndStayBelowInkInPNG() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginEditorFixture(width: 100, height: 90)
        _ = try engine.takeDesktop(session: session)
        var preferences = ScreenshotPreferences()
        preferences.set(.mosaic, enabled: true)
        try engine.applyCapturePreferences(session: session, preferences)
        try engine.edit(session: session, action: KIKI_FULL_SCREEN, display: 42)
        try engine.edit(session: session, action: KIKI_ARROW)
        try drag(engine, session, from: CGPoint(x: 12, y: 29), to: CGPoint(x: 75, y: 29))
        try engine.edit(session: session, action: KIKI_MOSAIC)
        try drag(engine, session, from: CGPoint(x: 12, y: 12), to: CGPoint(x: 46, y: 36))
        try drag(engine, session, from: CGPoint(x: 58, y: 18), to: CGPoint(x: 20, y: 38))
        try engine.setMosaicSize(session: session, size: 8)
        #expect(throws: EngineFailure.invalid) { try engine.setMosaicSize(session: session, size: 65) }
        let snapshot = try #require(try engine.mosaicPreview(session: session))
        let preview = try #require(try snapshot.renderMosaics())
        #expect(preview.bounds == CGRect(x: 12, y: 12, width: 46, height: 26))
        #expect(try rgba(preview.image, x: 9, y: 7) == [100, 22, 24, 255])
        let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: path) }
        try engine.export(session: session).encode(cornerRadius: 8).save(to: path.path)
        let image = try decode(Data(contentsOf: path))
        #expect(try rgba(image, x: 21, y: 19) == rgba(preview.image, x: 9, y: 7))
        #expect(try rgba(image, x: 32, y: 29).prefix(3) == [255, 59, 64])
        #expect(try rgba(image, x: 0, y: 0) == [0, 0, 0, 0])
    }

    @Test func mosaicCrossesDisplayTilesWithoutFillingGapsAndClipsAtSelectionEdge() throws {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture(withGap: true)
        _ = try engine.takeDesktop(session: session)
        var preferences = ScreenshotPreferences()
        preferences.set(.mosaic, enabled: true)
        preferences.mosaicSize = 64
        try engine.applyCapturePreferences(session: session, preferences)
        try drag(engine, session, from: CGPoint(x: -100, y: 0), to: CGPoint(x: 120, y: 100))
        try engine.edit(session: session, action: KIKI_MOSAIC)
        try drag(engine, session, from: CGPoint(x: -5, y: 20), to: CGPoint(x: 25, y: 48))
        let composed = try engine.export(session: session).render()
        #expect(try rgba(composed, x: 195, y: 41) == [113, 40, 10, 255])
        #expect(try rgba(composed, x: 245, y: 41) == [113, 40, 10, 255])
        #expect(try rgba(composed, x: 220, y: 41) == [0, 0, 0, 0])
        try drag(engine, session, from: CGPoint(x: 120, y: 50), to: CGPoint(x: 23, y: 50))
        let clipped = try engine.export(session: session).render()
        let preview = try #require(try engine.mosaicPreview(session: session)?.renderMosaics())
        #expect(clipped.width == 246 && preview.image.width == 56)
        #expect(try rgba(clipped, x: 245, y: 41) == [96, 40, 10, 255])
        #expect(try rgba(preview.image, x: 55, y: 1) == rgba(clipped, x: 245, y: 41))
        #expect(try rgba(clipped, x: 220, y: 41) == [0, 0, 0, 0])
        try drag(engine, session, from: CGPoint(x: 23, y: 50), to: CGPoint(x: 120, y: 50))
        #expect(try rgba(engine.export(session: session).render(), x: 245, y: 41) == [113, 40, 10, 255])
    }

    private func liveTextEditor(_ content: String, preferences: ScreenshotPreferences = ScreenshotPreferences())
        throws -> (CaptureEditorModel, CaptureTextView) {
        let engine = try RustEngineClient()
        let session = try engine.beginMixedFixture()
        let captured = try engine.takeDesktop(session: session)
        let frames = try #require(captured)
        let model = CaptureEditorModel(engine: engine, session: session, frames: frames, initialDisplay: 41,
                                       preferences: preferences, outputTasks: OutputTasks())
        model.drag(KIKI_DRAG_BEGIN, point: CGPoint(x: -100, y: 0))
        model.drag(KIKI_DRAG_END, point: CGPoint(x: 100, y: 100))
        model.perform(.text)
        let point = CGPoint(x: -55, y: 29)
        model.drag(KIKI_DRAG_BEGIN, point: point)
        model.drag(KIKI_DRAG_END, point: point)
        let draft = try #require(model.textDraft)
        let input = CaptureTextView(frame: .zero)
        input.string = content
        model.connectTextInput(input, draftID: draft.id)
        return (model, input)
    }

    private func waitForOutput(_ model: CaptureEditorModel) async throws {
        for await busy in model.$busy.values {
            if !busy { break }
        }
        try #require(!model.busy)
    }

    private func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    private func desktopPoint(_ point: CGPoint, _ layout: KikiRenderLayout) -> CGPoint {
        CGPoint(x: layout.x + point.x / layout.sx, y: layout.y + point.y / layout.sy)
    }

    private func pixelCount(_ image: CGImage, _ area: CGRect,
                            where matches: (UInt8, UInt8, UInt8, UInt8) -> Bool) throws -> Int {
        let crop = try #require(image.cropping(to: area))
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height,
                bitsPerComponent: 8, bytesPerRow: crop.width * 4, space: sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        return stride(from: 0, to: bytes.count, by: 4).count { index in
            matches(bytes[index], bytes[index + 1], bytes[index + 2], bytes[index + 3])
        }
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
