import AppKit
import Sparkle

@main
@MainActor
final class WindowPeek: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let preferences = Preferences()
    private lazy var previews = PreviewLoader(preferences: preferences)
    private let hotKey = GlobalHotKey()
    private var statusItem: NSStatusItem!
    private let browse = NSMenuItem()
    private let checkUpdates = NSMenuItem()
    private lazy var updateDriver = UpdateDriver(hostBundle: .main, delegate: self)
    private lazy var updater = SPUUpdater(
        hostBundle: .main, applicationBundle: .main, userDriver: updateDriver, delegate: updateDriver
    )
    private var registered = false
    private var panel: Overview?
    private var toast: NSPanel?
    private lazy var settings = SettingsController(
        preferences: preferences,
        updater: updater,
        changeShortcut: { [weak self] value in self?.changeShortcut(value) },
        preview: { [weak self] in self?.show() }
    )

    static func main() {
        let app = NSApplication.shared
        let delegate = WindowPeek()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        previews.onSuspend = { [weak self] in self?.panel?.dismiss() }
        previews.start()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: "WindowPeek")
            ?? NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "WindowPeek")
        image?.isTemplate = true
        statusItem.button?.image = image
        let menu = NSMenu()
        browse.target = self
        browse.action = #selector(showFromMenu)
        menu.addItem(browse)
        menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
        checkUpdates.title = "检查更新…"
        checkUpdates.target = self
        checkUpdates.action = #selector(checkForUpdates)
        updateDriver.retryStatus = { [weak self] attempt in
            self?.checkUpdates.title = attempt.map { "取消更新重试（\($0)/\(UpdateRoute.retryDelays.count)）" } ?? "检查更新…"
            if let attempt, let screen = NSScreen.main {
                self?.notice("连接中断，正在切换 GitHub 下载地址（\(attempt)/\(UpdateRoute.retryDelays.count)）", screen: screen)
            }
        }
        do {
            try updater.start()
        } catch {
            checkUpdates.title = "更新服务不可用"
            checkUpdates.toolTip = error.localizedDescription
        }
        menu.addItem(checkUpdates)
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 WindowPeek", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        hotKey.onPress = { [weak self] reverse in self?.pressed(reverse: reverse) }
        registered = hotKey.register(preferences.shortcut) == noErr
        updateMenu()
        if !registered {
            settings.show(shortcutError: "快捷键或其反向组合已被占用，请重新录入。")
        } else if !UserDefaults.standard.bool(forKey: "welcomed") {
            settings.show()
            UserDefaults.standard.set(true, forKey: "welcomed")
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem !== checkUpdates || updateDriver.isWaitingForManualRetry || updater.canCheckForUpdates
    }

    @objc private func checkForUpdates() {
        if updateDriver.isWaitingForManualRetry {
            updateDriver.cancelRetry()
            return
        }
        updater.checkForUpdates()
    }

    private func updateMenu() {
        let label = registered ? preferences.shortcut.label : "快捷键未启用"
        browse.title = "查看窗口     " + label
        statusItem.button?.toolTip = "WindowPeek · " + label
    }

    private func changeShortcut(_ value: Shortcut) -> String? {
        guard hotKey.register(value) == noErr else { return "该组合或它的反向快捷键不可用，请换一组。" }
        registered = true
        preferences.shortcut = value
        updateMenu()
        return nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        updateDriver.cancelRetry()
        hotKey.unregister()
        panel?.dismiss()
    }

    @objc private func showSettings() {
        panel?.dismiss()
        settings.show()
    }
    @objc private func showFromMenu() { show() }

    private func pressed(reverse: Bool) {
        if settings.isRecording {
            let shortcut = preferences.shortcut
            let flags = reverse ? shortcut.modifiers.union(.shift) : shortcut.modifiers
            if let recorded = Shortcut(keyCode: shortcut.keyCode, modifiers: flags) {
                settings.acceptRegistered(recorded)
            }
        } else if let panel {
            panel.move(reverse ? -1 : 1)
        } else {
            show(fromShortcut: true, reverse: reverse)
        }
    }

    private func show(fromShortcut: Bool = false, reverse: Bool = false) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        WindowFocus.cancel()
        toast?.orderOut(nil)
        panel?.dismiss()
        let label = registered ? preferences.shortcut.label + "  切换" : "Tab  切换"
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
            if close { WindowFocus.close(entry, completion: done) }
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
                self.notice("WindowPeek 有新版本，点菜单栏的“检查更新…”查看", screen: screen)
            }
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        DispatchQueue.main.async { self.checkUpdates.badge = nil }
    }
}
