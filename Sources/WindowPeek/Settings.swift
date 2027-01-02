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
    @Published private var memoryShortcut: Shortcut { didSet { save(memoryShortcut, key: "memoryShortcut") } }
    @Published private var historyShortcut: Shortcut { didSet { save(historyShortcut, key: "historyShortcut") } }
    @Published private var transferShortcut: Shortcut { didSet { save(transferShortcut, key: "transferShortcut") } }
    @Published private var spacesShortcut: Shortcut { didSet { save(spacesShortcut, key: "spacesShortcut") } }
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
        transferShortcut = stored("transferShortcut") ?? .defaultTransfer
        spacesShortcut = stored("spacesShortcut") ?? .defaultSpaces
        shortcut = stored("shortcut") ?? .optionTab
        snipShortcut = stored("snipShortcut") ?? .defaultSnip
        memoryShortcut = stored("memoryShortcut") ?? .defaultMemory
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
            NSLog("%@ 无法保存快捷键：%@", AppBrand.name, error.localizedDescription)
        }
    }

    func shortcut(for action: HotKeyAction) -> Shortcut {
        switch action {
        case .overview: shortcut
        case .snip: snipShortcut
        case .pin: pinShortcut
        case .history: historyShortcut
        case .memory: memoryShortcut
        case .transfer: transferShortcut
        case .spaces: spacesShortcut
        }
    }

    func setShortcut(_ value: Shortcut, for action: HotKeyAction) {
        switch action {
        case .overview: shortcut = value
        case .snip: snipShortcut = value
        case .pin: pinShortcut = value
        case .history: historyShortcut = value
        case .memory: memoryShortcut = value
        case .transfer: transferShortcut = value
        case .spaces: spacesShortcut = value
        }
    }
}

private enum SettingsPage: String, CaseIterable {
    case general = "通用"
    case shortcuts = "快捷键"
    case windows = "窗口管理"
    case spaces = "工作区"
    case snipping = "截图贴图"
    case history = "剪贴板"
    case transfer = "文件中转站"
    case wheel = "文件处理轮盘"
    case voice = "录音转文字"
    case development = "开发服务"
    case thermal = "风扇与温度"
    case memory = "系统监控"
    case uninstall = "应用深度卸载"
    case island = "AI 任务灵动岛"
    case excluded = "排除应用"
    case about = "关于"

    var title: String { self == .about ? rawValue + AppBrand.name : rawValue }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .shortcuts: "keyboard"
        case .windows: "rectangle.on.rectangle"
        case .snipping: "viewfinder"
        case .history: "doc.on.clipboard"
        case .transfer: "tray.full"
        case .spaces: "rectangle.3.group"
        case .wheel: "circle.grid.2x2"
        case .voice: "waveform"
        case .development: "server.rack"
        case .thermal: "fanblades.fill"
        case .memory: "waveform.path.ecg"
        case .uninstall: "trash"
        case .island: "capsule"
        case .excluded: "eye.slash"
        case .about: "info.circle"
        }
    }
}

@MainActor
final class SettingsController: NSObject, ObservableObject, NSWindowDelegate {
    private let preferences: Preferences
    fileprivate let updater: SPUUpdater
    fileprivate let checkForUpdates: () -> Void
    @Published var updateRetry: Int?
    @Published var updateUnavailable = false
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
    fileprivate let removal = RemovalModel()
    @Published fileprivate var message: String?
    @Published fileprivate var shortcutIssue: (action: HotKeyAction, text: String)?
    @Published fileprivate var additionNotice: String?
    @Published fileprivate var screenAllowed = false
    @Published fileprivate var accessibilityAllowed = false
    @Published fileprivate var loginStatus = SMAppService.Status.notRegistered
    @Published fileprivate private(set) var recording: HotKeyAction?
    var isRecording: Bool { recording != nil }

