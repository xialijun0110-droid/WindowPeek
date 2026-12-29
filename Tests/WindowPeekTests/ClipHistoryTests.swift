import AppKit
import Carbon
import CryptoKit
import Testing
@testable import WindowPeek

struct ClipHistoryTests {
    private func item(_ content: ClipContent, age: Double = 0, favorite: Bool = false) -> ClipEntry {
        ClipEntry(id: UUID(), date: Date(timeIntervalSince1970: 2000000 - age * 86400), sourceName: "Sample",
                  sourceBundle: "test.synthetic", content: content, favorite: favorite)
    }

    @Test func clipboardShortcutIsIndependent() throws {
        let name = "ShelfTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.shortcut(for: .history) == .defaultHistory)
        #expect(HotKeyAction.history.combinations(for: .defaultHistory).count == 1)
        let new = try #require(Shortcut(keyCode: UInt16(kVK_ANSI_H), modifiers: [.command, .shift]))
        prefs.setShortcut(new, for: .history)
        let copy = Preferences(defaults: defaults)
        #expect(copy.shortcut(for: .history) == new)
        #expect(copy.shortcut(for: .pin) == .defaultPin)
        #expect(copy.shortcut(for: .snip) == .defaultSnip)
        #expect(copy.shortcut(for: .overview) == .optionTab)
    }

    @Test func existingGlobalShortcutsKeepTheirNumbers() throws {
        let screenshot = try #require(Shortcut(keyCode: UInt16(kVK_ANSI_2), modifiers: .command))
        let overview = try #require(Shortcut(keyCode: UInt16(kVK_ANSI_1), modifiers: .option))
        #expect(ClipPolicy.reservedNumbers([screenshot, overview, .defaultPin, .defaultHistory]) == [2])
    }

    @Test func filterByNameTypeOrFile() {
        let text = item(.text("林夕记录", rtf: Data([7]), html: nil), favorite: true)
        let file = item(.files([URL(fileURLWithPath: "/test/演示文稿.pdf")]))
        #expect(text.matches(.favorites, query: "林夕"))
        #expect(text.matches(.text, query: "sample"))
        #expect(text.content.title == "富文本")
        #expect(!text.matches(.image, query: ""))
        #expect(file.matches(.files, query: "  PDF "))
        #expect(!file.matches(.favorites, query: ""))
        #expect(!file.matches(.all, query: "missing"))
        #expect(item(.image(Data())).matches(.image, query: ""))
    }

    @Test func deduplicatingPreservesIdentityAndStars() throws {
        let clip = item(.text("same", rtf: nil, html: nil), age: 9, favorite: true)
        let fresh = item(clip.content)
        let newer = item(.text("second", rtf: nil, html: nil))
        let list = try #require(ClipPolicy.inserting(fresh, into: [newer, clip]))
        #expect(list.map(\.id) == [clip.id, newer.id])
        #expect(list.first?.date == fresh.date)
        #expect(list.first?.favorite == true)
    }

    @Test func expiryAndFullCapacityProtectFavorites() {
        let old = item(.text("older", rtf: nil, html: nil), age: 9)
        let star = item(.text("star", rtf: nil, html: nil), age: 15, favorite: true)
        let now = item(.text("fresh", rtf: nil, html: nil))
        #expect(ClipPolicy.prune([now, old, star], days: 7, now: now.date) == [now, star])
        let all = (0..<ClipPolicy.limit).map { item(.text("\($0)", rtf: nil, html: nil), favorite: true) }
        #expect(ClipPolicy.inserting(now, into: all) == nil)
        let some = [old] + all.dropFirst()
        #expect(ClipPolicy.inserting(now, into: some) == [now] + all.dropFirst())
    }

    @Test func protectedSourcesAndUserExclusions() {
        for id in [nil, "", "com.apple.Passwords", "com.agilebits.onepassword7", "test.Excluded"] as [String?] {
            #expect(ClipPolicy.excluded(id, by: ["test.excluded"]))
        }
        #expect(!ClipPolicy.excluded("test.example", by: ["test.excluded"]))
    }

