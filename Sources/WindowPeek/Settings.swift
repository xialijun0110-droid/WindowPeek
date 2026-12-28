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

    @Published var shortcut: Shortcut { didSet { save(shortcut, key: "shortcut") } }
    @Published private var snipShortcut: Shortcut { didSet { save(snipShortcut, key: "snipShortcut") } }
    @Published private var pinShortcut: Shortcut { didSet { save(pinShortcut, key: "pinShortcut") } }
    @Published private var historyShortcut: Shortcut { didSet { save(historyShortcut, key: "historyShortcut") } }
    @Published var askToQuitLastWindow: Bool {
        didSet { defaults.set(askToQuitLastWindow, forKey: "askToQuitLastWindow") }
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
            "preloadPreviews": true, "askToQuitLastWindow": true
        ])
        func stored(_ key: String) -> Shortcut? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
        }
        // WindowPeek 已经在用的快捷键继续读写原键，不因新模块的默认组合而覆盖。
        shortcut = stored("shortcut") ?? .optionTab
        snipShortcut = stored("snipShortcut") ?? .defaultSnip
        historyShortcut = stored("historyShortcut") ?? .defaultHistory
        pinShortcut = stored("pinShortcut") ?? .defaultPin
        askToQuitLastWindow = defaults.bool(forKey: "askToQuitLastWindow")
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

    private func save(_ value: Shortcut, key: String) {
        do {
            defaults.set(try JSONEncoder().encode(value), forKey: key)
        } catch {
            NSLog("林夕无法保存快捷键：%@", error.localizedDescription)
        }
    }

    func shortcut(for action: HotKeyAction) -> Shortcut {
        switch action {
        case .overview: shortcut
        case .snip: snipShortcut
        case .pin: pinShortcut
        case .history: historyShortcut
        }
    }

    func setShortcut(_ value: Shortcut, for action: HotKeyAction) {
        switch action {
        case .overview: shortcut = value
        case .snip: snipShortcut = value
        case .pin: pinShortcut = value
        case .history: historyShortcut = value
        }
    }
}

private enum SettingsPage: String, CaseIterable {
    case general = "通用"
    case shortcuts = "快捷键"
    case windows = "窗口管理"
    case snipping = "截图贴图"
    case history = "剪贴板"
    case thermal = "风扇与温度"
    case excluded = "排除应用"
    case about = "关于林夕"

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "keyboard"
        case .windows: "rectangle.on.rectangle"
        case .snipping: "viewfinder"
        case .history: "doc.on.clipboard"
        case .thermal: "fanblades.fill"
        case .excluded: "eye.slash"
        case .about: "info.circle"
        }
    }
}

@MainActor
final class SettingsController: NSObject, ObservableObject, NSWindowDelegate {
    private let preferences: Preferences
    fileprivate let updater: SPUUpdater
    private var updateObservation: NSKeyValueObservation?
    private let changeShortcut: (HotKeyAction, Shortcut) -> String?
    private let preview: () -> Void
    private let capture: () -> Void
    private let pin: () -> Void
    fileprivate let history: ClipHistory
    fileprivate let thermal: ThermalMonitor
    private let openHistory: () -> Void
    private var window: NSWindow?
    private var keyMonitor: Any?

    fileprivate let selection = SettingsSelection()
    @Published fileprivate var message: String?
    @Published fileprivate var screenAllowed = false
    @Published fileprivate var accessibilityAllowed = false
    @Published fileprivate var loginStatus = SMAppService.Status.notRegistered
    @Published fileprivate private(set) var recording: HotKeyAction?
    var isRecording: Bool { recording != nil }

