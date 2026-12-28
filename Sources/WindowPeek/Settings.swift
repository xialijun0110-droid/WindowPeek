import AppKit
import ApplicationServices
import Carbon
import ServiceManagement
import Sparkle
import SwiftUI
import UniformTypeIdentifiers

enum SwitchMode: String {
    case browse, holdToSwitch, holdToBrowse
}

final class Preferences: ObservableObject {
    private let defaults: UserDefaults

    @Published var shortcut: Shortcut {
        didSet {
            do {
                defaults.set(try JSONEncoder().encode(shortcut), forKey: "shortcut")
            } catch {
                NSLog("WindowPeek 无法保存快捷键：%@", error.localizedDescription)
            }
        }
    }
    @Published var switchMode: SwitchMode { didSet { defaults.set(switchMode.rawValue, forKey: "switchMode") } }
    @Published var thumbnailWidth: Double { didSet { defaults.set(thumbnailWidth, forKey: "thumbnailWidth") } }
    @Published var columns: Int { didSet { defaults.set(columns, forKey: "columns") } }
    @Published var opacity: Double { didSet { defaults.set(opacity, forKey: "opacity") } }
    @Published var blur: Bool { didSet { defaults.set(blur, forKey: "blur") } }
    @Published var includeOffscreen: Bool { didSet { defaults.set(includeOffscreen, forKey: "includeOffscreen") } }
    @Published var preloadPreviews: Bool { didSet { defaults.set(preloadPreviews, forKey: "preloadPreviews") } }
    @Published var excluded: [String] { didSet { defaults.set(excluded, forKey: "excluded") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            "thumbnailWidth": 248.0, "opacity": 0.55, "blur": true, "includeOffscreen": true,
            "preloadPreviews": true
        ])
        shortcut = defaults.data(forKey: "shortcut").flatMap {
            try? JSONDecoder().decode(Shortcut.self, from: $0)
        } ?? .optionTab
        // 旧版只保存了是否松手切换，升级时沿用原来的选择。
        switchMode = defaults.string(forKey: "switchMode").flatMap(SwitchMode.init(rawValue:))
            ?? (defaults.bool(forKey: "holdToSwitch") ? .holdToSwitch : .browse)
        thumbnailWidth = min(360, max(168, defaults.double(forKey: "thumbnailWidth")))
        columns = min(8, max(0, defaults.integer(forKey: "columns")))
        opacity = min(1, max(0.1, defaults.double(forKey: "opacity")))
        blur = defaults.bool(forKey: "blur")
        includeOffscreen = defaults.bool(forKey: "includeOffscreen")
        preloadPreviews = defaults.bool(forKey: "preloadPreviews")
        excluded = defaults.stringArray(forKey: "excluded") ?? []
    }
}

@MainActor
final class SettingsController: NSObject, ObservableObject, NSWindowDelegate {
    private let preferences: Preferences
    fileprivate let updater: SPUUpdater
    private var updateObservation: NSKeyValueObservation?
    private let changeShortcut: (Shortcut) -> String?
    private let preview: () -> Void
    private var window: NSWindow?
    private var keyMonitor: Any?

    @Published fileprivate var tab = 0
    @Published fileprivate var message: String?
    @Published fileprivate var screenAllowed = false
    @Published fileprivate var accessibilityAllowed = false
    @Published fileprivate var loginStatus = SMAppService.Status.notRegistered
    @Published private(set) var isRecording = false

    init(
        preferences: Preferences, updater: SPUUpdater,
        changeShortcut: @escaping (Shortcut) -> String?, preview: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.updater = updater
        self.changeShortcut = changeShortcut
        self.preview = preview
        super.init()
        // Sparkle 负责持久化和重排检查时间，界面只观察真实开关状态。
        updateObservation = updater.observe(\.automaticallyChecksForUpdates, options: .prior) { [weak self] _, change in
            if change.isPrior { self?.objectWillChange.send() }
        }
    }