    init(
        preferences: Preferences, updater: SPUUpdater,
        changeShortcut: @escaping (HotKeyAction, Shortcut) -> String?,
        preview: @escaping () -> Void, capture: @escaping () -> Void, pin: @escaping () -> Void,
        history: ClipHistory, thermal: ThermalMonitor, showHistory: @escaping () -> Void,
        checkForUpdates: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.updater = updater
        self.checkForUpdates = checkForUpdates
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

    func showWheel() { select(.wheel); show() }
    func showVoice() { select(.voice); show() }
    func showTransfer() { select(.transfer); show() }
    func showSpaces() { select(.spaces); show() }
    func showUninstall() { select(.uninstall); show() }
    func showIsland() { select(.island); show() }
    func showHistory() { select(.history); show() }
    func showMemory() { select(.memory); show() }
    func showThermal() { select(.thermal); show() }

    func show() {
        if window == nil {
            let view = SettingsView(controller: self, preferences: preferences)
            let panel = SettingsWindow(
                contentRect: NSRect(x: 0, y: 0, width: 832, height: 642),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            panel.title = "\(selection.page.title) — \(AppBrand.name)设置"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.isOpaque = false
            panel.backgroundColor = .clear
            let host = NSHostingView(rootView: view)
            // 无独立标题栏，顶部空间由侧栏和页标题预留，避免最小窗口下内容区底部露空。
            host.safeAreaRegions = []
            host.sizingOptions = []
            panel.contentView = host
            panel.contentMinSize = NSSize(width: 682, height: 496)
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
        shortcutIssue = (action, shortcutError)
    }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }
    func windowDidResignKey(_ notification: Notification) { stopRecording(); WorkspaceStore.shared.stopRecording() }
    func windowWillClose(_ notification: Notification) {
        WorkspaceStore.shared.stopRecording()
        stopRecording()
        window = nil
        message = nil
        shortcutIssue = nil
        additionNotice = nil
    }

    fileprivate func select(_ page: SettingsPage) {
        guard selection.page != page else { return }
        if selection.page == .spaces { WorkspaceStore.shared.stopRecording() }
        stopRecording()
        if message != nil { message = nil }
        if shortcutIssue != nil { shortcutIssue = nil }
        if additionNotice != nil { additionNotice = nil }
        selection.page = page
        window?.title = "\(page.title) — \(AppBrand.name)设置"
    }

    fileprivate func run(_ action: HotKeyAction) {
        guard !isRecording else { return }
        window?.close()
        switch action {
        case .overview: preview()
        case .snip: capture()
        case .pin: pin()
        case .history: openHistory()
        case .memory: MemoryMonitor.shared.show()
        case .transfer: TransferStation.shared.show()
        case .spaces: WorkspaceStore.shared.show()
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
        if message != nil { message = nil }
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
        let status = SMAppService.mainApp.status
        if loginStatus != status { loginStatus = status }
    }

    fileprivate func beginRecording(_ action: HotKeyAction) {
        guard !isRecording else { return }
        message = nil
        shortcutIssue = nil
        // 仅在设置窗口录入期间接收本应用的按键，避免影响其他应用。
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true, self.isRecording else { return event }
            if event.isARepeat { return nil }
            if event.keyCode == kVK_Escape {
                self.stopRecording()
            } else if let value = Shortcut(keyCode: event.keyCode, modifiers: event.modifierFlags) {
                self.acceptRegistered(value)
            } else {
                self.shortcutIssue = (action, "请使用含 ⌘、⌥ 或 ⌃ 的组合键，避开 ⌘ Tab 等系统快捷键。")
            }
            return nil
        }
        if keyMonitor != nil { recording = action }
        if !isRecording { shortcutIssue = (action, "无法录入快捷键，请重新打开设置。") }
    }

    fileprivate func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard isRecording else { return }
        if message != nil { message = nil }
        shortcutIssue = nil
        recording = nil
    }

    func acceptRegistered(_ shortcut: Shortcut) {
        guard let recording else { return }
        stopRecording()
        shortcutIssue = changeShortcut(recording, shortcut).map { (recording, $0) }
    }

    fileprivate func resetShortcut(_ action: HotKeyAction, to value: Shortcut) {
        stopRecording()
        shortcutIssue = changeShortcut(action, value).map { (action, $0) }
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
            let previousCount = identifiers.count
            self.message = nil
            self.additionNotice = nil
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
            if self.message == nil {
                let count = identifiers.count - previousCount
                self.additionNotice = count > 0 ? "已添加 \(count) 个应用" : "没有新增应用，请检查是否已在名单中。"
            }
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
    @Environment(\.colorScheme) private var scheme
    @Namespace private var navigationHighlight

    init(controller: SettingsController, preferences: Preferences) {
        self.controller = controller
        self.preferences = preferences
        selection = controller.selection
    }

    private var toolPage: Bool { [.spaces, .transfer, .wheel, .voice, .development, .uninstall, .island].contains(selection.page) }

    var body: some View {
        HStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                sidebar
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        sidebar.fixedSize(horizontal: false, vertical: true)
                    }
                    .onChange(of: selection.page, initial: true) { _, page in
                        proxy.scrollTo(page)
                    }
                }.frame(width: 199)
            }
                .animation(reduceMotion ? nil : .smooth(duration: 0.20), value: selection.page)
            SettingsPages(page: selection.page, controller: controller, preferences: preferences)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(toolPage ? Color.toolCard : (scheme == .dark ? Color(settingsRGB: 0x1A1E20) : .white))
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebar: some View {
        let dark = scheme == .dark
        let iconSize: CGFloat = dark ? 44 : 34
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: dark ? 6 : 9) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: iconSize, height: iconSize).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppBrand.name).font(.system(size: 16, weight: .semibold))
                    if dark, let version {
                        Text("版本 \(version)").font(.system(size: 11.5))
                            .foregroundStyle(Color.settingsSecondary)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
            }
            .padding(.leading, dark ? 3 : 6).padding(.top, 36).padding(.bottom, dark ? 4 : 8)
            VStack(spacing: 3) {
                navigation(.general, .gray)
                navigation(.shortcuts, .indigo)
            }
            Text("工具").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.settingsSecondary)
                .padding(.leading, 9).frame(height: 23, alignment: .bottom)
                .padding(.bottom, dark ? 0.5 : 5)
            VStack(spacing: 3) {
                navigation(.windows, .blue)
                navigation(.spaces, .indigo)
                navigation(.snipping, .teal)
                navigation(.history, .purple)
                navigation(.transfer, .orange)
                navigation(.wheel, .blue)
                navigation(.voice, .red)
                navigation(.thermal, .cyan)
                navigation(.memory, .green)
                navigation(.development, .indigo)
                navigation(.island, .indigo)
                navigation(.uninstall, .red)
                navigation(.excluded, .orange)
            }
            if dark {
                Divider().padding(.horizontal, 5).padding(.vertical, 5)
            } else {
                Spacer(minLength: 10)
            }
            navigation(.about, .gray)
                .padding(.bottom, dark ? 0 : 13)
        }
        .padding(.horizontal, 11)
        .frame(width: 199)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(settingsRGB: dark ? (toolPage ? 0x262629 : 0x1C2835) : 0xF1F1F1).allowsHitTesting(false))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.primary.opacity(dark ? 0.12 : 0.07)).frame(width: pixelLength)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func navigation(_ page: SettingsPage, _ color: Color) -> some View {
        let selected = selection.page == page
        let dark = scheme == .dark
        return Button {
            controller.select(page)
        } label: {
            HStack(spacing: 10) {
                SettingsIcon(page.symbol, color)
                Text(page.title).font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(dark && selected && !toolPage ? Color(settingsRGB: 0xD6FFEF) : Color.primary)
                Spacer()
            }
            .padding(.horizontal, 9)
            .frame(height: 29)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: dark && !toolPage ? 14 : 9, style: .continuous)
                        .fill(Color(settingsRGB: dark ? (toolPage ? 0x29476B : 0x214E49) : 0xCDE0F3))
                        .matchedGeometryEffect(id: "selection", in: navigationHighlight)
                        .transition(.identity)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .buttonStyle(SettingsPressStyle())
        .id(page)
    }
}