    init(
        preferences: Preferences, updater: SPUUpdater,
        changeShortcut: @escaping (HotKeyAction, Shortcut) -> String?,
        preview: @escaping () -> Void, capture: @escaping () -> Void, pin: @escaping () -> Void,
        history: ClipHistory, thermal: ThermalMonitor, showHistory: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.updater = updater
        self.changeShortcut = changeShortcut
        self.preview = preview
        self.capture = capture
        self.pin = pin
        self.history = history
        self.thermal = thermal
        self.openHistory = showHistory
        super.init()
        // Sparkle 负责持久化和重排检查时间，界面只观察真实开关状态。
        updateObservation = updater.observe(\.automaticallyChecksForUpdates, options: .prior) { [weak self] _, change in
            if change.isPrior { self?.objectWillChange.send() }
        }
    }

    func showHistory() { select(.history); show() }
    func showThermal() { select(.thermal); show() }

    func show() {
        if window == nil {
            let view = SettingsView(controller: self, preferences: preferences)
            let panel = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 768, height: 554),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            panel.title = "林夕设置"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.isOpaque = false
            panel.backgroundColor = .clear
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            panel.contentView = host
            panel.contentMinSize = NSSize(width: 682, height: 444)
            panel.center()
            window = panel
        }
        refresh()
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func show(shortcutError: String, action: HotKeyAction = .overview) {
        select(.shortcuts)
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

    fileprivate func select(_ page: SettingsPage) {
        guard selection.page != page else { return }
        stopRecording()
        if message != nil { message = nil }
        selection.page = page
    }

    fileprivate func run(_ action: HotKeyAction) {
        guard !isRecording else { return }
        window?.close()
        switch action {
        case .overview: preview()
        case .snip: capture()
        case .pin: pin()
        case .history: openHistory()
        }
    }

    private func refresh() {
        let screen = CGPreflightScreenCaptureAccess()
        let accessibility = AXIsProcessTrusted()
        let login = SMAppService.mainApp.status
        if screenAllowed != screen { screenAllowed = screen }
        if accessibilityAllowed != accessibility { accessibilityAllowed = accessibility }
        if loginStatus != login { loginStatus = login }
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

    fileprivate func beginRecording(_ action: HotKeyAction) {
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
        if keyMonitor != nil { recording = action }
        if !isRecording { message = "无法录入快捷键，请重新打开设置。" }
    }

    fileprivate func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard isRecording else { return }
        if message != nil { message = nil }
        recording = nil
    }

    func acceptRegistered(_ shortcut: Shortcut) {
        guard let recording else { return }
        stopRecording()
        message = changeShortcut(recording, shortcut)
    }

    fileprivate func resetShortcut(_ action: HotKeyAction, to value: Shortcut) {
        stopRecording()
        message = changeShortcut(action, value)
    }

    fileprivate func addApplications() { chooseApplications(forHistory: false) }

    fileprivate func chooseApplications(forHistory: Bool) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.prompt = "排除"
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let self else { return }
            var identifiers = forHistory ? self.history.excluded : self.preferences.excluded
            self.message = nil
            for url in panel.urls {
                guard let identifier = Bundle(url: url)?.bundleIdentifier else {
                    self.message = "无法识别应用「\(url.lastPathComponent)」。"
                    continue
                }
                guard identifier != Bundle.main.bundleIdentifier else { continue }
                if !identifiers.contains(identifier) { identifiers.append(identifier) }
            }
            if forHistory { self.history.excluded = identifiers }
            else { self.preferences.excluded = identifiers }
        }
    }
}

private final class SettingsSelection: ObservableObject {
    @Published var page: SettingsPage = .general
}

private struct SettingsView: View {
    let controller: SettingsController
    let preferences: Preferences
    @ObservedObject private var selection: SettingsSelection
    @Environment(\.pixelLength) private var pixelLength
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var navigationHighlight

