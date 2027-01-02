import AppKit
import Sparkle

// 应用显示名取自应用包，偏好、钥匙串和后台服务继续使用原来的标识。
enum AppBrand {
    #if FRIDAY_TRIAL
    static let trial = true
    #else
    static let trial = false
    #endif
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "星期五"
}

@main
@MainActor
final class WindowPeek: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let preferences = Preferences()
    private lazy var previews = PreviewLoader(preferences: preferences)
    private let hotKey = GlobalHotKey()
    private var statusItem: NSStatusItem!
    private let browse = NSMenuItem()
    private let capture = NSMenuItem()
    private let pin = NSMenuItem()
    private let transferItem = NSMenuItem()
    private let spacesItem = NSMenuItem()
    private let memoryItem = NSMenuItem()
    private let memory = MemoryMonitor.shared
    private let historyItem = NSMenuItem()
    private let history = ClipHistory()
    private let thermal = ThermalMonitor()
    private var shelf: ClipShelf?
    private let togglePins = NSMenuItem()
    private let closePins = NSMenuItem()
    private let pins = PinBoard()
    private lazy var snips = SnipController(
        onPin: { [weak self] image, rect in self?.pins.pin(image, at: rect) },
        onNotice: { [weak self] in self?.notify($0) }
    )
    private let checkUpdates = NSMenuItem()
    private lazy var updateDriver = UpdateDriver(hostBundle: .main, delegate: self)
    private lazy var updater = SPUUpdater(
        hostBundle: .main, applicationBundle: .main, userDriver: updateDriver, delegate: updateDriver
    )
    private var panel: Overview?
    private var toast: NSPanel?
    private lazy var settings = SettingsController(
        preferences: preferences,
        updater: updater,
        changeShortcut: { [weak self] action, value in self?.changeShortcut(action, value) },
        preview: { [weak self] in self?.show() },
        capture: { [weak self] in self?.takeScreenshot() },
        pin: { [weak self] in self?.pastePin() },
        history: history, thermal: thermal, showHistory: { [weak self] in self?.showHistory() },
        checkForUpdates: { [weak self] in self?.checkForUpdates() }
    )

    static func main() {
        let app = NSApplication.shared
        if AppBrand.trial { UserDefaults.standard.register(defaults: ["thermalEnabled": false, "memoryStatus": false]) }
        let delegate = WindowPeek()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        pins.onChange = { [weak self] in self?.updatePinMenu() }
        pins.onNotice = { [weak self] in self?.notify($0) }
        pins.onSave = { [weak self] image, done in self?.snips.savePinnedImage(image, completion: done) }
        pins.onChooseFile = { [weak self] done in self?.snips.choosePinImage(completion: done) }
        previews.onSuspend = { [weak self] in
            self?.panel?.dismiss()
            self?.snips.cancel()
            self?.pins.hide()
            self?.shelf?.dismiss()
            TransferStation.shared.suspended = true
            FileWheel.shared.dismiss()
            WorkspaceStore.shared.dismiss()
            self?.history.suspend(true)
            TaskIsland.shared.suspend(true)
            self?.memory.suspend(true)
            self?.thermal.suspend(true)
            self?.toast?.orderOut(nil)
        }
        previews.onResume = { [weak self] in
            TransferStation.shared.suspended = false
            self?.history.suspend(false)
            TaskIsland.shared.suspend(false)
            self?.memory.suspend(false)
            self?.thermal.suspend(false)
        }
        TaskIsland.shared.settings = { [weak self] in self?.settings.showIsland() }
        TaskIsland.shared.captureActive = { [weak self] in self?.snips.isActive == true }
        TaskIsland.shared.start()
        previews.start()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.statusIcon()
        if AppBrand.trial {
            statusItem.length = NSStatusItem.variableLength
            statusItem.button?.title = "试"
        }
        let menu = NSMenu()
        let heading = NSMenuItem.sectionHeader(title: AppBrand.name)
        let icon = NSApp.applicationIconImage.copy() as? NSImage
        icon?.size = NSSize(width: 24, height: 24)
        heading.image = icon
        menu.addItem(heading)
        menu.addItem(.separator())
        func add(_ item: NSMenuItem, _ action: Selector, _ symbol: String) {
            item.target = self
            item.action = action
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        add(browse, #selector(showFromMenu), "macwindow.on.rectangle")
        add(spacesItem, #selector(showSpaces), "rectangle.3.group")
        add(transferItem, #selector(showTransfer), "tray.full")
        add(NSMenuItem(title: "文件处理轮盘…", action: nil, keyEquivalent: ""), #selector(openWheel), "circle.grid.2x2")
        add(NSMenuItem(title: "录音转文字…", action: nil, keyEquivalent: ""), #selector(openAudio), "waveform")
        add(capture, #selector(takeScreenshot), "viewfinder")
        add(pin, #selector(pastePin), "doc.on.clipboard")
        add(historyItem, #selector(showHistory), "clock.arrow.circlepath")
        add(memoryItem, #selector(showMemory), "waveform.path.ecg")
        add(NSMenuItem(title: "本地开发服务中心", action: nil, keyEquivalent: ""), #selector(openServices), "server.rack")
        add(togglePins, #selector(toggleAllPins), "eye")
        add(closePins, #selector(closeAllPins), "xmark.rectangle")
        updatePinMenu()
        menu.addItem(.separator())
        add(NSMenuItem(title: "AI 任务灵动岛", action: nil, keyEquivalent: ""), #selector(showIsland), "capsule")
        add(NSMenuItem(title: "应用深度卸载…", action: nil, keyEquivalent: ""), #selector(showUninstall), "trash")
        menu.addItem(.separator())
        let prefs = menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        prefs.target = self
        prefs.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        checkUpdates.title = "检查更新…"
        checkUpdates.target = self
        checkUpdates.action = #selector(checkForUpdates)
        updateDriver.retryStatus = { [weak self] attempt in
            self?.settings.updateRetry = attempt
            self?.checkUpdates.title = attempt.map { "取消更新重试（\($0)/\(UpdateRoute.retryDelays.count)）" } ?? "检查更新…"
            if let attempt, let screen = NSScreen.main {
                self?.notice("连接中断，正在切换 GitHub 下载地址（\(attempt)/\(UpdateRoute.retryDelays.count)）", screen: screen)
            }
        }
        #if FRIDAY_TRIAL
        settings.updateUnavailable = true
        #else
        do {
            try updater.start()
        } catch {
            checkUpdates.title = "更新服务不可用"
            settings.updateUnavailable = true
            checkUpdates.toolTip = error.localizedDescription
        }
        menu.addItem(checkUpdates)
        #endif
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出\(AppBrand.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        hotKey.onPress = { [weak self] action, reverse in self?.pressed(action, reverse: reverse) }
        history.onEnabled = { [weak self] enabled in
            guard let self else { return }
            if !enabled {
                self.hotKey.unregister(.history)
                self.shelf?.dismiss()
            }
            self.registerMissingShortcuts()
            if enabled && !self.hotKey.isRegistered(.history) {
                self.settings.show(shortcutError: "剪贴板快捷键已被占用，请重新录入。", action: .history)
            }
        }
        thermal.onSettings = { [weak self] in self?.settings.showThermal() }
        memory.onSettings = { [weak self] in self?.settings.showMemory() }
        memory.onNotice = { [weak self] message in self?.notify(message) }
        memory.canPresent = { [weak self] in
            guard let self, !self.snips.isActive, !self.settings.isRecording, NSApp.modalWindow == nil else { return false }
            self.panel?.dismiss()
            self.shelf?.dismiss()
            self.toast?.orderOut(nil)
            return true
        }
        FileWheel.shared.start { [weak self] in self?.notify($0) }
        VoiceStudio.shared.settings = { [weak self] in self?.settings.showVoice() }
        TransferStation.shared.start()
        TransferStation.shared.settings = { [weak self] in self?.settings.showTransfer() }
        TransferStation.shared.changed = { [weak self] in
            if !TransferStation.shared.enabled { self?.hotKey.unregister(.transfer) }
            self?.registerMissingShortcuts()
        }
        let spaces = WorkspaceStore.shared
        spaces.settings = { [weak self] in self?.settings.showSpaces() }
        spaces.windows = { [weak self] in self?.show() }
        spaces.notice = { [weak self] in self?.notify($0) }
        spaces.exclusions = { [weak self] in Set(self?.preferences.excluded ?? []) }
        spaces.reserved = { [weak self] shortcut in
            guard let self else { return true }
            return HotKeyAction.allCases.contains { $0.combinations(for: self.preferences.shortcut(for: $0)).contains(shortcut) }
        }
        spaces.canSwitch = { [weak self] in
            guard let self else { return false }
            return !self.snips.isActive && !self.settings.isRecording && NSApp.modalWindow == nil && !TransferStation.shared.suspended
        }
        memory.start(anchor: statusItem.button)
        thermal.start()
        history.start()
        registerMissingShortcuts()
        spaces.registerShortcuts()
        if let action = HotKeyAction.allCases.first(where: { shouldRegister($0) && !hotKey.isRegistered($0) }) {
            settings.show(shortcutError: "\(title(action))快捷键已被占用，请重新录入。", action: action)
        } else if AppBrand.trial || !UserDefaults.standard.bool(forKey: "welcomed") {
            if AppBrand.trial { settings.showWheel() } else { settings.show() }
            UserDefaults.standard.set(true, forKey: "welcomed")
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem !== checkUpdates || updateDriver.isWaitingForManualRetry || updater.canCheckForUpdates
    }

    @objc private func checkForUpdates() {
        guard !AppBrand.trial else { return }
        if updateDriver.isWaitingForManualRetry {
            updateDriver.cancelRetry()
            return
        }
        updater.checkForUpdates()
    }

    // 小尺寸菜单栏仅保留反应堆外环、倒三角和镂空 F，前景色跟随系统。
    private static func statusIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: CGRect(x: 1.85, y: 0.85, width: 16.3, height: 16.3))

            ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: 1.9, y: 4.5))
            ctx.addLine(to: CGPoint(x: 18.1, y: 4.5))
            ctx.addLine(to: CGPoint(x: 10, y: 17))
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)

            ctx.setBlendMode(.clear)
            ctx.move(to: CGPoint(x: 9.4, y: 6.2))
            ctx.addLine(to: CGPoint(x: 13.9, y: 6.2))
            ctx.addLine(to: CGPoint(x: 12.8, y: 7.6))
            ctx.addLine(to: CGPoint(x: 10.3, y: 7.6))
            ctx.addLine(to: CGPoint(x: 9.9, y: 8.7))
            ctx.addLine(to: CGPoint(x: 12.1, y: 8.7))
            ctx.addLine(to: CGPoint(x: 11, y: 10.1))
            ctx.addLine(to: CGPoint(x: 9.4, y: 10.1))
            ctx.addLine(to: CGPoint(x: 9, y: 11.2))
            ctx.addLine(to: CGPoint(x: 7.1, y: 12.1))
            ctx.closePath()
            ctx.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = AppBrand.name
        return image
    }

    private func title(_ action: HotKeyAction) -> String {
        switch action {
        case .overview: return "窗口管理"
        case .snip: return "截图"
        case .pin: return "从剪贴板贴图"
        case .history: return "剪贴板历史"
        case .memory: return "系统监控"
        case .transfer: return "文件中转站"
        case .spaces: return "一键工作区"
        }
    }

    private func shouldRegister(_ action: HotKeyAction) -> Bool {
        (action != .history || history.enabled) && (action != .transfer || TransferStation.shared.enabled)
    }

    private func registerMissingShortcuts() {
        for action in HotKeyAction.allCases where shouldRegister(action) && !hotKey.isRegistered(action) {
            _ = hotKey.register(preferences.shortcut(for: action), for: action)
        }
        for (action, item) in [(HotKeyAction.overview, browse), (.snip, capture), (.pin, pin), (.history, historyItem), (.memory, memoryItem), (.transfer, transferItem), (.spaces, spacesItem)] {
            if !shouldRegister(action) {
                item.keyEquivalent = ""
                item.title = action == .transfer ? "设置文件中转站…" : "设置剪贴板历史…"
                continue
            }
            let shortcut = preferences.shortcut(for: action)
            let registered = hotKey.isRegistered(action)
            if registered, let key = shortcut.menuKey {
                item.title = title(action)
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = shortcut.modifiers
            } else {
                item.keyEquivalent = ""
                item.title = title(action) + "     " + (registered ? shortcut.label : "快捷键未启用")
            }
        }
        statusItem.button?.toolTip = AppBrand.name
    }

    private func changeShortcut(_ action: HotKeyAction, _ value: Shortcut) -> String? {
        // 历史未开启时不占用全局粘贴键。仍检查应用内部已配置的快捷键冲突。
        let reserved = HotKeyAction.allCases.filter { $0 != action && (shouldRegister($0) || action == .history) }
        if WorkspaceStore.shared.list.contains(where: { item in
            guard let shortcut = item.shortcut else { return false }
            return action.combinations(for: value).contains(shortcut)
        }) { return "快捷键与工作区冲突，请换一组。" }
        if reserved.contains(where: { other in
            let keys = other.combinations(for: preferences.shortcut(for: other))
            return action.combinations(for: value).contains { keys.contains($0) }
        }) { return "快捷键与其他功能或窗口反向切换键冲突，请换一组。" }
        guard !shouldRegister(action) || hotKey.register(value, for: action) == noErr else {
            return "快捷键与其他功能、窗口反向切换键或系统快捷键冲突，请换一组。"
        }
        preferences.setShortcut(value, for: action)
        registerMissingShortcuts()
        return nil
    }

    private func updatePinMenu() {
        togglePins.isHidden = pins.count == 0
        closePins.isHidden = pins.count == 0
        togglePins.title = (pins.hasVisiblePins ? "隐藏全部贴图" : "显示全部贴图") + "（\(pins.count)）"
        closePins.title = "关闭全部贴图…"
    }

    @objc private func toggleAllPins() { pins.toggleVisible() }

    @objc private func closeAllPins() {
        let alert = NSAlert()
        alert.messageText = "关闭全部 \(pins.count) 张贴图？"
        alert.informativeText = "尚未保存的贴图会丢失。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "全部关闭")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { pins.closeAll() }
    }

    @objc private func openWheel() { settings.showWheel() }
    @objc private func openAudio() { memory.close(); VoiceStudio.shared.show() }
    @objc private func openServices() {
        DispatchQueue.main.async { [weak self] in self?.memory.show(services: true) }
    }

    @objc private func showIsland() {
        TaskIsland.shared.reveal()
    }

    @objc private func showUninstall() {
        settings.showUninstall()
    }

    @objc private func showSpaces() {
        panel?.dismiss(); shelf?.dismiss(); memory.close()
        WorkspaceStore.shared.show()
    }
    @objc private func showTransfer() {
        panel?.dismiss(); shelf?.dismiss(); memory.close()
        TransferStation.shared.show()
    }

    @objc private func showMemory() {
        // 等菜单收起后再显示浮层，避免系统把弹出面板当作菜单外点击。
        DispatchQueue.main.async { [weak self] in self?.memory.toggle() }
    }

    @objc private func showHistory() {
        memory.close()
        guard !snips.isActive, NSApp.modalWindow == nil else { return }
        if let shelf { shelf.dismiss(); return }
        panel?.dismiss()
        toast?.orderOut(nil)
        guard history.enabled else { settings.showHistory(); return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let source = NSWorkspace.shared.frontmostApplication
        history.poll(source: source)
        history.prune()
        let reserved = HotKeyAction.allCases.filter(hotKey.isRegistered).map(preferences.shortcut(for:))
        let view = ClipShelf(screen: screen, history: history, target: source, reserved: reserved)
        view.onDismiss = { [weak self] in self?.shelf = nil }
        view.onSettings = { [weak self] in self?.settings.showHistory() }
        view.onNotice = { [weak self] in self?.notify($0) }
        view.onPin = { [weak self] image, text in self?.pins.pin(image, text: text) }
        shelf = view
        view.present()
    }

    @objc private func takeScreenshot() {
        memory.close()
        shelf?.dismiss()
        guard !snips.isActive else { return }
        panel?.dismiss()
        toast?.orderOut(nil)
        TaskIsland.shared.hideForCapture()
        snips.start()
    }

    @objc private func pastePin() {
        // 截图中只贴当前选区。等待捕获或保存时，也不要误读剪贴板里的旧内容。
        if snips.isActive {
            snips.pinSelection()
            return
        }
        panel?.dismiss()
        shelf?.dismiss()
        pins.paste()
    }

    private func notify(_ message: String) {
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            notice(message, screen: screen)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        VoiceStudio.shared.prepareQuit()
    }

    func applicationWillTerminate(_ notification: Notification) {
        updateDriver.cancelRetry()
        TaskIsland.shared.suspend(true)
        hotKey.unregister()
        shelf?.dismiss()
        memory.stop()
        thermal.stop()
        history.suspend(true)
        history.flush()
        snips.cancel()
        pins.closeAll()
        panel?.dismiss()
    }

    @objc private func showSettings() {
        memory.close()
        shelf?.dismiss()
        panel?.dismiss()
        settings.show()
    }
    @objc private func showFromMenu() { show() }

    private func pressed(_ action: HotKeyAction, reverse: Bool) {
        if WorkspaceStore.shared.recording {
            WorkspaceStore.shared.message = "此组合键已被占用，请换一组。"
            return
        }
        if settings.isRecording {
            let shortcut = preferences.shortcut(for: action)
            let flags = reverse ? shortcut.modifiers.union(.shift) : shortcut.modifiers
            if let recorded = Shortcut(keyCode: shortcut.keyCode, modifiers: flags) {
                settings.acceptRegistered(recorded)
            }
        } else if NSApp.modalWindow != nil {
            return
        } else if action == .pin {
            pastePin()
        } else if snips.isActive {
            return
        } else if action == .transfer {
            showTransfer()
        } else if action == .spaces {
            showSpaces()
        } else if action == .memory {
            memory.toggle()
        } else if action == .history {
            showHistory()
        } else if action == .snip {
            takeScreenshot()
        } else if let panel {
            panel.move(reverse ? -1 : 1)
        } else {
            show(fromShortcut: true, reverse: reverse)
        }
    }

    private func show(fromShortcut: Bool = false, reverse: Bool = false) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        shelf?.dismiss()
        memory.close()
        WindowFocus.cancel()
        toast?.orderOut(nil)
        panel?.dismiss()
        let label = hotKey.isRegistered(.overview) ? preferences.shortcut.label + "  切换" : "Tab  切换"
        previews.begin()
        let overview = Overview(preferences: preferences, screen: screen, triggerLabel: label, previews: previews)
        panel = overview
        overview.onSettings = { [weak self] in self?.showSettings() }
        overview.onDismiss = { [weak self] entry, close in
            guard let self else { return }
            self.panel = nil
            self.previews.end()
            guard let entry else { return }
            let done: (String?) -> Void = { [weak self] message in
                if let message { self?.notice(message, screen: screen) }
            }
            if close { WindowFocus.close(entry, askToQuit: self.preferences.askToQuitLastWindow, completion: done) }
            else { WindowFocus.activate(entry, completion: done) }
        }
        overview.present(reverse: reverse, fromShortcut: fromShortcut)
    }

    private func notice(_ message: String, screen: NSScreen) {
        toast?.orderOut(nil)
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.sizeToFit()
        label.setFrameOrigin(CGPoint(x: 18, y: 13))
        let rect = NSRect(x: screen.visibleFrame.midX - label.frame.width/2 - 18,
                          y: screen.visibleFrame.minY + 80, width: label.frame.width + 36, height: label.frame.height + 26)
        let note = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        note.isOpaque = false
        note.backgroundColor = .clear
        note.ignoresMouseEvents = true
        note.hidesOnDeactivate = false
        note.level = .popUpMenu
        note.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: rect.size))
        effect.material = .popover
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        effect.addSubview(label)
        note.contentView = effect
        toast = note
        note.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self, weak note] in
            if self?.toast === note { note?.orderOut(nil); self?.toast = nil }
        }
    }
}

extension WindowPeek: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    // 保留 Sparkle 的安装确认框。菜单栏应用的后台对话框可能被遮住，额外提醒用户。
    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        guard !state.userInitiated else { return }
        DispatchQueue.main.async {
            self.checkUpdates.badge = .updates(count: 1)
            if !NSApp.isActive, let screen = NSScreen.main {
                self.notice("「\(AppBrand.name)」有新版本，点菜单栏的“检查更新…”查看", screen: screen)
            }
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        DispatchQueue.main.async { self.checkUpdates.badge = nil }
    }
}