    func show() {
        if window == nil {
            let view = SettingsView(controller: self, preferences: preferences)
            let panel = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 540, height: 598),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            panel.title = "WindowPeek 设置"
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: view)
            panel.contentMinSize = NSSize(width: 490, height: 390)
            panel.center()
            window = panel
        }
        refresh()
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func show(shortcutError: String) {
        tab = 0
        show()
        message = shortcutError
    }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }
    func windowDidResignKey(_ notification: Notification) { stopRecording() }
    func windowWillClose(_ notification: Notification) {
        stopRecording()
        window = nil
        message = nil
    }

    fileprivate func viewWindows() {
        window?.close()
        preview()
    }

    fileprivate func refresh() {
        screenAllowed = CGPreflightScreenCaptureAccess()
        accessibilityAllowed = AXIsProcessTrusted()
        loginStatus = SMAppService.mainApp.status
    }

    fileprivate func requestAccess(screen: Bool) {
        stopRecording()
        if screen {
            if !screenAllowed { CGRequestScreenCaptureAccess() }
        } else if !accessibilityAllowed {
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }
        refresh()
        let section = screen ? "Privacy_ScreenCapture" : "Privacy_Accessibility"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(section)"),
           !NSWorkspace.shared.open(url) {
            message = "请手动打开「系统设置」中的「隐私与安全性」。"
        }
    }

    fileprivate func setLoginItem(_ enabled: Bool) {
        message = nil
        do {
            if enabled {
                if loginStatus == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                } else {
                    try SMAppService.mainApp.register()
                }
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            message = "更新登录项失败。\(error.localizedDescription)"
        }
        refresh()
    }

    fileprivate func beginRecording() {
        guard !isRecording else { return }
        message = nil
        // 仅在设置窗口录入期间接收本应用的按键，避免影响其他应用。
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true, self.isRecording else { return event }
            if event.isARepeat { return nil }
            if event.keyCode == kVK_Escape {
                self.stopRecording()
            } else if let value = Shortcut(keyCode: event.keyCode, modifiers: event.modifierFlags) {
                self.acceptRegistered(value)
            } else {
                self.message = "请同时按下 ⌘、⌥ 或 ⌃ 中的至少一个和其他键，避开系统快捷键。"
            }
            return nil
        }
        isRecording = keyMonitor != nil
        if !isRecording { message = "无法录入快捷键，请重新打开设置。" }
    }

    fileprivate func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if isRecording { message = nil }
        isRecording = false
    }

    func acceptRegistered(_ shortcut: Shortcut) {
        stopRecording()
        message = changeShortcut(shortcut)
    }

    fileprivate func addApplications() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.prompt = "排除"
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let self else { return }
            var identifiers = self.preferences.excluded
            self.message = nil
            for url in panel.urls {
                guard let identifier = Bundle(url: url)?.bundleIdentifier else {
                    self.message = "无法识别应用「\(url.lastPathComponent)」。"
                    continue
                }
                if !identifiers.contains(identifier) { identifiers.append(identifier) }
            }
            self.preferences.excluded = identifiers
        }
    }
}

private struct SettingsView: View {
    @ObservedObject var controller: SettingsController
    @ObservedObject var preferences: Preferences

