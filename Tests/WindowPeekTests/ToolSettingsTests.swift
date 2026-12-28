import AppKit
import Carbon
import Testing
@testable import WindowPeek

struct ToolSettingsTests {
    @Test func migrationPreservesWindowShortcutAndKeepsNewToolsIndependent() throws {
        let suite = "LinxiTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = try #require(Shortcut(keyCode: UInt16(kVK_ANSI_1), modifiers: .option))
        defaults.set(try JSONEncoder().encode(original), forKey: "shortcut")
        defaults.set(SwitchMode.holdToBrowse.rawValue, forKey: "switchMode")

        let prefs = Preferences(defaults: defaults)
        #expect(prefs.shortcut(for: .overview) == original)
        #expect(prefs.shortcut(for: .snip) == .defaultSnip)
        #expect(prefs.shortcut(for: .pin) == .defaultPin)
        #expect(prefs.askToQuitLastWindow)

        let snip = try #require(Shortcut(keyCode: UInt16(kVK_ANSI_S), modifiers: [.control, .option]))
        let pin = try #require(Shortcut(keyCode: UInt16(kVK_ANSI_P), modifiers: [.control, .option]))
        prefs.setShortcut(snip, for: .snip)
        prefs.setShortcut(pin, for: .pin)
        prefs.askToQuitLastWindow = false

        let loaded = Preferences(defaults: defaults)
        #expect(loaded.shortcut == original)
        #expect(loaded.switchMode == .holdToBrowse)
        #expect(loaded.shortcut(for: .snip) == snip)
        #expect(loaded.shortcut(for: .pin) == pin)
        #expect(!loaded.askToQuitLastWindow)

        // 截图配置单独损坏时，其他操作的自定义键应继续生效。
        defaults.set(Data([0]), forKey: "snipShortcut")
        let repaired = Preferences(defaults: defaults)
        #expect(repaired.shortcut(for: .snip) == .defaultSnip)
        #expect(repaired.shortcut(for: .pin) == pin)
        repaired.setShortcut(.optionTab, for: .overview)
        #expect(Preferences(defaults: defaults).shortcut == .optionTab)
    }
}