    init(controller: SettingsController, preferences: Preferences) {
        self.controller = controller
        self.preferences = preferences
        selection = controller.selection
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .animation(reduceMotion ? nil : .smooth(duration: 0.20), value: selection.page)
            SettingsPages(page: selection.page, controller: controller, preferences: preferences)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 40, height: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("林夕").font(.system(size: 16, weight: .semibold))
                    if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                        Text("版本 \(version)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.top, 24).padding(.bottom, 12).padding(.leading, 5)
            navigation(.general, .gray)
            navigation(.shortcuts, .indigo)
            Text("工具").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.top, 15).padding(.bottom, 3).padding(.leading, 10)
            navigation(.windows, .blue)
            navigation(.snipping, .teal)
            navigation(.history, .purple)
            navigation(.thermal, .cyan)
            navigation(.excluded, .orange)
            Spacer(minLength: 12)
            navigation(.about, .gray)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 17)
        .frame(width: 192)
        .background { SettingsSidebarMaterial().allowsHitTesting(false) }
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.primary.opacity(0.055)).frame(width: pixelLength)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func navigation(_ page: SettingsPage, _ color: Color) -> some View {
        let selected = selection.page == page
        return Button {
            controller.select(page)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: page.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .foregroundStyle(Color.white)
                    .background(color, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                Text(page.rawValue).font(.system(size: 13, weight: selected ? .medium : .regular))
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                        .matchedGeometryEffect(id: "selection", in: navigationHighlight)
                        .transition(.identity)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .buttonStyle(.plain)
    }
}

// 材质铺满侧栏，沿用系统窗口的外轮廓，避免标题栏按钮下方再出现一层圆角和阴影。
private struct SettingsSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

// 每个页面有自己的滚动容器。切换时只改变当前页的可见性，不重新创建键盘、列表和滚动视图。
private struct SettingsPages: NSViewRepresentable {
    let page: SettingsPage
    let controller: SettingsController
    let preferences: Preferences

    final class Deck: NSView {
        private var pages: [SettingsPage: NSView] = [:]
        private var active: SettingsPage?

        fileprivate func show(_ page: SettingsPage, controller: SettingsController, preferences: Preferences,
                              reduceMotion: Bool) {
            if reduceMotion { layer?.removeAnimation(forKey: kCATransition) }
            guard active != page else { return }
            let view = prepare(page, controller: controller, preferences: preferences)
            if let active {
                window?.makeFirstResponder(nil)
                // 只对容器做合成过渡。旧页立即停止接收事件，连续点选时用同一个键替换动画。
                if !reduceMotion, !inLiveResize, let layer {
                    let transition = CATransition()
                    transition.type = .fade
                    transition.duration = layer.animation(forKey: kCATransition) == nil ? 0.16 : 0.10
                    transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    layer.add(transition, forKey: kCATransition)
                }
                pages[active]?.isHidden = true
            }
            view.isHidden = false
            active = page
        }

        @discardableResult
        fileprivate func prepare(_ page: SettingsPage, controller: SettingsController, preferences: Preferences) -> NSView {
            if let view = pages[page] { return view }
            let view = NSHostingView(rootView: SettingsDetail(controller: controller, preferences: preferences, active: page))
            view.sizingOptions = []
            view.isHidden = true
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
            pages[page] = view
            return view
        }
    }

    func makeNSView(context: Context) -> Deck {
        let deck = Deck()
        deck.wantsLayer = true
        deck.show(page, controller: controller, preferences: preferences,
                  reduceMotion: context.environment.accessibilityReduceMotion)
        // 只在设置可见期间分批准备其余页面，不阻塞第一次打开。
        for (i, item) in SettingsPage.allCases.enumerated() where item != page {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12 * Double(i + 1)) { [weak deck] in
                guard let deck, deck.window?.isVisible == true else { return }
                deck.prepare(item, controller: controller, preferences: preferences)
            }
        }
        return deck
    }

    func updateNSView(_ deck: Deck, context: Context) {
        deck.show(page, controller: controller, preferences: preferences,
                  reduceMotion: context.environment.accessibilityReduceMotion)
    }
}