    var body: some View {
        VStack(spacing: 0) {
            Picker("设置", selection: Binding(
                get: { controller.tab },
                set: { tab in
                    controller.stopRecording()
                    controller.message = nil
                    controller.tab = tab
                }
            )) {
                Text("通用").tag(0)
                Text("窗口预览").tag(1)
                Text("排除应用").tag(2)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 326)
            .padding(.vertical, 14)
            Divider()
            Form {
                switch controller.tab {
                case 1: appearance
                case 2: exclusions
                default: general
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack(spacing: 12) {
                if let message = controller.message {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(controller.isRecording ? "按下组合键，按 Esc 取消" : "设置自动保存")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("查看窗口", action: controller.viewWindows)
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.isRecording)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
        }
    }

    @ViewBuilder private var general: some View {
        Section {
            accessRow(screen: true)
            accessRow(screen: false)
        } header: {
            Text("系统权限")
        } footer: {
            if !controller.screenAllowed || !controller.accessibilityAllowed {
                Text("如果系统开关已开，请退出 WindowPeek，在「隐私与安全性」中移除失效的条目，再添加「应用程序」中的 WindowPeek 并重新打开。")
            } else {
                Text("预览图只在本机内存中处理。")
            }
        }

        Section("切换窗口") {
            LabeledContent("全局快捷键") {
                Button(controller.isRecording ? "取消录入" : "\(preferences.shortcut.label)  ·  自定义…") {
                    if controller.isRecording { controller.stopRecording() }
                    else { controller.beginRecording() }
                }
                .monospacedDigit()
                .help("点击后按下新组合键，至少包含 ⌘、⌥、⌃ 中的一个。按 Esc 取消。")
                Button("恢复默认") { controller.acceptRegistered(.optionTab) }
                    .disabled(preferences.shortcut == .optionTab && !controller.isRecording)
            }
            Picker("切换方式", selection: $preferences.switchMode) {
                Text("按一次，自由浏览").tag(SwitchMode.browse)
                Text("按住选择，松开切换").tag(SwitchMode.holdToSwitch)
                Text("按住浏览，松开收起").tag(SwitchMode.holdToBrowse)
            }
        }
        Section {
            Toggle("登录时自动启动", isOn: Binding(
                get: { controller.loginStatus == .enabled }, set: controller.setLoginItem
            ))
            if controller.loginStatus == .requiresApproval {
                LabeledContent("等待 macOS 允许登录项") {
                    Button("打开系统设置") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            Toggle("自动检查更新", isOn: Binding(
                get: { controller.updater.automaticallyChecksForUpdates },
                set: { controller.updater.automaticallyChecksForUpdates = $0 }
            ))
            .help("发现新版本时提醒你，确认后安装并重启 WindowPeek。")
        }
    }

    private func accessRow(screen: Bool) -> some View {
        let enabled = screen ? controller.screenAllowed : controller.accessibilityAllowed
        return HStack(spacing: 12) {
            Image(systemName: screen ? "rectangle.on.rectangle" : "accessibility")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(screen ? "屏幕录制" : "辅助功能")
                Text(screen ? "显示每个窗口的缩略图" : "切换到指定窗口，恢复或关闭窗口")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if enabled {
                Label("已开启", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("去开启") { controller.requestAccess(screen: screen) }
            }
        }
    }

    @ViewBuilder private var appearance: some View {
        Section {
            Toggle("提前加载窗口预览", isOn: $preferences.preloadPreviews)
        } footer: {
            Text("获得录屏权限后，在后台准备窗口缩略图。打开总览时先显示最近的画面，再刷新。仅保存在内存中，锁屏或关闭此项时清空。")
        }
        Section("窗口布局") {
            LabeledContent("缩略图宽度") {
                Slider(value: $preferences.thumbnailWidth, in: 168...360, step: 8)
                    .frame(maxWidth: 180)
                    .accessibilityLabel("缩略图宽度")
                Text("\(Int(preferences.thumbnailWidth)) pt")
                    .monospacedDigit().frame(width: 54, alignment: .trailing)
            }
            Picker("每行窗口数", selection: $preferences.columns) {
                Text("自动").tag(0)
                ForEach(1...8, id: \.self) { Text("\($0) 个").tag($0) }
            }
            Toggle("包含最小化及其他离屏窗口", isOn: $preferences.includeOffscreen)
        }
        Section("背景") {
            Toggle("模糊背景", isOn: $preferences.blur)
            LabeledContent("背景不透明度") {
                Slider(value: $preferences.opacity, in: 0.1...1, step: 0.05)
                    .frame(maxWidth: 180)
                    .accessibilityLabel("背景不透明度")
                Text(preferences.opacity, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(width: 54, alignment: .trailing)
            }
        }
    }

    private var exclusions: some View {
        Section {
            if preferences.excluded.isEmpty {
                Text("当前包含所有可用应用").foregroundStyle(.secondary)
            }
            ForEach(preferences.excluded, id: \.self) { identifier in
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
                HStack {
                    if let url {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable().frame(width: 24, height: 24)
                    }
                    Text(url?.deletingPathExtension().lastPathComponent ?? identifier)
                        .lineLimit(1)
                        .help(identifier)
                    Spacer()
                    Button("移除") { preferences.excluded.removeAll { $0 == identifier } }
                }
            }
            Button(action: controller.addApplications) {
                Label("添加应用…", systemImage: "plus")
            }
        } header: {
            Text("不显示这些应用的窗口")
        } footer: {
            Text("添加后，下次打开窗口预览时将跳过这些应用。")
        }
    }
}