// 每个页面有自己的滚动容器。切换时只改变当前页的可见性，不重新创建键盘、列表和滚动视图。
private struct SettingsPages: NSViewRepresentable {
    let page: SettingsPage
    let controller: SettingsController
    let preferences: Preferences

    final class Deck: NSView {
        private var pages: [SettingsPage: NSView] = [:]
        private var active: SettingsPage?
        private let entrance = "settingsEntrance"

        fileprivate func show(_ page: SettingsPage, controller: SettingsController, preferences: Preferences,
                              animated: Bool) {
            if !animated { layer?.removeAnimation(forKey: entrance) }
            guard active != page else { return }
            let view = prepare(page, controller: controller, preferences: preferences)
            let switching = active != nil
            if let active {
                window?.makeFirstResponder(nil)
                pages[active]?.isHidden = true
            }
            view.isHidden = false
            active = page

            // 旧页先退出。首次开窗交给系统，切页只让当前内容从可读亮度恢复，连点不叠加。
            guard switching, animated, let layer, layer.animation(forKey: entrance) == nil else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.78
            fade.toValue = 1
            fade.duration = 0.14
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: entrance)
        }

        // 每次只安排下一页。主线程繁忙时不会积压一批过期的预热任务。
        fileprivate func prepareWhenIdle(controller: SettingsController, preferences: Preferences) {
            guard pages.count < SettingsPage.allCases.count else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self, let window = self.window as? SettingsWindow,
                      window.isVisible, window.isKeyWindow, !window.isMiniaturized else { return }
                if !window.inLiveResize, window.canPreparePage,
                   let next = SettingsPage.allCases.first(where: { self.pages[$0] == nil }) {
                    self.prepare(next, controller: controller, preferences: preferences)
                }
                self.prepareWhenIdle(controller: controller, preferences: preferences)
            }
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
        deck.show(page, controller: controller, preferences: preferences, animated: false)
        deck.prepareWhenIdle(controller: controller, preferences: preferences)
        return deck
    }

    func updateNSView(_ deck: Deck, context: Context) {
        deck.show(page, controller: controller, preferences: preferences,
                  animated: !context.environment.accessibilityReduceMotion)
    }
}

private final class SettingsInteraction: ObservableObject {
    @Published var previewAction: HotKeyAction = .overview
    @Published var showingPinGuide = false
    @Published var showingPinMenu = false
    @Published var showingPinShortcut = false
    @Published var showKeyboard = true
    @Published var canUpdate = false
}

// 设置窗口会预热隐藏页，等用户真正切到卸载页再开始枚举。
private struct RemovalPage: View {
    let model: RemovalModel
    @ObservedObject var selection: SettingsSelection

    var body: some View {
        RemovalView(model: model)
            .task(id: selection.page) {
                if selection.page == .uninstall { await model.refresh() }
            }
    }
}

private struct SettingsDetail: View {
    @ObservedObject var controller: SettingsController
    @ObservedObject var preferences: Preferences
    let active: SettingsPage
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    @StateObject private var interaction = SettingsInteraction()
    @FocusState private var focusedAction: HotKeyAction?