    @Test @MainActor func historyLifecycleOnPrivateBoard() async throws {
        let name = "ShelfTests." + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try #require(UserDefaults(suiteName: name))
        let key = SymmetricKey(size: .bits256)
        let board = NSPasteboard.withUniqueName()
        defer {
            defaults.removePersistentDomain(forName: name)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }
        let history = ClipHistory(defaults: defaults, vault: ClipVault(directory: folder, key: key), board: { board })
        func copy(_ value: String, from source: String = "test.synthetic", secure: Bool = false) {
            board.clearContents()
            board.setString(value, forType: .string)
            history.poll(sourceName: "Sample", bundle: source, secureInput: secure)
        }
        func load() async throws {
            history.setEnabled(true)
            for _ in 0..<150 where !history.loaded && history.error == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(history.loaded)
        }
        copy("before")
        history.start()
        #expect(!history.enabled && !FileManager.default.fileExists(atPath: folder.path))
        try await load()
        history.excluded = ["test.skip"]
        history.poll(sourceName: "Sample", bundle: "test.synthetic", secureInput: false)
        copy("excluded", from: "test.skip")
        copy("private", secure: true)
        history.setPaused(true)
        copy("while paused")
        history.setPaused(false)
        history.poll(sourceName: "Sample", bundle: "test.synthetic", secureInput: false)
        history.suspend(true)
        copy("locked")
        history.suspend(false)
        history.poll(sourceName: "Sample", bundle: "test.synthetic", secureInput: false)
        #expect(history.entries.isEmpty)
        copy("first")
        let original = try #require(history.entries.first)
        history.favorite(original.id)
        copy("second")
        #expect(history.entries.count == 2)
        #expect(history.restore(original))
        history.poll(sourceName: "Sample", bundle: "test.synthetic", secureInput: false)
        #expect(history.entries.first?.id != original.id)
        history.setEnabled(false)
        #expect(history.entries.isEmpty)
        try await load()
        #expect(history.entries.count == 2)
        #expect(history.entries.last?.favorite == true)
        let revision = board.changeCount
        history.clear()
        history.setEnabled(false)
        #expect(board.changeCount == revision)
        let saved = try ClipVault(directory: folder, key: key).load()
        #expect(saved.isEmpty)
    }

    @Test @MainActor func settingsSwitchDuringPendingClipboardSaves() async throws {
        let name = "ShelfSwitch." + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try #require(UserDefaults(suiteName: name))
        let key = SymmetricKey(size: .bits256)
        let board = NSPasteboard.withUniqueName()
        defer {
            defaults.removePersistentDomain(forName: name)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }
        let history = ClipHistory(defaults: defaults, vault: ClipVault(directory: folder, key: key), board: { board })
        func toggle(_ value: Bool) { history.setEnabled(value, waitForSave: false) }
        func copy(_ text: String) {
            board.clearContents()
            board.setString(text, forType: .string)
            history.poll(sourceName: "Sample", bundle: "test.synthetic", secureInput: false)
        }
        func waitForLoad(_ loaded: Bool) async throws {
            for _ in 0..<200 where history.loaded != loaded && history.error == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(history.loaded == loaded && history.error == nil)
        }
        toggle(true)
        toggle(false)
        toggle(true)
        try await waitForLoad(true)
        history.excluded = ["test.excluded"]
        history.days = 30
        copy("first")
        let first = try #require(history.entries.first)
        history.favorite(first.id)
        copy("second")
        // 在同一主线程回合中关开，保存回调还没有机会运行。
        toggle(false)
        #expect(!history.enabled && history.loaded)
        copy("ignored while off")
        toggle(true)
        history.poll(sourceName: "Sample", bundle: "test.synthetic", secureInput: false)
        #expect(history.entries.count == 2 && history.entries.last?.favorite == true)
        history.setPaused(true)
        toggle(false)
        try await waitForLoad(false)
        #expect(history.entries.isEmpty && !history.paused && !history.enabled)
        #expect(!defaults.bool(forKey: "clipEnabled"))
        toggle(true)
        try await waitForLoad(true)
        #expect(history.entries.count == 2 && history.entries.last?.id == first.id)
        #expect(history.entries.last?.favorite == true)
        #expect(history.excluded == ["test.excluded"] && history.days == 30)

        // 暂时移走测试目录，模拟保存失败。此时需保留内存记录、停止新采集并允许重试。
        let moved = folder.appendingPathExtension("moved")
        try FileManager.default.moveItem(at: folder, to: moved)
        defer { try? FileManager.default.removeItem(at: moved) }
        copy("third")
        toggle(false)
        for _ in 0..<200 where history.error == nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(history.error != nil && history.enabled && history.loaded)
        copy("ignored after failure")
        #expect(history.entries.count == 3)
        try FileManager.default.moveItem(at: moved, to: folder)
        toggle(false)
        for _ in 0..<200 where history.loaded { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!history.enabled && !history.loaded && history.error == nil)
        let saved = try ClipVault(directory: folder, key: key).load()
        #expect(saved.count == 3 && saved.last?.favorite == true)
    }

    @Test func temperatureStatisticsUseOnlyAvailableCPUZones() {
        let sample = ThermalReading(fans: [], sensors: [
            .init(name: "CPU A", celsius: 55, group: "CPU"),
            .init(name: "CPU B", celsius: 63, group: "CPU"),
            .init(name: "GPU", celsius: 72, group: "GPU")
        ])
        #expect(sample.average == 59)
        #expect(sample.peak == 63)
        let empty = ThermalReading(fans: [], sensors: [])
        #expect(!empty.available && empty.peak == nil && empty.average == nil)
    }
}
