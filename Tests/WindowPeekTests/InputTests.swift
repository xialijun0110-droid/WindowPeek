import AppKit
import Carbon
import Testing
@testable import WindowPeek

struct ShortcutTests {
    @Test func validatesModifiersAndPreservesSystemSwitcher() throws {
        let tab = UInt16(kVK_Tab)
        #expect(Shortcut(keyCode: tab, modifiers: []) == nil)
        #expect(Shortcut(keyCode: tab, modifiers: .shift) == nil)
        #expect(Shortcut(keyCode: tab, modifiers: .command) == nil)
        #expect(Shortcut(keyCode: tab, modifiers: [.shift, .command]) == nil)
        #expect(Shortcut(keyCode: 65535, modifiers: .control) == nil)
        #expect(Shortcut(keyCode: tab, modifiers: [.option, .capsLock]) == .optionTab)

        let shortcut = try #require(Shortcut(
            keyCode: UInt16(kVK_RightArrow), modifiers: [.control, .command, .function, .numericPad]
        ))
        #expect(shortcut.modifiers == [.control, .command])
        #expect(shortcut.label.contains("→"))
    }

    @Test func customSwitchUsesRecordedModifiers() throws {
        for keys: NSEvent.ModifierFlags in [.control, .option, .command, [.control, .option]] {
            let shortcut = try #require(Shortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: keys))
            #expect(shortcut.holdModifiers == keys)
            #expect(keys.union(.shift).isSuperset(of: shortcut.holdModifiers))
            #expect(!NSEvent.ModifierFlags.shift.isSuperset(of: shortcut.holdModifiers))
            let reverse = try #require(Shortcut(keyCode: shortcut.keyCode, modifiers: keys.union(.shift)))
            #expect(reverse.holdModifiers == shortcut.holdModifiers)
            #expect(reverse.label.contains("⇧"))
        }
    }

    @Test func validatesStoredShortcutsOnDecode() throws {
        let value = try #require(Shortcut(keyCode: UInt16(kVK_ANSI_A), modifiers: [.option, .shift]))
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(Shortcut.self, from: data) == value)
        let invalid = Data(#"{"keyCode":48,"modifiers":0}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Shortcut.self, from: invalid) }
    }

    @Test func preferencesRoundTripInAnIsolatedSuite() throws {
        let suite = "WindowPeekTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }

        let prefs = Preferences(defaults: store)
        #expect(prefs.shortcut == .optionTab)
        #expect(prefs.switchMode == .browse)
        #expect(prefs.thumbnailWidth == 248 && prefs.columns == 0)
        #expect(prefs.opacity == 0.55 && prefs.blur && prefs.includeOffscreen)
        #expect(prefs.excluded.isEmpty)

        prefs.shortcut = try #require(Shortcut(keyCode: UInt16(kVK_Space), modifiers: [.control, .option]))
        prefs.switchMode = .holdToSwitch
        prefs.thumbnailWidth = 288
        prefs.columns = 4
        prefs.opacity = 0.9
        prefs.blur = false
        prefs.includeOffscreen = false
        prefs.excluded = ["com.example.Test"]

        let loaded = Preferences(defaults: store)
        #expect(loaded.shortcut == prefs.shortcut)
        #expect(loaded.switchMode == .holdToSwitch)
        #expect(loaded.thumbnailWidth == 288 && loaded.columns == 4)
        #expect(loaded.opacity == 0.9 && !loaded.blur && !loaded.includeOffscreen)
        #expect(loaded.excluded == prefs.excluded)

        store.set(Data([0]), forKey: "shortcut")
        store.set(-1, forKey: "columns")
        store.set(1.5, forKey: "opacity")
        store.set(-10, forKey: "thumbnailWidth")
        let repaired = Preferences(defaults: store)
        #expect(repaired.shortcut == .optionTab)
        #expect(repaired.columns == 0 && repaired.opacity == 1 && repaired.thumbnailWidth == 168)
    }

    @Test func switchModePreservesPreviousPreferenceUntilExplicitlyChanged() throws {
        let suite = "WindowPeekTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(false, forKey: "holdToSwitch")
        #expect(Preferences(defaults: defaults).switchMode == .browse)
        defaults.set(true, forKey: "holdToSwitch")
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.switchMode == .holdToSwitch)
        prefs.switchMode = .holdToBrowse
        #expect(Preferences(defaults: defaults).switchMode == .holdToBrowse)
        prefs.switchMode = .browse
        #expect(Preferences(defaults: defaults).switchMode == .browse)
    }
}

