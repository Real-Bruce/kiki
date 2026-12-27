import Combine
import Foundation

enum SettingsPane: String, CaseIterable, Codable, Sendable {
    case general, shortcuts, capture, pinned, appearance, about
}

enum KikiAppearance: String, CaseIterable, Codable, Sendable {
    case system, light, dark
}

enum ScreenshotFormat: String, CaseIterable, Codable, Sendable {
    case png, jpeg

    var label: String { rawValue.uppercased() }

    func fileName(for proposedName: String) -> String {
        let name = proposedName as NSString
        let knownExtensions = ["png", "jpg", "jpeg"]
        let stem = knownExtensions.contains(name.pathExtension.lowercased())
            ? name.deletingPathExtension : proposedName
        return "\(stem).\(rawValue)"
    }

    func matchesFileExtension(of url: URL) -> Bool { url.pathExtension.lowercased() == rawValue }
}

enum DrawingTool: UInt8, CaseIterable, Sendable {
    case rectangle = 1, arrow = 2, pen = 4, text = 8, mosaic = 16, sequence = 32

    var sizeParameter: AnnotationSize {
        switch self {
        case .text: return .text
        case .mosaic: return .mosaic
        case .sequence: return .sequence
        default: return .stroke
        }
    }

    var sizeLabel: String {
        switch self {
        case .rectangle: return "矩形线宽"
        case .arrow: return "箭头线宽"
        case .pen: return "画笔线宽"
        case .text: return "文字字号"
        case .mosaic: return "马赛克颗粒大小"
        case .sequence: return "编号直径"
        }
    }
}

struct ScreenshotPreferences: Codable, Equatable, Sendable {
    static let cornerRadiusRange = 0...256

    var tools: UInt8 = 15
    var longCaptureEnabled = false
    var showsHints = true
    var color: UInt32 = 0xFF3B40
    var rectangleWidth: UInt8 = 3
    var arrowWidth: UInt8 = 3
    var penWidth: UInt8 = 3
    var textSize: UInt16 = 24
    var mosaicSize: UInt16 = 12
    var sequenceSize: UInt16 = 28
    private(set) var outputFormat = ScreenshotFormat.png
    private(set) var cornerRadius: UInt16 = 0

    private enum CodingKeys: String, CodingKey {
        case tools, longCaptureEnabled, showsHints, color, rectangleWidth, arrowWidth, penWidth, textSize
        case outputFormat, cornerRadius, mosaicSize, sequenceSize
    }

    init() {}

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        tools = try fields.decode(UInt8.self, forKey: .tools)
        longCaptureEnabled = try fields.decodeIfPresent(Bool.self, forKey: .longCaptureEnabled) ?? false
        showsHints = try fields.decode(Bool.self, forKey: .showsHints)
        color = try fields.decode(UInt32.self, forKey: .color)
        rectangleWidth = try fields.decode(UInt8.self, forKey: .rectangleWidth)
        arrowWidth = try fields.decode(UInt8.self, forKey: .arrowWidth)
        penWidth = try fields.decode(UInt8.self, forKey: .penWidth)
        textSize = try fields.decode(UInt16.self, forKey: .textSize)
        mosaicSize = try fields.decodeIfPresent(UInt16.self, forKey: .mosaicSize) ?? 12
        sequenceSize = try fields.decodeIfPresent(UInt16.self, forKey: .sequenceSize) ?? 28
        outputFormat = try fields.decodeIfPresent(ScreenshotFormat.self, forKey: .outputFormat) ?? .png
        let radius = try fields.decodeIfPresent(UInt16.self, forKey: .cornerRadius) ?? 0
        cornerRadius = outputFormat == .png ? radius : 0
    }

    mutating func setOutputFormat(_ format: ScreenshotFormat) {
        outputFormat = format
        if format == .jpeg { cornerRadius = 0 }
    }

    mutating func setCornerRadius(_ value: Int) {
        guard outputFormat == .png, Self.cornerRadiusRange.contains(value) else { return }
        cornerRadius = UInt16(value)
    }

    func includes(_ tool: DrawingTool) -> Bool { tools & tool.rawValue != 0 }

    var pickerEnabled: Bool {
        get { tools & 64 != 0 }
        set { if newValue { tools |= 64 } else { tools &= ~64 } }
    }

    mutating func set(_ tool: DrawingTool, enabled: Bool) {
        if enabled { tools |= tool.rawValue } else { tools &= ~tool.rawValue }
    }

    subscript(size tool: DrawingTool) -> Int {
        get {
            switch tool {
            case .rectangle: return Int(rectangleWidth)
            case .arrow: return Int(arrowWidth)
            case .pen: return Int(penWidth)
            case .text: return Int(textSize)
            case .mosaic: return Int(mosaicSize)
            case .sequence: return Int(sequenceSize)
            }
        }
        set {
            guard tool.sizeParameter.range.contains(newValue) else { return }
            switch tool {
            case .rectangle: rectangleWidth = UInt8(newValue)
            case .arrow: arrowWidth = UInt8(newValue)
            case .pen: penWidth = UInt8(newValue)
            case .text: textSize = UInt16(newValue)
            case .mosaic: mosaicSize = UInt16(newValue)
            case .sequence: sequenceSize = UInt16(newValue)
            }
        }
    }

    var valid: Bool {
        tools <= 127 && color <= 0xFFFFFF
            && DrawingTool.allCases.allSatisfy { $0.sizeParameter.range.contains(self[size: $0]) }
            && Self.cornerRadiusRange.contains(Int(cornerRadius))
    }
}

