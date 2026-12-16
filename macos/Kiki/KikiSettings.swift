import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

struct KikiSettings: View {
    @ObservedObject var state: CaptureState
    @ObservedObject var preferences: PreferencesStore
    @ObservedObject var loginItem: LoginItemSettings
    @ObservedObject var pins: PinnedImages
    let onStartCapture: () -> Void
    let onShortcut: (CaptureShortcut) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var windowState = SettingsWindowState()

    private var accent: Color { Color.kikiAccent(colorScheme) }
    private var pane: SettingsPane { windowState.pane }

    var body: some View {
        VStack(spacing: 0) {
            navigation
            Divider()
            Form {
                switch pane {
                case .general: general
                case .shortcuts: shortcuts
                case .capture: capture.disabled(!preferences.canEdit)
                case .pinned: pinned
                case .appearance: appearance
                case .about: about
                }
            }
            .formStyle(.grouped)
            .accessibilityLabel(pane.title)
            Divider()
            footer
        }
        .tint(accent)
        .onChange(of: preferences.values.lastPane, initial: true) { _, saved in windowState.pane = saved }
        .onChange(of: state.statusMessage, initial: true) { _, message in
            if message != nil { windowState.pane = .general }
        }
    }

    private var navigation: some View {
        HStack(spacing: 6) {
            ForEach(SettingsPane.allCases, id: \.self) { item in
                Button { open(item) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.icon).font(.system(size: 17, weight: .medium))
                        Text(item.title).font(.caption)
                    }
                    .foregroundStyle(pane == item ? accent : Color.secondary)
                    .frame(maxWidth: 69, minHeight: 48)
                    .background(pane == item ? accent.opacity(0.14) : .clear,
                                in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(pane == item ? .isSelected : [])
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func open(_ item: SettingsPane) {
        windowState.pane = item
        preferences.update { $0.lastPane = item }
    }

    private var general: some View {
        Group {
            Section("截图入口") {
                LabeledContent("全局快捷键", value: state.shortcut.displayName)
                Button("开始截图", action: onStartCapture)
                    .buttonStyle(.borderedProminent)
            }
            Section("启动与后台") {
                Toggle("登录时启动", isOn: Binding(
                    get: { loginItem.status == .enabled },
                    set: { loginItem.setEnabled($0) }
                ))
                .toggleStyle(.switch)
                .disabled(loginItem.status == .requiresApproval)
                LabeledContent("系统状态", value: loginItem.status.title)
                if loginItem.status == .requiresApproval {
                    Text("请在系统设置的「登录项」中允许 kiki。").foregroundStyle(.secondary)
                    Button("取消登录启动请求") { loginItem.setEnabled(false) }
                }
                if let error = loginItem.errorMessage {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
                HStack {
                    Button("打开系统登录项") { SMAppService.openSystemSettingsLoginItems() }
                    Button("重新检查") { loginItem.refresh() }
                }
            }
            Section("屏幕录制") {
                LabeledContent("权限状态", value: state.permissionGranted ? "已允许" : "未允许")
                Text(state.statusMessage ?? "kiki 仅在截图时读取屏幕，不采集声音。")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("打开系统设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("重新检查") { state.refreshPermission() }
                }
            }
            Section("设置文件") {
                Button("打开设置文件夹") {
                    Task { @MainActor in
                        do {
                            let directory = try await preferences.prepareDirectory()
                            windowState.folderError = !NSWorkspace.shared.open(directory)
                        } catch { windowState.folderError = true }
                    }
                }
                if windowState.folderError { Text("无法打开设置文件夹。").foregroundStyle(.secondary) }
            }
        }
    }

    private var shortcuts: some View {
        Group {
            Section("截图快捷键") {
                LabeledContent("当前快捷键", value: state.shortcut.displayName)
                ShortcutRecorder(onRecord: onShortcut)
                Text("按住 Control、Option 或 Command，再按一个键。按 Esc 取消录入。")
                    .foregroundStyle(.secondary)
                if let error = state.shortcutError {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
                Button("恢复默认快捷键") { onShortcut(.standard) }
            }
            Section("编辑快捷键") {
                LabeledContent("复制截图", value: "回车")
                LabeledContent("保存截图", value: "⌘S")
                LabeledContent("创建贴图", value: "⇧⌘P")
                LabeledContent("撤销 / 重做", value: "⌘Z / ⇧⌘Z")
                LabeledContent("移动选区", value: "按住空格拖动")
                LabeledContent("选择当前屏幕", value: "F")
                LabeledContent("取消当前操作", value: "Esc")
            }
            Section("贴图快捷键") {
                LabeledContent("复制 / 保存", value: "⌘C / ⌘S")
                LabeledContent("恢复原始比例", value: "⌘0")
                LabeledContent("关闭当前贴图", value: "Esc / ⌘W")
            }
        }
    }

    private var capture: some View {
        let screenshot = preferences.values.screenshot
        return Group {
            Section("工具条") {
                Button {
                    windowState.toolsExpanded.toggle()
                } label: {
                    ToolbarPreview(preferences: screenshot)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .overlay(alignment: .trailing) {
                            Image(systemName: windowState.toolsExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("截图工具条与工具开关")
                .accessibilityValue(windowState.toolsExpanded ? "已展开" : "已收起")
                if windowState.toolsExpanded {
                    ForEach(CaptureAction.toolbarTools, id: \.self) { action in
                        if let tool = action.drawingTool {
                            Toggle(isOn: Binding(
                                get: { preferences.values.screenshot.includes(tool) },
                                set: { value in preferences.update { $0.screenshot.set(tool, enabled: value) } }
                            )) {
                                Label { Text(action.label) } icon: { CaptureActionIcon(action: action) }
                            }
                            .toggleStyle(.switch)
                        }
                    }
                    Toggle(isOn: Binding(
                        get: { preferences.values.screenshot.pickerEnabled },
                        set: { value in preferences.update { $0.screenshot.pickerEnabled = value } }
                    )) {
                        Label { Text(CaptureAction.picker.label) } icon: { CaptureActionIcon(action: .picker) }
                    }
                    .toggleStyle(.switch)
                }
                Toggle("显示操作提示", isOn: Binding(
                    get: { preferences.values.screenshot.showsHints },
                    set: { value in preferences.update { $0.screenshot.showsHints = value } }
                )).toggleStyle(.switch)
            }
            if DrawingTool.allCases.contains(where: screenshot.includes) {
                Section("默认标注样式") {
                    if DrawingTool.allCases.contains(where: { $0.sizeParameter.usesPalette && screenshot.includes($0) }) {
                        LabeledContent("标注颜色") {
                            AnnotationPalette(selection: screenshot.color) { rgb in
                                preferences.update { $0.screenshot.color = rgb }
                            }
                        }
                    }
                    ForEach(DrawingTool.allCases.filter(screenshot.includes), id: \.self) { tool in
                        sizeSlider(tool, value: screenshot[size: tool])
                    }
                }
            }
            Section(screenshot.outputFormat == .png ? "保存与圆角" : "保存") {
                LabeledContent("默认保存格式") {
                    Picker("默认保存格式", selection: Binding(
                        get: { preferences.values.screenshot.outputFormat },
                        set: { format in preferences.update { $0.screenshot.setOutputFormat(format) } }
                    )) {
                        ForEach(ScreenshotFormat.allCases, id: \.self) { format in
                            Text(format.label).tag(format)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 132)
                }
                if screenshot.outputFormat == .png { cornerRadiusRow(screenshot.cornerRadius) }
            }
            Section {
                Button("恢复截图默认设置") { preferences.resetScreenshot() }
                Text("工具与默认样式用于下一次截图。").foregroundStyle(.secondary)
            }
        }
    }

    private func sizeSlider(_ tool: DrawingTool, value: Int) -> some View {
        HStack(spacing: 8) {
            Text(tool.sizeLabel)
            Spacer(minLength: 8)
            SettingsSizeSlider(parameter: .annotation(tool), preferences: preferences)
                .frame(width: 190, height: 18)
            Text("\(value) px")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private func cornerRadiusRow(_ radius: UInt16) -> some View {
        HStack(spacing: 16) {
            Canvas { context, size in
                let tile: CGFloat = 12
                let rows = Int(ceil(size.height / tile))
                let columns = Int(ceil(size.width / tile))
                for row in 0..<rows {
                    for column in 0..<columns {
                        let cell = CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile)
                        context.fill(Path(cell), with: .color(.primary.opacity((row + column).isMultiple(of: 2) ? 0.06 : 0.12)))
                    }
                }
                let sample = CGRect(origin: .zero, size: size).insetBy(dx: 12, dy: 8)
                let previewRadius = CGFloat(radius) / CGFloat(ScreenshotPreferences.cornerRadiusRange.upperBound)
                    * sample.height / 2
                context.fill(Path(roundedRect: sample, cornerRadius: previewRadius, style: .circular),
                             with: .color(accent))
            }
            .frame(width: 132, height: 64)
            .clipped()
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)

            HStack(spacing: 8) {
                SettingsSizeSlider(parameter: .cornerRadius, preferences: preferences)
                    .frame(height: 18)
                Text(radius == 0 ? "无" : "\(radius) px")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 6)
    }

    private var appearance: some View {
        Section("主题") {
            Picker("主题", selection: Binding(
                get: { preferences.values.appearance },
                set: { value in preferences.update { $0.appearance = value } }
            )) {
                ForEach(KikiAppearance.allCases, id: \.self) { option in Text(option.title).tag(option) }
            }
            .pickerStyle(.segmented)
            .disabled(!preferences.canEdit)
            ToolbarPreview(preferences: preferences.values.screenshot)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityLabel("当前主题的截图工具条预览")
        }
    }

    private var pinned: some View {
        Group {
            Section("窗口操作") {
                Text("截图时点击图钉或按 ⇧⌘P，将图片固定在其他窗口上方。")
                LabeledContent("移动", value: "拖动贴图")
                LabeledContent("缩放", value: "滚轮或触控板捏合")
                LabeledContent("恢复原始比例", value: "⌘0")
                LabeledContent("复制、保存或关闭", value: "悬停显示工具条")
                Text("保存和复制使用原图尺寸。").foregroundStyle(.secondary)
            }
            Section {
                Button("关闭全部贴图") { pins.closeAll() }.disabled(pins.isEmpty)
            }
        }
    }

    private var about: some View {
        Group {
            Section("kiki") {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                if let version, let build { LabeledContent("版本", value: "\(version) (\(build))") }
                if let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil)
                    ?? Bundle.main.url(forResource: "LICENSE", withExtension: "txt") {
                    Button("查看许可") { NSWorkspace.shared.open(license) }
                }
            }
            Section("使用帮助") {
                Text("点菜单栏猫爪或按 \(state.shortcut.displayName) 开始截图，单击选择窗口或拖动框选。")
                Text("在选区内标注后，按回车复制并用 ⌘V 粘贴。按 ⌘S 保存，或按 ⇧⌘P 贴图。")
                Button("查看编辑快捷键") { open(.shortcuts) }
                Button("查看贴图操作") { open(.pinned) }
                if preferences.values.screenshot.includes(.mosaic) {
                    Text("拖出马赛克区域后，可拖动内部或控制点。滚轮与颗粒大小滑块用于调节颗粒。")
                }
                if preferences.values.screenshot.includes(.sequence) {
                    Text("单击插入下一个编号，拖动已有编号可移动。滚轮和直径滑块用于调整大小。")
                }
                if preferences.values.screenshot.pickerEnabled {
                    Text("使用取色工具时，每按一次 Shift 切换格式，单击复制当前颜色。")
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            switch preferences.status {
            case .loading: Label("正在读取设置…", systemImage: "ellipsis")
            case .saved: Label("设置已保存", systemImage: "checkmark").foregroundStyle(accent)
            case .saving: Label("正在保存设置…", systemImage: "ellipsis")
            case .damaged:
                Label("设置文件损坏，当前使用默认值。", systemImage: "exclamationmark.circle")
                Button("保存默认值") { preferences.retry() }
            case .failed:
                Label("设置保存失败。", systemImage: "exclamationmark.circle")
                Button("重试保存") { preferences.retry() }
            case .readFailed:
                Label("无法读取设置，当前使用默认值。", systemImage: "exclamationmark.circle")
                Button("重新读取") { Task { await preferences.reloadAfterReadFailure() } }
            case .protectedVersion(let version):
                Label("设置来自较新版本（\(version)），当前只读。", systemImage: "lock")
            case .readOnly:
                Label("无法读取此设置文件，当前只读。", systemImage: "lock")
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

private final class SettingsWindowState: ObservableObject {
    @Published var pane = SettingsPane.general
    @Published var toolsExpanded = false
    @Published var folderError = false
}

private struct ToolbarPreview: View {
    let preferences: ScreenshotPreferences

    var body: some View {
        GeometryReader { bounds in
            let layout = CaptureToolbarLayout(actions: CaptureAction.toolbar(for: preferences),
                                              width: bounds.size.width, buttonSize: CGSize(width: 25, height: 24),
                                              padding: CGSize(width: 4, height: 4))
            CaptureToolbarStrip(layout: layout) { button in
                Group {
                    switch button.id {
                    case .action(let action):
                        CaptureActionIcon(action: action)
                            .foregroundStyle(action == .undo ? .secondary : .primary)
                    case .more:
                        Image(systemName: "ellipsis")
                    }
                }
                .font(.system(size: 12))
            }
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
            .position(x: bounds.size.width / 2, y: bounds.size.height / 2)
        }
        .frame(height: 32)
        .accessibilityElement(children: .ignore)
    }
}

private extension SettingsPane {
    var title: String {
        switch self {
        case .general: return "通用"
        case .shortcuts: return "快捷键"
        case .capture: return "截图"
        case .pinned: return "贴图"
        case .appearance: return "外观"
        case .about: return "关于"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "keyboard"
        case .capture: return "viewfinder"
        case .pinned: return "pin"
        case .appearance: return "circle.lefthalf.filled"
        case .about: return "info.circle"
        }
    }
}

private extension SMAppService.Status {
    var title: String {
        switch self {
        case .notRegistered: return "已关闭"
        case .enabled: return "已开启"
        case .requiresApproval: return "待批准"
        case .notFound: return "找不到登录项"
        @unknown default: return "状态不可用"
        }
    }
}

private extension KikiAppearance {
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let onRecord: (CaptureShortcut) -> Void

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton(title: "录入快捷键…", target: nil, action: nil)
        button.bezelStyle = .rounded
        button.target = button
        button.action = #selector(RecorderButton.start)
        button.onRecord = onRecord
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) { button.onRecord = onRecord }
}

private final class RecorderButton: NSButton {
    var onRecord: ((CaptureShortcut) -> Void)?
    private var recording = false
    override var acceptsFirstResponder: Bool { true }

    @objc func start() {
        guard window?.makeFirstResponder(self) == true else { return }
        recording = true
        title = "请按下快捷键"
    }

    override func resignFirstResponder() -> Bool {
        finish()
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if recording, window?.firstResponder === self { return record(event) }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !recording || !record(event) { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { finish() }

    private func finish() {
        recording = false
        title = "录入快捷键…"
    }

    private func record(_ event: NSEvent) -> Bool {
        if event.keyCode == kVK_Escape { finish(); return true }
        if event.isARepeat { return true }
        var modifiers: UInt32 = 0
        if event.modifierFlags.contains(.control) { modifiers |= UInt32(controlKey) }
        if event.modifierFlags.contains(.option) { modifiers |= UInt32(optionKey) }
        if event.modifierFlags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if event.modifierFlags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        onRecord?(CaptureShortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers))
        finish()
        return true
    }
}

extension CaptureShortcut {
    var displayName: String {
        let symbols: [(UInt32, String)] = [(UInt32(controlKey), "⌃"), (UInt32(optionKey), "⌥"),
                                          (UInt32(shiftKey), "⇧"), (UInt32(cmdKey), "⌘")]
        let prefix = symbols.compactMap { modifiers & $0.0 == 0 ? nil : $0.1 }.joined()
        return prefix + keyName
    }

    private var keyName: String {
        let names: [UInt32: String] = [36: "↩", 48: "⇥", 49: "空格", 51: "⌫", 123: "←",
                                      124: "→", 125: "↓", 126: "↑"]
        if let name = names[keyCode] { return name }
        if let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let rawData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(rawData).takeUnretainedValue()
            if let bytes = CFDataGetBytePtr(data) {
                return translatedName(bytes) ?? "键 \(keyCode)"
            }
        }
        return "键 \(keyCode)"
    }

    private func translatedName(_ bytes: UnsafePointer<UInt8>) -> String? {
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let result = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                                   UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                   &deadKeyState, characters.count, &length, &characters)
        guard result == noErr, length > 0 else { return nil }
        let name = String(decoding: characters.prefix(length), as: UTF16.self)
        guard name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return name.uppercased()
    }
}