private final class SettingsInteraction: ObservableObject {
    @Published var previewAction: HotKeyAction = .overview
    @Published var showingPinGuide = false
}

private struct SettingsDetail: View {
    @ObservedObject var controller: SettingsController
    @ObservedObject var preferences: Preferences
    let active: SettingsPage
    @Environment(\.accessibilityReduceMotion) private var still
    @StateObject private var interaction = SettingsInteraction()
    @FocusState private var focusedAction: HotKeyAction?
    private var secondaryInk: Color { Color(nsColor: .secondaryLabelColor) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch active {
                        case .general: general
                        case .shortcuts: shortcuts
                        case .windows: windowManagement
                        case .snipping: snipping
                        case .history:
                            ClipboardSettings(history: controller.history, show: { controller.run(.history) },
                                              add: { controller.chooseApplications(forHistory: true) }) {
                                shortcutRow(.history, original: .defaultHistory, compact: true)
                            }
                        case .thermal: ThermalSettings(monitor: controller.thermal)
                        case .excluded: SettingsExclusions(preferences: preferences, onAdd: controller.addApplications)
                        case .about: about
                        }
                    }
                    .frame(maxWidth: 610, alignment: .leading)
                    .padding(.horizontal, 22)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6).padding(.bottom, 21)
                }
                .onChange(of: controller.recording) { _, action in
                    guard let action, active == controller.selection.page else { return }
                    withAnimation(still ? nil : .easeOut(duration: 0.14)) { reader.scrollTo(action) }
                }
            }
            if controller.isRecording || controller.message != nil { recordingStatus }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(active.rawValue).font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            switch active {
            case .windows: Button("查看窗口") { controller.run(.overview) }
            case .snipping:
                Button("从剪贴板贴图") { controller.run(.pin) }
                Button("开始截图") { controller.run(.snip) }.buttonStyle(.borderedProminent)
            default: EmptyView()
            }
        }
        .disabled(controller.isRecording)
        .frame(maxWidth: 610, minHeight: 30)
        .padding(.horizontal, 22)
        .padding(.top, 27).padding(.bottom, 13)
    }

    private var recordingStatus: some View {
        HStack(spacing: 8) {
            if let message = controller.message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label("按下新的组合键，按 Esc 取消", systemImage: "keyboard")
            }
            Spacer(minLength: 0)
            Button(controller.isRecording ? "取消" : "知道了") {
                controller.stopRecording()
                controller.message = nil
            }
        }
        .padding(10)
        .background(SettingsGroup())
        .padding(.leading, 18).padding(.trailing, 30)
        .padding(.bottom, 15)
    }

    private func group(_ title: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title).font(.system(size: 13, weight: .semibold)).padding(.leading, 3).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 13)
            .padding(.vertical, 4)
            .background(SettingsGroup())
        }
    }

    private func hint(_ text: String, symbol: String = "info.circle") -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12)).foregroundStyle(secondaryInk).padding(.horizontal, 4)
    }

    private func description(_ title: String, detail: String, icon: String, color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .accessibilityHidden(true)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 27, height: 27)
                .background(color, in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ title: String, height: CGFloat = 41, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            control()
        }
        .frame(minHeight: height)
    }

    private func setting(_ title: String, isOn: Binding<Bool>) -> some View {
        row(title) { Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch) }
    }

    @ViewBuilder private var general: some View {
        group("系统权限") {
            accessRow(screen: true)
            Divider()
            accessRow(screen: false)
        }
        if !controller.screenAllowed || !controller.accessibilityAllowed {
            hint("授权后请重新打开林夕。若系统已开启但仍未生效，请在「隐私与安全性」中移除旧条目，再添加「应用程序」中的林夕。")
        }
        group("启动与更新") {
            HStack {
                description("登录时自动启动", detail: "登录 Mac 后在菜单栏运行", icon: "power", color: .indigo)
                Spacer()
                Toggle("登录时自动启动", isOn: Binding(
                    get: { controller.loginStatus == .enabled }, set: controller.setLoginItem
                )).labelsHidden().toggleStyle(.switch)
            }
            .padding(.vertical, 10)
            if controller.loginStatus == .requiresApproval {
                row("等待 macOS 允许登录项", height: 32) {
                    Button("打开系统设置") { SMAppService.openSystemSettingsLoginItems() }
                }.padding(.bottom, 10)
            }
            Divider()
            HStack {
                description("自动检查更新", detail: "经你确认后才会安装并重启林夕", icon: "arrow.triangle.2.circlepath", color: .green)
                Spacer()
                Toggle("自动检查更新", isOn: Binding(
                    get: { controller.updater.automaticallyChecksForUpdates },
                    set: { controller.updater.automaticallyChecksForUpdates = $0 }
                )).labelsHidden().toggleStyle(.switch)
            }
            .padding(.vertical, 10)
        }
        hint("窗口预览只在本机内存中处理。", symbol: "lock.shield")
    }

    private func accessRow(screen: Bool) -> some View {
        let enabled = screen ? controller.screenAllowed : controller.accessibilityAllowed
        return HStack(spacing: 12) {
            description(screen ? "屏幕录制" : "辅助功能",
                        detail: screen ? "显示窗口缩略图和截取屏幕画面" : "切换、恢复或关闭指定窗口",
                        icon: screen ? "rectangle.inset.filled.and.person.filled" : "accessibility",
                        color: screen ? .blue : .teal)
            Spacer()
            if enabled {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                    Text("已开启")
                }
                    .font(.system(size: 12, weight: .medium))
            } else {
                Button("去开启") { controller.requestAccess(screen: screen) }
            }
        }.padding(.vertical, 10)
    }

    private func shortcutRow(_ action: HotKeyAction, original: Shortcut, compact: Bool = false) -> some View {
        let value = preferences.shortcut(for: action)
        let capturing = controller.recording == action
        let title: String
        let detail: String
        let symbol: String
        let color: Color
        switch action {
        case .overview:
            (title, detail, symbol, color) = ("窗口管理", "查看、搜索与切换窗口", "rectangle.on.rectangle", .blue)
        case .snip:
            (title, detail, symbol, color) = ("截图", "框选区域或截取整个窗口", "viewfinder", .teal)
        case .history:
            (title, detail, symbol, color) = ("剪贴板历史", "开启记录后生效，可搜索并粘贴历史内容", "doc.on.clipboard", .purple)
        case .pin:
            (title, detail, symbol, color) = ("从剪贴板贴图", "截图时直接贴出选区，平时贴出图片或文字", "pin.fill", .orange)
        }
        return HStack(spacing: 10) {
            if compact {
                Text(action == .overview || action == .history ? "全局快捷键" : title)
            } else {
                description(title, detail: detail, icon: symbol, color: color)
            }
            Spacer(minLength: 4)
            Button {
                interaction.previewAction = action
                if capturing { controller.stopRecording() }
                else { controller.beginRecording(action) }
            } label: {
                if capturing {
                    Label("取消录入", systemImage: "keyboard")
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    ShortcutCaps(shortcut: value)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .focused($focusedAction, equals: action)
            .help("点按自定义快捷键，至少包含 ⌘、⌥、⌃ 中的一个。按 Esc 取消。")
            .accessibilityLabel(capturing ? "取消录入" : "自定义\(title)快捷键，当前为 \(value.label)")
            Button {
                controller.resetShortcut(action, to: original)
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .frame(width: 25, height: 28)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(secondaryInk)
            .buttonStyle(.plain)
            .accessibilityLabel("恢复\(title)默认快捷键")
            .help("恢复默认（\(original.label)）")
            .disabled(value == original && !capturing)
        }
        .padding(.vertical, compact ? 7 : 10)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside && !compact && !controller.isRecording { interaction.previewAction = action }
        }
        .disabled(controller.isRecording && !capturing)
        .id(action)
    }

    private var shortcuts: some View {
        let action = controller.recording ?? interaction.previewAction
        let color: Color = action == .overview ? .blue : (action == .snip ? .teal : (action == .history ? .purple : .orange))
        return VStack(alignment: .leading, spacing: 12) {
            group("全局快捷键") {
                shortcutRow(.overview, original: .optionTab)
                Divider()
                shortcutRow(.snip, original: .defaultSnip)
                Divider()
                shortcutRow(.pin, original: .defaultPin)
                Divider()
                shortcutRow(.history, original: .defaultHistory)
            }
            hint("点按组合键即可更改，按 Esc 取消。组合键需包含 ⌘、⌥ 或 ⌃。")
            SettingsKeyboard(shortcut: preferences.shortcut(for: action), tint: color)
                .frame(height: 143).padding(.vertical, 7).accessibilityHidden(true)
        }
        .onChange(of: focusedAction) { _, value in if let value { interaction.previewAction = value } }
        .animation(still ? nil : .easeOut(duration: 0.17), value: action)
    }

    @ViewBuilder private var windowManagement: some View {
        group {
            shortcutRow(.overview, original: .optionTab, compact: true)
            Divider()
            row("切换方式") {
                Picker("切换方式", selection: $preferences.switchMode) {
                    Text("按一次，自由浏览").tag(SwitchMode.browse)
                    Text("按住选择，松开切换").tag(SwitchMode.holdToSwitch)
                    Text("按住浏览，松开收起").tag(SwitchMode.holdToBrowse)
                }.labelsHidden().fixedSize()
            }
            Divider()
            setting("关闭最后一个窗口时询问是否退出应用", isOn: $preferences.askToQuitLastWindow)
        }
        hint("输入或点击搜索框后，松开快捷键也能继续搜索。按回车切换，按 Esc 退出。")
        group("窗口预览") {
            setting("提前加载窗口预览", isOn: $preferences.preloadPreviews)
            Divider()
            setting("包含最小化及其他离屏窗口", isOn: $preferences.includeOffscreen)
            Divider()
            Button { controller.select(.excluded) } label: {
                row("排除应用") {
                    Text(preferences.excluded.isEmpty ? "无" : "\(preferences.excluded.count) 个")
                    Image(systemName: "chevron.right")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        hint("授权后可在后台准备缩略图。预览仅保存在内存中，锁屏或关闭预加载时清空。")
        group("窗口布局") {
            row("缩略图宽度") {
                Slider(value: $preferences.thumbnailWidth, in: 168...360, step: 8)
                    .frame(maxWidth: 180)
                    .accessibilityLabel("缩略图宽度")
                Text("\(Int(preferences.thumbnailWidth)) pt")
                    .monospacedDigit().frame(width: 54, alignment: .trailing)
            }
            Divider()
            row("每行窗口数") {
                Picker("每行窗口数", selection: $preferences.columns) {
                    Text("自动").tag(0)
                    ForEach(1...8, id: \.self) { Text("\($0) 个").tag($0) }
                }.labelsHidden().fixedSize()
            }
        }
        group("背景") {
            setting("模糊背景", isOn: $preferences.blur)
            Divider()
            row("背景不透明度") {
                Slider(value: $preferences.opacity, in: 0.1...1, step: 0.05)
                    .frame(maxWidth: 180)
                    .accessibilityLabel("背景不透明度")
                Text(preferences.opacity, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(width: 54, alignment: .trailing)
            }
        }
    }

    @ViewBuilder private var snipping: some View {
        if !controller.screenAllowed {
            group { accessRow(screen: true) }
        }
        group {
            shortcutRow(.snip, original: .defaultSnip)
            Divider()
            shortcutRow(.pin, original: .defaultPin)
        }
        VStack(spacing: 10) {
            Picker("操作指南", selection: $interaction.showingPinGuide) {
                Text("截图与标注").tag(false)
                Text("管理贴图").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            group {
                if interaction.showingPinGuide {
                    guide("arrow.up.and.down.and.arrow.left.and.right", "移动与缩放", "拖动移位，滚轮或双指缩放")
                    guide("circle.lefthalf.filled", "调节透明度", "⌥ + 滚轮")
                    guide("lock", "锁定位置与缩放", "右键 → 锁定位置与缩放")
                    guide("ellipsis.circle", "工具条", "右键 → 显示悬浮工具条")
                    guide("rotate.right", "旋转、翻转与灰度", "右键 → 图像处理")
                    guide("square.and.arrow.down", "另存为 PNG", "⌘ S")
                    guide("eye.slash", "隐藏全部贴图", "菜单栏 → 林夕 → 隐藏全部贴图")
                    guide("xmark", "关闭贴图", "双击或 Esc")
                } else {
                    guide("pin.fill", "贴在屏幕上", "点图钉、按 P 或 \(preferences.shortcut(for: .pin).label)")
                    guide("viewfinder", "选取窗口或区域", "单击窗口、拖动框选或 ⌘ A 全屏")
                    guide("arrowkeys", "标注前微调选区", "方向键 1 像素，按住 ⇧ 移动 10 像素")
                    guide("eraser", "橡皮擦", "点按或拖过标注即可擦除")
                    guide("arrow.uturn.backward", "撤销与重做", "⌘ Z 撤销，⌘ ⇧ Z 重做")
                    guide("doc.on.doc", "复制或保存", "双击、回车或 ⌘ C 复制，⌘ S 保存")
                    guide("xmark", "取消截图", "右键或 Esc")
                }
            }
        }
        hint("截图在本机处理。直接贴出选区时不会读取剪贴板。", symbol: "lock.shield")
    }

    private func guide(_ symbol: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).frame(width: 17).foregroundStyle(secondaryInk).accessibilityHidden(true)
            Text(title).layoutPriority(1)
            Spacer(minLength: 4)
            Text(value).foregroundStyle(secondaryInk).multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 32)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var about: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        group {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112)
                Text("林夕").font(.largeTitle.bold())
                Text("版本 \(version)（\(build)）").foregroundStyle(secondaryInk)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
        }
        group {
            if let url = URL(string: "https://github.com/xialijun0110-droid/WindowPeek") {
                Link("GitHub 项目主页", destination: url).frame(minHeight: 42)
            }
            if let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil) {
                Button("查看非商业许可协议") { NSWorkspace.shared.open(license) }.frame(minHeight: 42)
            }
        }
        if let copyright = info?["NSHumanReadableCopyright"] as? String { Text(copyright).foregroundStyle(secondaryInk) }
    }

}

struct SettingsGroup: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        shape.fill(.quaternary.opacity(0.48))
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.48), lineWidth: 0.6))
    }
}

private struct ShortcutCaps: View {
    let shortcut: Shortcut
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let keys = shortcut.label.split(separator: " ", maxSplits: 1)
        let parts = keys[0].map(String.init) + keys.dropFirst().map(String.init)
        let dark = scheme == .dark
        HStack(spacing: 5) {
            ForEach(parts.indices, id: \.self) { i in
                Text(parts[i])
                    .font(.system(size: parts[i].count > 2 ? 12 : 15, weight: .medium))
                    .padding(.horizontal, 6)
                    .frame(minWidth: 27, minHeight: 25)
                    .background {
                        let key = RoundedRectangle(cornerRadius: 6)
                        key.fill(dark ? Color(white: 0.27) : .white)
                            .overlay(key.strokeBorder(Color.secondary.opacity(0.21)))
                            .shadow(color: .black.opacity(0.10), radius: 0.5, y: 1)
                    }
            }
        }
        .fixedSize()
        .contentShape(Rectangle())
    }
}