struct KikiPreferences: Codable, Equatable, Sendable {
    static let currentVersion = 6
    var version = Self.currentVersion
    var screenshot = ScreenshotPreferences()
    var appearance = KikiAppearance.system
    var lastPane = SettingsPane.general
    var saveDirectory: String?

    var valid: Bool {
        version == Self.currentVersion && screenshot.valid
            && (saveDirectory.map { $0.hasPrefix("/") && !$0.utf8.contains(0) && $0.utf8.count <= 8192 } ?? true)
    }
}

enum PreferencesRead: Equatable, Sendable {
    case missing, loaded(KikiPreferences), damaged, future(Int)
}

enum PreferencesFileError: Error, Equatable {
    case future(Int), oversized, notAFile, invalid
}

protocol PreferencesStorage: Sendable {
    func read() async throws -> PreferencesRead
    func write(_ preferences: KikiPreferences) async throws
    func prepareDirectory() async throws -> URL
}

actor PreferencesFile: PreferencesStorage {
    static let standardDirectory = URL.applicationSupportDirectory.appending(path: "kiki", directoryHint: .isDirectory)
    private static let maximumBytes = 64 * 1024
    private let directory: URL
    private var file: URL { directory.appending(path: "preferences.json") }

    init(directory: URL = PreferencesFile.standardDirectory) { self.directory = directory }

    func read() throws -> PreferencesRead {
        let accountFile: FileHandle
        do {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { throw PreferencesFileError.notAFile }
            accountFile = try FileHandle(forReadingFrom: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        }
        defer { try? accountFile.close() }
        let contents = try accountFile.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard contents.count <= Self.maximumBytes else { throw PreferencesFileError.oversized }
        let decoder = JSONDecoder()
        struct Version: Decodable { let version: Int }
        guard let header = try? decoder.decode(Version.self, from: contents) else { return .damaged }
        if header.version > KikiPreferences.currentVersion { return .future(header.version) }
        guard (1...KikiPreferences.currentVersion).contains(header.version),
              var preferences = try? decoder.decode(KikiPreferences.self, from: contents) else { return .damaged }
        preferences.version = KikiPreferences.currentVersion
        guard preferences.valid else { return .damaged }
        return .loaded(preferences)
    }

    func write(_ preferences: KikiPreferences) throws {
        guard preferences.valid else { throw PreferencesFileError.invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(preferences)
        _ = try prepareDirectory()
        switch try read() {
        case .future(let version): throw PreferencesFileError.future(version)
        case .damaged:
            let backup = directory.appending(path: "preferences-damaged-\(UUID().uuidString).json")
            try FileManager.default.moveItem(at: file, to: backup)
        default: break
        }
        try data.write(to: file, options: .atomic)
    }

    func prepareDirectory() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

@MainActor
final class PreferencesStore: ObservableObject {
    enum Status: Equatable {
        case loading, saved, saving, damaged, protectedVersion(Int), readOnly, readFailed, failed
    }

    @Published private(set) var values = KikiPreferences()
    @Published private(set) var status = Status.loading
    var appearanceChanged: ((KikiAppearance) -> Void)?

    private let storage: any PreferencesStorage
    private let debounce: Duration
    private var saved: KikiPreferences?
    private var dirty = false
    private var loaded = false
    private var loading: Task<Void, Never>?
    private var delayedWrite: Task<Void, Never>?
    private var writing: Task<Void, Never>?

    init(storage: any PreferencesStorage = PreferencesFile(), debounce: Duration = .milliseconds(220)) {
        self.storage = storage
        self.debounce = debounce
    }

    var canEdit: Bool {
        switch status {
        case .loading, .protectedVersion, .readOnly, .readFailed: return false
        default: return true
        }
    }

    var needsFlush: Bool { dirty || writing != nil }

    func load() async {
        if loaded { return }
        if let loading { await loading.value; return }
        let task = Task { @MainActor [self] in
            defer { loaded = true; loading = nil }
            do {
                switch try await storage.read() {
                case .loaded(let file):
                    values = file
                    saved = file
                    appearanceChanged?(file.appearance)
                    status = .saved
                case .missing:
                    saved = values
                    status = .saved
                case .damaged: status = .damaged
                case .future(let version): status = .protectedVersion(version)
                }
            } catch PreferencesFileError.oversized {
                status = .readOnly
            } catch PreferencesFileError.notAFile {
                status = .readOnly
            } catch {
                status = .readFailed
            }
        }
        loading = task
        await task.value
    }

    func reloadAfterReadFailure() async {
        guard status == .readFailed else { return }
        loaded = false
        status = .loading
        await load()
    }

    func update(_ change: (inout KikiPreferences) -> Void) {
        guard canEdit else { return }
        var next = values
        change(&next)
        guard next != values, next.valid else { return }
        let oldAppearance = values.appearance
        values = next
        if next.appearance != oldAppearance { appearanceChanged?(next.appearance) }
        dirty = next != saved || writing != nil
        status = dirty ? .saving : .saved
        scheduleWrite(after: debounce)
    }

    func setScreenshotSize(_ size: Int, for tool: DrawingTool) {
        update { $0.screenshot[size: tool] = size }
    }

    func resetScreenshot() { update { $0.screenshot = ScreenshotPreferences() } }

    func retry() {
        guard canEdit else { return }
        dirty = true
        status = .saving
        scheduleWrite(after: .zero)
    }

    func prepareDirectory() async throws -> URL { try await storage.prepareDirectory() }

    func flush() async {
        // A flush still drains edits made during an in-flight write. Each pass uses the latest values.
        while needsFlush && canEdit {
            delayedWrite?.cancel()
            delayedWrite = nil
            if let writing {
                await writing.value
            } else {
                startWrite(retryOnFailure: false)
                await writing?.value
                if status == .failed { return }
            }
        }
    }

    private func scheduleWrite(after delay: Duration, retryOnFailure: Bool = true) {
        delayedWrite?.cancel()
        delayedWrite = nil
        guard dirty, writing == nil else { return }
        delayedWrite = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.delayedWrite = nil
            self?.startWrite(retryOnFailure: retryOnFailure)
        }
    }

    private func startWrite(retryOnFailure: Bool) {
        guard canEdit, dirty, writing == nil else { return }
        let snapshot = values
        writing = Task { @MainActor [self] in
            var retry = false
            var failure = false
            do {
                try await storage.write(snapshot)
                saved = snapshot
                dirty = values != snapshot
                status = dirty ? .saving : .saved
            } catch PreferencesFileError.future(let version) {
                dirty = false
                status = .protectedVersion(version)
            } catch PreferencesFileError.oversized {
                dirty = false
                status = .readOnly
            } catch PreferencesFileError.notAFile {
                dirty = false
                status = .readOnly
            } catch {
                failure = true
                retry = retryOnFailure
                status = .failed
            }
            writing = nil
            if retry { scheduleWrite(after: .milliseconds(700), retryOnFailure: false) }
            else if !failure { scheduleWrite(after: debounce) }
        }
    }
}