    var body: some View {
        VStack(spacing: 0) {
            header
            if active == .uninstall {
                RemovalPage(model: controller.removal, selection: controller.selection)
                    .frame(maxWidth: 650).padding(.horizontal, SettingsLayout.sideInset)
                    .padding(.top, 6).padding(.bottom, 16)
                    .frame(maxWidth: .infinity)
            } else if active == .excluded {
                SettingsExclusions(preferences: preferences)
                    .frame(maxWidth: 610).padding(.horizontal, SettingsLayout.sideInset)
                    .padding(.top, 6).padding(.bottom, 16)
                    .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { reader in
                    SettingsScrollView {
                        VStack(alignment: .leading, spacing: sectionSpacing) {
                            pageContent
                        }
                        .frame(maxWidth: 610, alignment: .leading)
                        .padding(.top, SettingsLayout.topInset).padding(.bottom, SettingsLayout.bottomInset)
                    }
                    .onChange(of: controller.recording ?? controller.shortcutIssue?.action) { _, action in
                        guard let action, active == controller.selection.page else { return }
                        withAnimation(still ? nil : .easeOut(duration: 0.14)) { reader.scrollTo(action) }
                    }
                }
            }
            if let notice = controller.message ?? controller.additionNotice {
                HStack(spacing: 8) {
                    Label(notice, systemImage: controller.message == nil ? "info.circle" : "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("知道了") {
                        controller.message = nil
                        controller.additionNotice = nil
                    }
                }
                .font(.callout).padding(.horizontal, SettingsLayout.sideInset).padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.settingsIconStyle, iconStyle)
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder private var pageContent: some View {
        switch active {
        case .general: general
        case .shortcuts: shortcuts
        case .windows: windowManagement
        case .snipping: snipping
        case .history:
            ClipboardSettings(history: controller.history,
                              add: { controller.chooseApplications(forHistory: true) },
                              willDisable: {
                                  if controller.recording == .history { controller.stopRecording() }
                              }) {
                shortcutRow(.history, original: .defaultHistory, compact: true)
            }
        case .transfer:
            TransferSettings(keys: shortcutRow(.transfer, original: .defaultTransfer, compact: true))
        case .wheel: WheelSettings()
        case .voice: VoiceSettings()
        case .development: DeveloperSettings()
        case .spaces: WorkspaceSettings()
        case .uninstall: EmptyView()
        case .island: IslandSettings(island: .shared)
        case .thermal: ThermalSettings(monitor: controller.thermal, spacing: sectionSpacing)
        case .memory:
            let options = MemoryMonitor.shared.options
            MemorySettings(options: options) { style, display in
                ActiveMenuPreview(selection: controller.selection, style: style, display: display)
            } shortcut: {
                shortcutRow(.memory, original: .defaultMemory, compact: true)
            }
        case .excluded: EmptyView() // 搜索栏固定在列表外。
        case .about: about
        }
    }

    private var sectionSpacing: CGFloat {
        if scheme == .dark { return active == .memory ? 12 : 14 }
        return active == .windows || active == .snipping ? 14 : 18
    }

    private var iconStyle: SettingsIconStyle {
        switch active {
        case .windows, .snipping, .transfer, .wheel, .voice, .development, .spaces, .island, .uninstall, .about, .excluded: .plain
        case .thermal: .tinted
        default: .tile
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if active == .spaces { WorkspaceTitle() }
            else {
                Text(active.title).font(.system(size: scheme == .dark ? 20 : 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            switch active {
            case .transfer:
                Button("打开中转站", systemImage: "tray.full") { controller.run(.transfer) }
            case .spaces:
                WorkspaceSwitchButton { controller.run(.spaces) }
            case .memory:
                Button("查看系统监控", systemImage: "waveform.path.ecg") { controller.run(.memory) }
            case .windows:
                Button("查看窗口", systemImage: "rectangle.on.rectangle") { controller.run(.overview) }
            case .snipping:
                Button("从剪贴板贴图") { controller.run(.pin) }
                Button("开始截图", systemImage: "viewfinder") { controller.run(.snip) }.buttonStyle(.borderedProminent)
            case .history:
                HistorySettingsButton(history: controller.history) { controller.run(.history) }
            case .excluded:
                Button("添加应用…", systemImage: "plus", action: controller.addApplications)
            default: EmptyView()
            }
        }
        .labelStyle(.titleAndIcon)
        .font(.system(size: 12, weight: .medium))
        .disabled(controller.isRecording)
        .frame(maxWidth: 610, minHeight: 30)
        .padding(.horizontal, SettingsLayout.sideInset)
        .padding(.top, scheme == .dark ? 19 : 23).padding(.bottom, scheme == .dark ? 9 : 11)
    }

    private var rowDivider: some View {
        Divider().padding(.leading, 34)
    }

    private func row(_ title: String, _ symbol: String, _ color: Color, detail: String? = nil,
                     height: CGFloat, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol, color)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(detail == nil ? .regular : .medium)
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(Color.settingsSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control()
        }
        .frame(minHeight: height)
    }

    private func setting(_ title: String, _ symbol: String, _ color: Color, detail: String? = nil,
                         isOn: Binding<Bool>) -> some View {
        row(title, symbol, color, detail: detail, height: detail == nil ? windowRowHeight : (scheme == .dark ? 62 : 57)) {
            Toggle(title, isOn: isOn).settingsSwitch()
        }
    }

    @ViewBuilder private var general: some View {
        let ready = controller.screenAllowed && controller.accessibilityAllowed
        let summary = HStack(spacing: 10) {
            if ready {
                SettingsArtwork("general").frame(width: 80, height: 56).accessibilityHidden(true)
            } else {
                Image(systemName: "lock.shield").font(.system(size: 36)).foregroundStyle(.secondary)
                    .frame(width: 80, height: 56).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(ready ? "系统权限已就绪" : "系统权限待开启").font(.system(size: 14, weight: .semibold))
                Text(ready ? "可以预览窗口、截图和自动粘贴" : "开启下方权限后，可以预览窗口、截图和自动粘贴")
                    .font(.callout).foregroundStyle(Color.settingsSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: scheme == .dark ? 81 : 71, alignment: .leading)
        if scheme == .dark {
            summary
        } else {
            SettingsSection { summary }
        }
        SettingsSection("系统权限") {
            accessRow("屏幕录制", detail: "显示窗口缩略图，截取屏幕画面", screen: true)
            rowDivider
            accessRow("辅助功能", detail: "切换、恢复或关闭窗口，自动粘贴历史内容", screen: false)
        }
        .padding(.top, scheme == .dark ? 8 : 0)
        if !ready {
            DisclosureGroup("已经授权，仍无法使用？") {
                Text("请重新打开\(AppBrand.name)。仍未生效时，在「隐私与安全性」中移除旧条目，再添加「应用程序」中的\(AppBrand.name)。")
                    .foregroundStyle(Color.settingsSecondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }.font(.callout)
        }
        SettingsSection("启动与更新") {
            setting("登录时自动启动", "power", .indigo, detail: "登录 Mac 后在菜单栏运行", isOn: Binding(
                get: { controller.loginStatus == .enabled }, set: controller.setLoginItem
            ))
            if controller.loginStatus == .requiresApproval {
                rowDivider
                row("等待 macOS 允许登录项", "clock", .orange, height: 40) {
                    Button("打开系统设置") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            rowDivider
            setting("自动检查更新", "arrow.triangle.2.circlepath", .green, detail: "安装更新并重启前会先征得你的确认", isOn: Binding(
                get: { !AppBrand.trial && controller.updater.automaticallyChecksForUpdates },
                set: { controller.updater.automaticallyChecksForUpdates = $0 }
            ))
        }
        .disabled(AppBrand.trial)
        .padding(.top, ready && scheme == .dark ? 20 : 0)
    }

    private func accessRow(_ title: String, detail: String, screen: Bool) -> some View {
        let enabled = screen ? controller.screenAllowed : controller.accessibilityAllowed
        return row(title, screen ? "rectangle.dashed.badge.record" : "accessibility", screen ? .blue : .teal,
                   detail: detail, height: scheme == .dark ? 67 : 62) {
            if enabled {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle").foregroundStyle(.green).accessibilityHidden(true)
                    Text("已开启").font(.callout).foregroundStyle(Color.settingsSecondary)
                }
            } else {
                Button("去开启") { controller.requestAccess(screen: screen) }.accessibilityLabel("开启\(title)")
            }
        }
    }

    private func shortcutWarning(_ value: Shortcut) -> String? {
        // 只提示可能冲突的常用组合，不影响快捷键注册。
        guard value.modifiers == .command, let key = value.menuKey,
              let operation = ["w": "关闭窗口", "q": "退出应用", "c": "复制", "v": "粘贴",
                               "x": "剪切", "s": "保存", "z": "撤销", "a": "全选"][key] else { return nil }
        return "\(value.label) 也常用于\(operation)，可能影响其他应用。"
    }

    private func shortcutRow(_ action: HotKeyAction, original: Shortcut, compact: Bool = false) -> some View {
        let value = preferences.shortcut(for: action)
        let capturing = controller.recording == action
        let full = active == .shortcuts
        let selected = full && (controller.recording ?? interaction.previewAction) == action
        let item: (title: String, detail: String, icon: String, color: Color) = switch action {
        case .overview: ("窗口管理", "查看、搜索与切换窗口", "rectangle.on.rectangle", .blue)
        case .snip: ("截图", "截取区域或窗口，识别文字或滚动截图", "viewfinder", .teal)
        case .transfer: ("文件中转站", "集中暂存并拖出文件", "tray.full", .orange)
        case .spaces: ("工作区", "保存并恢复窗口布局", "rectangle.3.group", .indigo)
        case .memory: ("系统监控", "查看实时网速、内存和进程详情", "waveform.path.ecg", .green)
        case .history: ("剪贴板历史", "开启记录后可搜索并粘贴历史内容", "doc.on.clipboard", .purple)
        case .pin: ("从剪贴板贴图", "截图时贴出选区，平时贴出图片或文字", "pin.fill", .orange)
        }
        let height: CGFloat = full ? (scheme == .dark ? 58.5 : 56.5)
            : (active == .windows ? windowRowHeight : (compact ? 36 : (scheme == .dark ? 42.5 : 37.5)))
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                SettingsIcon(compact ? "keyboard" : item.icon, compact ? (active == .memory ? .purple : .indigo) : item.color)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(compact ? "全局快捷键" : item.title).fontWeight(full ? .medium : .regular)
                        if !compact && action == .history {
                            ClipboardShortcutStatus(history: controller.history)
                        }
                    }
                    if full {
                        Text(item.detail).font(.callout).foregroundStyle(Color.settingsSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Button {
                    if full && interaction.previewAction != action { interaction.previewAction = action }
                    if capturing { controller.stopRecording() }
                    else { controller.beginRecording(action) }
                } label: {
                    // 按键组合和取消共用点击区域，录入后可以直接在原处再点一次。
                    ZStack(alignment: .trailing) {
                        ShortcutCaps(shortcut: value).opacity(capturing ? 0 : 1)
                        Text("取消录入").foregroundStyle(.tint).opacity(capturing ? 1 : 0)
                    }
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                    .animation(still ? nil : .easeOut(duration: 0.12), value: capturing)
                }
                .buttonStyle(SettingsPressStyle())
                .focused($focusedAction, equals: action)
                .help("点按自定义快捷键，至少包含 ⌘、⌥、⌃ 中的一个。按 Esc 取消。")
                .accessibilityLabel(capturing ? "取消录入" : "自定义\(item.title)快捷键，当前为 \(value.label)")
                Button {
                    controller.resetShortcut(action, to: original)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 20, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SettingsPressStyle())
                .foregroundStyle(Color.settingsSecondary)
                .accessibilityLabel("恢复\(item.title)默认快捷键")
                .help("恢复默认（\(original.label)）")
                .disabled(value == original && !capturing)
            }
            if let issue = controller.shortcutIssue, issue.action == action {
                HStack {
                    Label(issue.text, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if !capturing { Button("知道了") { controller.shortcutIssue = nil } }
                }.font(.callout)
            } else if capturing {
                Text("按下新的组合键，按 Esc 取消。").font(.callout).foregroundStyle(.tint)
            } else if let warning = shortcutWarning(value) {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(Color.settingsSecondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 34)
            }
        }
        .padding(.vertical, compact ? 2 : 4)
        .frame(minHeight: height)
        .background {
            if full {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(settingsRGB: scheme == .dark ? 0x1A3838 : 0xE8F2FF))
                    .padding(.horizontal, scheme == .dark ? 0 : -11)
                    .padding(.vertical, 3)
                    .opacity(selected ? 1 : 0)
                    .animation(still ? nil : .easeOut(duration: 0.12), value: selected)
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside && full && !controller.isRecording && interaction.previewAction != action {
                interaction.previewAction = action
            }
        }
        .disabled(controller.isRecording && !capturing)
        .id(action)
    }

    private var shortcuts: some View {
        let action = controller.recording ?? interaction.previewAction
        return VStack(alignment: .leading, spacing: 14) {
            SettingsSection {
                shortcutRow(.overview, original: .optionTab)
                rowDivider.opacity(action == .overview || action == .snip ? 0 : 1)
                shortcutRow(.snip, original: .defaultSnip)
                rowDivider.opacity(action == .snip || action == .pin ? 0 : 1)
                shortcutRow(.pin, original: .defaultPin)
                rowDivider.opacity(action == .pin || action == .history ? 0 : 1)
                shortcutRow(.history, original: .defaultHistory)
                rowDivider.opacity(action == .history || action == .memory ? 0 : 1)
                shortcutRow(.memory, original: .defaultMemory)
                rowDivider
                shortcutRow(.transfer, original: .defaultTransfer)
                rowDivider
                shortcutRow(.spaces, original: .defaultSpaces)
            }
            Button {
                withAnimation(still ? nil : .smooth(duration: 0.17)) { interaction.showKeyboard.toggle() }
            } label: {
                HStack {
                    Text("键盘示意").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.settingsSecondary)
                        .rotationEffect(.degrees(interaction.showKeyboard ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 2).frame(minHeight: 24).contentShape(Rectangle())
            }
            .buttonStyle(SettingsPressStyle())
            .accessibilityLabel(interaction.showKeyboard ? "收起键盘示意" : "展开键盘示意")
            if interaction.showKeyboard {
                SettingsKeyboard(shortcut: preferences.shortcut(for: action), tint: .accentColor)
                    .frame(maxWidth: 458, minHeight: 154, maxHeight: 154)
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
        }
        .onChange(of: focusedAction) { _, value in
            if let value, interaction.previewAction != value { interaction.previewAction = value }
        }
    }

    private var windowRowHeight: CGFloat { scheme == .dark ? 34.5 : 34 }

    @ViewBuilder private var windowManagement: some View {
        WindowLayoutPreview(width: preferences.thumbnailWidth, columns: preferences.columns)
        SettingsSection {
            shortcutRow(.overview, original: .optionTab, compact: true)
            rowDivider
            row("切换方式", "arrow.left.arrow.right", .blue, height: windowRowHeight) {
                Picker("切换方式", selection: $preferences.switchMode) {
                    Text("按一次，自由浏览").tag(SwitchMode.browse)
                    Text("按住选择，松开切换").tag(SwitchMode.holdToSwitch)
                    Text("按住浏览，松开收起").tag(SwitchMode.holdToBrowse)
                }.labelsHidden().fixedSize()
            }
            rowDivider
            setting("关闭最后一个窗口时询问是否退出应用", "xmark.rectangle", .orange,
                    isOn: $preferences.askToQuitLastWindow)
        }
        SettingsSection {
            row("缩略图宽度", "rectangle.expand.vertical", .teal, height: windowRowHeight) {
                Slider(value: $preferences.thumbnailWidth, in: 168...360, step: 8)
                    .frame(maxWidth: 156)
                    .accessibilityLabel("缩略图宽度")
                Text("\(Int(preferences.thumbnailWidth)) pt")
                    .monospacedDigit().frame(width: 58, alignment: .trailing)
            }
            rowDivider
            row("每行窗口数", "square.grid.3x2", .indigo, height: windowRowHeight) {
                Picker("每行窗口数", selection: $preferences.columns) {
                    Text("自动").tag(0)
                    ForEach(1...8, id: \.self) { Text("\($0) 个").tag($0) }
                }.labelsHidden().fixedSize()
            }
            rowDivider
            row("背景不透明度", "circle.lefthalf.filled", .purple, height: windowRowHeight) {
                Slider(value: $preferences.opacity, in: 0.1...1, step: 0.05)
                    .frame(maxWidth: 156)
                    .accessibilityLabel("背景不透明度")
                Text(preferences.opacity, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(width: 58, alignment: .trailing)
            }
        }
        SettingsSection {
            setting("模糊背景", "circle.dotted", .purple, isOn: $preferences.blur)
            rowDivider
            setting("提前加载窗口预览", "bolt.fill", .orange, isOn: $preferences.preloadPreviews)
            rowDivider
            setting("包含最小化及其他离屏窗口", "rectangle.on.rectangle", .blue, isOn: $preferences.includeOffscreen)
            rowDivider
            Button { controller.select(.excluded) } label: {
                row("排除应用", "eye.slash", .orange, height: windowRowHeight) {
                    HStack(spacing: 6) {
                        Text(preferences.excluded.isEmpty ? "无" : "\(preferences.excluded.count) 个应用")
                        Image(systemName: "chevron.right").font(.callout.weight(.semibold)).accessibilityHidden(true)
                    }.foregroundStyle(Color.settingsSecondary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(SettingsPressStyle())
        }
    }

    @ViewBuilder private var snipping: some View {
        SnippingPreview()
        if !controller.screenAllowed {
            HStack {
                Label("截图需要屏幕录制权限。仍可从剪贴板贴出图片或文字。", systemImage: "lock.shield")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("去开启") { controller.requestAccess(screen: true) }
                    .accessibilityLabel("开启屏幕录制权限")
            }
        }
        SettingsSection {
            shortcutRow(.snip, original: .defaultSnip)
            rowDivider
            shortcutRow(.pin, original: .defaultPin)
        }
        SettingsSegments(label: "操作指南", items: [false, true],
                         selection: $interaction.showingPinGuide, width: 110) { pin in
            pin ? "管理贴图" : "截图与标注"
        }
        .frame(maxWidth: .infinity, alignment: scheme == .dark ? .leading : .center)
        SettingsSection {
            if interaction.showingPinGuide {
                guide("移动与缩放", "arrow.up.left.and.arrow.down.right", .blue, "拖动移位，滚轮或双指缩放")
                guide("调节透明度", "circle.lefthalf.filled", .purple, "按住 ⌥ 滚动")
                guide("另存为 PNG", "square.and.arrow.down", .teal, "⌘ S")
                guide("隐藏全部贴图", "eye.slash", .orange, "菜单栏 → \(AppBrand.name) → 隐藏全部贴图")
                guide("关闭贴图", "xmark", .gray, "双击或 Esc")
                rowDivider
                DisclosureGroup("右键菜单", isExpanded: $interaction.showingPinMenu) {
                    guide("防止误触", "lock", .blue, "锁定位置与缩放")
                    guide("工具条", "menubar.rectangle", .indigo, "显示悬浮工具条")
                    guide("旋转、翻转与灰度", "rotate.right", .teal, "图像处理")
                }.padding(.vertical, 9)
            } else {
                guide("选取窗口或区域", "rectangle.dashed", .teal, "单击窗口、拖动框选或 ⌘ A 全屏")
                guide("识别文字", "text.viewfinder", .blue, "点按选区上方的「识别文字」，拖选或校对后复制")
                guide("滚动截图", "arrow.up.and.down.square", .teal, "标注前点按「滚动截图」，向下滚动后点按「完成」")
                guide("标注前微调", "arrowkeys", .blue, "方向键移动 1 像素，按住 ⇧ 移动 10 像素")
                DisclosureGroup(isExpanded: $interaction.showingPinShortcut) {
                    guide("编辑文字时", "textformat", .indigo, "⌘ P 贴图，Esc 取消文字编辑")
                } label: {
                    guide("贴在屏幕上", "pin.fill", .orange, "点按图钉、按 P 或 \(preferences.shortcut(for: .pin).label)")
                }
                .disclosureGroupStyle(GuideDisclosureStyle())
                guide("橡皮擦", "eraser", .pink, "点按或拖过标注即可擦除")
                guide("撤销与重做", "arrow.uturn.backward", .purple, "⌘ Z 撤销，⌘ ⇧ Z 重做")
                guide("复制或保存", "doc.on.doc", .indigo, "回车、⌘ C 或未选工具时双击选区复制，⌘ S 保存")
                guide("取消截图", "xmark", .gray, "右键或 Esc")
            }
        }
        .clipped()
    }

    private func guide(_ title: String, _ icon: String, _ color: Color, _ value: String) -> some View {
        row(title, icon, color, height: scheme == .dark ? 32.5 : 31) {
            Text(value).font(.callout).foregroundStyle(Color.settingsSecondary).multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private struct GuideDisclosureStyle: DisclosureGroupStyle {
        @Environment(\.accessibilityReduceMotion) private var still

        @ViewBuilder func makeBody(configuration: Configuration) -> some View {
            Button {
                withAnimation(still ? nil : .smooth(duration: 0.17)) { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    configuration.label
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.settingsSecondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SettingsPressStyle())
            .accessibilityValue(configuration.isExpanded ? "已展开" : "已折叠")
            if configuration.isExpanded { configuration.content.transition(.opacity) }
        }
    }

    private var updateTitle: String {
        if controller.updateUnavailable { return "更新服务不可用" }
        if let attempt = controller.updateRetry {
            return "取消更新重试（\(attempt)/\(UpdateRoute.retryDelays.count)）"
        }
        return "检查更新…"
    }

    private var about: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        let dark = scheme == .dark
        let iconSize: CGFloat = dark ? 92 : 102
        let height: CGFloat = dark ? 56.5 : 53.5
        return VStack(spacing: 0) {
            SettingsLandscape().frame(height: 166)
                .clipShape(RoundedRectangle(cornerRadius: 11))
                .overlay {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: iconSize, height: iconSize)
                        .shadow(color: .black.opacity(0.18), radius: 5, y: 2).offset(y: dark ? 97 : -18)
                }
                .accessibilityHidden(true)
            Text(AppBrand.name).font(.system(size: 23, weight: .bold)).padding(.top, dark ? 66 : 24)
            Text("版本 \(version) (\(build))").foregroundStyle(Color.settingsSecondary)
                .textSelection(.enabled).padding(.top, 8)
            SettingsSection {
                row("软件更新", "arrow.triangle.2.circlepath", .blue, height: height) {
                    Button(updateTitle, action: controller.checkForUpdates)
                        .disabled(controller.updateUnavailable || (!interaction.canUpdate && controller.updateRetry == nil))
                        .onReceive(controller.updater.publisher(for: \.canCheckForUpdates)) { available in
                            if interaction.canUpdate != available { interaction.canUpdate = available }
                        }
                }
                if let url = URL(string: "https://github.com/xialijun0110-droid/WindowPeek") {
                    rowDivider
                    Link(destination: url) {
                        row("GitHub 项目主页", "chevron.left.forwardslash.chevron.right", .indigo, height: height) {
                            Image(systemName: "arrow.up.right").foregroundStyle(.tint).accessibilityHidden(true)
                        }.contentShape(Rectangle())
                    }.buttonStyle(SettingsPressStyle())
                }
                if let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil) {
                    rowDivider
                    Button { NSWorkspace.shared.open(license) } label: {
                        row("查看非商业许可协议", "doc.text", .orange, height: height) {
                            Image(systemName: "arrow.up.right").foregroundStyle(.tint).accessibilityHidden(true)
                        }.contentShape(Rectangle())
                    }.buttonStyle(SettingsPressStyle())
                }
            }
            .padding(.top, dark ? 28 : 43)
            if let copyright = info?["NSHumanReadableCopyright"] as? String {
                Text(copyright).font(.callout).foregroundStyle(Color.settingsSecondary)
                    .multilineTextAlignment(.center).padding(.top, 28)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ClipboardShortcutStatus: View {
    @ObservedObject var history: ClipHistory

    var body: some View {
        if !history.enabled {
            Text("开启记录后生效").font(.callout).foregroundStyle(Color.settingsSecondary)
        }
    }
}

// 设置窗口会预加载隐藏页，仅在查看系统监控时订阅实时读数。
private struct ActiveMenuPreview: View {
    @ObservedObject var selection: SettingsSelection
    let style: MonitorMenuStyle
    let display: MonitorMemoryStyle

    var body: some View {
        if selection.page == .memory {
            MonitorMenuPreview(style: style, display: display)
        }
    }
}

// 使用窗口总览的布局规则绘制示意图，不读取用户的窗口或截图。
private struct WindowLayoutPreview: View {
    let width: Double
    let columns: Int
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let layout = Grid(count: 8, screen: screen, preferredWidth: width, fixedColumns: columns)
        let summary = "布局预览，以 8 个窗口为例，每行 \(layout.columns) 个"
        SettingsLandscape()
            .frame(height: 133)
            .overlay {
                GeometryReader { geometry in
                    // 背景按比例铺满，缩放示意窗口时为两侧的塔和日月留出空间。
                    let landscapeWidth = max(geometry.size.width, geometry.size.height * 583 / 156)
                    let scale = min(0.245, landscapeWidth * 0.42 / layout.canvas.width, 102 / layout.canvas.height)
                    let center = geometry.size.width / 2 - landscapeWidth * 0.075
                    ForEach(0..<layout.count, id: \.self) { index in
                        let frame = layout.frame(index)
                        PreviewWindow(index: index)
                            .frame(width: frame.width * scale * 0.90, height: frame.height * scale * 0.78)
                            .position(x: center + (frame.midX - layout.canvas.width / 2) * scale,
                                      y: 54 + (frame.midY - layout.canvas.height / 2) * scale * 0.90)
                    }
                    .animation(still ? nil : .smooth(duration: 0.16), value: layout.columns)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 11))
            .accessibilityElement(children: .ignore).accessibilityLabel(summary).help(summary)
    }
}

extension Color {
    static var settingsSecondary: Color { .primary.opacity(0.72) }
}

private struct HistorySettingsButton: View {
    @ObservedObject var history: ClipHistory
    let show: () -> Void

    var body: some View {
        Button("查看历史", systemImage: "clock.arrow.circlepath", action: show)
            .disabled(!history.enabled)
    }
}

struct SettingsSection<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    private let title: String?
    private let grouped: Bool
    private let content: Content

    init(_ title: String? = nil, grouped: Bool = false, @ViewBuilder content: () -> Content) {
        self.grouped = grouped
        self.title = title
        self.content = content()
    }

    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: dark ? 10 : 8) {
            if let title {
                Text(title).font(.headline).padding(.leading, 1).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, dark && !grouped ? 4 : 14).padding(.vertical, dark && !grouped ? 0 : 4)
                .background {
                    if grouped {
                        RoundedRectangle(cornerRadius: 11).fill(Color.toolGroup)
                            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.7))
                    } else if dark {
                        VStack(spacing: 0) {
                            Divider()
                            Spacer(minLength: 0)
                            Divider()
                        }
                    } else {
                        SettingsCardBackground()
                    }
                }
        }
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
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 6)
                    .frame(minWidth: 25, minHeight: 23)
                    .background {
                        let key = RoundedRectangle(cornerRadius: 5.5)
                        key.fill(Color(settingsRGB: dark ? 0x393B40 : 0xFFFFFF))
                            .overlay(key.strokeBorder(Color.secondary.opacity(dark ? 0.20 : 0.30), lineWidth: 0.8))
                            .shadow(color: .black.opacity(0.12), radius: 0.6, y: 0.5)
                    }
            }
        }
        .fixedSize()
        .frame(minHeight: 28)
        .contentShape(Rectangle())
    }
}