struct WindowFocusTests {
    private let frame = CGRect(x: -820, y: 60, width: 800, height: 640)

    @Test func lookupHandlesOffscreenOrRecentlyMinimizedWindowsWithoutChangingTarget() {
        let entry = WindowEntry(id: 42, pid: 53, appName: "测试", title: "文档", frame: frame, onScreen: true)
        let hidden = WindowEntry(id: 42, pid: 53, appName: "测试", title: "文档", frame: frame, onScreen: false)
        let id = kCGWindowNumber as String
        let owner = kCGWindowOwnerPID as String
        let exact: [String: Any] = [id: entry.id, owner: entry.pid]
        let other: [[String: Any]] = [[id: entry.id, owner: pid_t(9)], [id: CGWindowID(8), owner: entry.pid]]

        for target in [entry, hidden] {
            var queries: [CGWindowListOption] = []
            let row = WindowFocus.windowInfo(target) { option, window in
                queries.append(option)
                #expect(window == (option == .optionAll ? kCGNullWindowID : entry.id))
                return option == .optionAll ? other + [exact] : []
            }
            #expect(row?[id] as? CGWindowID == entry.id)
            #expect(row?[owner] as? pid_t == entry.pid)
            #expect(queries == (target.onScreen ? [.optionIncludingWindow, .optionAll] : [.optionAll]))
            let missing = WindowFocus.windowInfo(target) { _, _ in other }
            #expect(missing == nil)
        }
        let visible = WindowFocus.windowInfo(entry) { option, _ in
            #expect(option == .optionIncludingWindow)
            return [exact]
        }
        #expect(visible != nil)
    }

    @Test func distinguishesWindowsWithMatchingTitles() {
        let other = frame.offsetBy(dx: 900, dy: 0)
        let candidates: [(title: String, frame: CGRect?)] = [
            ("项目", other), ("项目", frame.offsetBy(dx: 1, dy: -1)), ("说明", frame)
        ]
        #expect(WindowFocus.match(title: "项目", frame: frame, candidates: candidates) == 1)
        #expect(WindowFocus.closeMatch(title: "项目", frame: frame, candidates: candidates) == 1)
    }

    @Test func identicalWindowsRemainAmbiguous() {
        let pair: [(title: String, frame: CGRect?)] = [("草稿", frame), ("草稿", frame)]
        #expect(WindowFocus.match(title: "草稿", frame: frame, candidates: pair) == nil)
        #expect(WindowFocus.closeMatch(title: "草稿", frame: frame, candidates: pair) == nil)
        #expect(WindowFocus.match(title: "", frame: frame, candidates: pair) == nil)
    }

    @Test func closingRequiresBothTitleAndPosition() {
        let moved: [(title: String, frame: CGRect?)] = [("草稿", frame.offsetBy(dx: 24, dy: 0))]
        #expect(WindowFocus.match(title: "草稿", frame: frame, candidates: moved) == 0)
        #expect(WindowFocus.closeMatch(title: "草稿", frame: frame, candidates: moved) == nil)
        #expect(WindowFocus.closeMatch(title: "", frame: frame, candidates: [("", frame)]) == nil)
        #expect(WindowFocus.closeMatch(title: "草稿", frame: frame, candidates: [("已改名", frame)]) == nil)
        #expect(WindowFocus.closeMatch(title: "草稿", frame: frame, candidates: [("草稿", nil)]) == nil)
        let incomplete: [(title: String, frame: CGRect?)] = [("草稿", frame), ("草稿", nil)]
        #expect(WindowFocus.closeMatch(title: "草稿", frame: frame, candidates: incomplete) == nil)
    }
}
