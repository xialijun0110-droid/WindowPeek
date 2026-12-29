import Carbon
import Testing
import Foundation
@testable import WindowPeek

struct MemoryActivityTests {
    private let gb = MemoryFormat.gib

    private func group(_ pid: Int32, bytes: UInt64, started: UInt64 = 1, cpu: Double? = nil) -> MemoryGroup {
        let root = MemoryProcess(pid: pid, started: started, name: "Example", bytes: bytes, cpu: cpu)
        let helper = MemoryProcess(pid: pid + 100, started: started + 1, name: "Preview \(pid)", bytes: 0, cpu: nil)
        return MemoryGroup(root: root, bundleID: "test.\(pid)", path: nil, name: "示例 \(pid)",
                           isBackground: pid == 3, processes: [root, helper])
    }

    private func snapshot(_ groups: [MemoryGroup], _ seconds: Int) -> MemorySnapshot {
        MemorySnapshot(date: Date(timeIntervalSince1970: Double(seconds)), total: 16 * gb, used: 9 * gb,
                       compressed: gb, swap: nil, pressure: .normal, groups: groups)
    }

    @Test func reminderRequiresContinuousSamplesAndRespectsRelaunch() {
        var activity = MemoryActivity()
        func add(_ second: Int, size: UInt64 = 5, started: UInt64 = 1) -> String? {
            activity.record(snapshot([group(2, bytes: size * gb, started: started)], second),
                            frontmost: nil, threshold: 5 * gb, remindAfter: 60)
        }
        for time in [0, 30, 40] { #expect(add(time) == nil) }
        #expect(add(50, size: 4) == nil)
        for time in [60, 90] { #expect(add(time) == nil) }
        for time in [100, 130] { #expect(add(time, started: 12) == nil) }
        #expect(add(160, started: 12) != nil)
        for time in stride(from: 170, through: 800, by: 10) { #expect(add(time, started: 12) == nil) }
        #expect(add(1000) == nil)
        #expect(add(1030) == nil)
        activity.resetReminders()
        #expect(add(1060) == nil)
        #expect(add(1090) == nil)
        #expect(add(1120) != nil)
    }

    @Test func growthIsBoundedAndRequiresMultipleRises() {
        var activity = MemoryActivity()
        let root = group(2, bytes: gb)
        for second in stride(from: 0, through: 900, by: 10) {
            let row = group(2, bytes: gb + UInt64(second) * 2_097_152)
            let value = activity.record(snapshot([row], second), frontmost: nil, threshold: gb, remindAfter: nil)
            #expect(value == nil)
        }
        #expect(activity.growing(root.id))
        #expect(activity.system.count <= 61 && activity.points(root.id).count <= 61)
        _ = activity.record(snapshot([root], 910), frontmost: nil, threshold: gb, remindAfter: nil)
        #expect(!activity.growing(root.id))
        _ = activity.record(snapshot([], 920), frontmost: nil, threshold: gb, remindAfter: nil)
        #expect(activity.points(root.id).isEmpty)
    }

    @Test func filtersIncludeChildPIDsAndNeverSuggestProtectedOrRecentlyActiveApps() {
        let groups = [group(2, bytes: 2 * gb, cpu: 99), group(3, bytes: 4 * gb), group(4, bytes: 7 * gb, cpu: 3)]
        var activity = MemoryActivity()
        for second in stride(from: 0, through: 300, by: 10) {
            _ = activity.record(snapshot(groups, second), frontmost: nil, threshold: gb, remindAfter: nil)
        }
        func ids(_ scope: MemoryScope = .all, text: String = "", order: MemoryOrder = .memory) -> [Int32] {
            MemoryQuery(text: text, scope: scope, order: order).results(
                snapshot(groups, 300), threshold: 5 * gb, protected: ["test.4"], activity: activity
            ).map { $0.root.pid }
        }
        #expect(ids() == [4, 3, 2])
        #expect(ids(order: .cpu) == [2, 4, 3])
        #expect(ids(text: "102") == [2])
        #expect(ids(text: " preview 3 ") == [3])
        #expect(ids(.large) == [4])
        #expect(ids(.protected) == [4])
        #expect(ids(.background) == [3])
        #expect(ids(.suggested) == [2])
        activity.activated(groups[0].id, at: Date(timeIntervalSince1970: 297))
        #expect(ids(.suggested).isEmpty)
    }

    @Test func snapshotPreservesTotalsAndStableOrderingAcrossFilterChanges() {
        let main = group(8, bytes: 2 * gb, cpu: 25)
        let child = MemoryProcess(pid: 28, started: 2, name: "Worker", bytes: gb, cpu: 75)
        let combined = MemoryGroup(root: main.root, bundleID: main.bundleID, path: nil, name: main.name,
                                   isBackground: false, processes: main.processes + [child])
        #expect(combined.bytes == 3 * gb && combined.cpu == 100)
        let unknown = group(12, bytes: 7 * gb)
        #expect(unknown.cpu == nil)
        let data = snapshot([unknown, combined, group(6, bytes: 3 * gb, cpu: 100),
                             group(5, bytes: gb, cpu: 100), group(11, bytes: 5 * gb, cpu: 0)], 0)
        func results(_ query: MemoryQuery) -> [Int32] {
            query.results(data, threshold: 3 * gb, protected: [], activity: MemoryActivity()).map { $0.root.pid }
        }
        #expect(results(MemoryQuery()) == [12, 11, 6, 8, 5])
        #expect(results(MemoryQuery(order: .cpu)) == [6, 8, 5, 11, 12])
        #expect(results(MemoryQuery(scope: .large, order: .cpu)) == [6, 8, 11, 12])
        #expect(results(MemoryQuery(text: "28", order: .cpu)) == [8])
        #expect(results(MemoryQuery(text: "028")).isEmpty)
        #expect(results(MemoryQuery(text: "  ")) == [12, 11, 6, 8, 5])
    }

    @Test @MainActor func optionsAndHotkeyPersistSeparately() throws {
        let suite = "LinxiMemoryTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let options = MemoryOptions(defaults: defaults)
        #expect(options.status && options.overview && !options.alerts)
        options.toggleProtection("test.protected")
        options.status = false
        options.overview = false
        let again = MemoryOptions(defaults: defaults)
        #expect(!again.active && again.protected == ["test.protected"])
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.shortcut(for: .memory) == .defaultMemory)
        let key = try #require(Shortcut(keyCode: UInt16(kVK_ANSI_M), modifiers: [.control, .shift]))
        preferences.setShortcut(key, for: .memory)
        let restored = Preferences(defaults: defaults)
        #expect(restored.shortcut(for: .memory) == key)
        #expect(restored.shortcut(for: .history) == .defaultHistory)
    }
}
