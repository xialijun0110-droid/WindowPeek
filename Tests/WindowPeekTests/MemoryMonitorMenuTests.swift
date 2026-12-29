import Foundation
import Testing
@testable import WindowPeek

struct MemoryMonitorMenuTests {
    private func snapshot(total: UInt64, used: UInt64) -> MemorySnapshot {
        MemorySnapshot(date: Date(), total: total, used: used, compressed: 1, swap: 24,
                       pressure: .normal, groups: [])
    }

    @Test func availableUsesPhysicalTotalOnly() {
        let sample = snapshot(total: 32, used: 24)
        #expect(sample.available == 8)
        #expect(sample.usagePercent == "75%")
        #expect(snapshot(total: 32, used: 33).available == 0)
        #expect(snapshot(total: 0, used: 0).usagePercent == "—")
    }

    @Test func speedsAndInvalidReadings() {
        #expect(NetworkFormat.speed(nil) == "—")
        #expect(NetworkFormat.speed(.infinity) == "—")
        #expect(NetworkFormat.speed(-10) == "—")
        #expect(NetworkFormat.speed(0) == "0 B/s")
        #expect(NetworkFormat.speed(512) == "512 B/s")
        #expect(NetworkFormat.speed(999_600) == "1.00 MB/s")
        #expect(NetworkFormat.speed(12_500_000) == "12.5 MB/s")
    }

    @Test func separateSessionsAndLimitHistory() {
        var history = NetworkHistory()
        for i in 1...70 {
            history.record(NetworkReading(download: Double(i), upload: 0, connection: "Wi-Fi", address: "192.0.2.5"))
        }
        #expect(history.points.count == 60)
        #expect(history.points.first?.download == 11)
        history.record(NetworkReading(download: 0, upload: 1, connection: "Wi-Fi", address: "192.0.2.6"))
        #expect(history.points.count == 1)
        history.record(NetworkReading(download: nil, upload: nil, connection: "未连接", address: nil))
        #expect(history.points.isEmpty && !history.failed)
        history.record(nil)
        #expect(history.failed && history.latest == nil)
    }

    @Test func menuLabelsRespectVisibility() {
        var history = NetworkHistory()
        history.record(NetworkReading(download: 1_000_000, upload: 102, connection: "Wi-Fi", address: "192.0.2.1"))
        let sample = snapshot(total: 32 * MemoryFormat.gib, used: 24 * MemoryFormat.gib)
        for style in MonitorMenuStyle.allCases {
            for display in MonitorMemoryStyle.allCases {
                let label = MonitorMenuLabel(style: style, display: display, data: sample,
                                             network: history, memoryFailed: false)
                #expect(label.rates.isEmpty == (style == .memory))
                #expect(label.memory.isEmpty == (style == .rates))
                #expect(label.description.contains("1.00 MB/s") == (style != .memory))
                #expect(label.description.contains("8.00 GB") == (style != .rates))
                #expect(!label.description.contains("192.0.2.1"))
            }
        }
    }

    @Test func disabledMenuPreviewKeepsColumnsWithoutShowingBackgroundSamples() {
        var history = NetworkHistory()
        history.record(NetworkReading(download: 1_000_000, upload: 102, connection: "Wi-Fi", address: nil))
        let sample = snapshot(total: 32 * MemoryFormat.gib, used: 24 * MemoryFormat.gib)
        for style in MonitorMenuStyle.allCases {
            for display in MonitorMemoryStyle.allCases {
                let live = MonitorMenuLabel(style: style, display: display, data: sample,
                                            network: history, memoryFailed: false)
                let off = MonitorMenuLabel(style: style, display: display, data: sample,
                                           network: history, memoryFailed: false, enabled: false)
                let empty = MonitorMenuLabel(style: style, display: display, data: nil,
                                             network: NetworkHistory(), memoryFailed: true, enabled: false)
                #expect(off == empty)
                #expect(off.rates.count == live.rates.count)
                #expect(off.memory.count == live.memory.count)
                #expect((off.rates + off.memory).allSatisfy { $0.contains("—") })
                #expect(off.description == "菜单栏显示已关闭")
            }
        }
    }

    @Test @MainActor func menuAndReminderSwitchesKeepIndependentSettings() throws {
        let suite = "SystemMonitor.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = MemoryOptions(defaults: defaults)
        settings.menuStyle = .rates
        settings.memoryStyle = .capacity
        settings.alerts = true
        settings.gigabytes = 7
        settings.minutes = 10
        settings.status = false
        #expect(!settings.showsNetwork && settings.overview && settings.alerts)
        settings.alerts = false
        #expect(settings.active && settings.threshold == 7 * MemoryFormat.gib)
        settings.overview = false
        #expect(!settings.active)
        let restored = MemoryOptions(defaults: defaults)
        #expect(!restored.status && !restored.alerts && !restored.overview)
        #expect(restored.menuStyle == .rates && restored.memoryStyle == .capacity)
        #expect(restored.minutes == 10 && restored.gigabytes == 7)
        restored.status = true
        #expect(restored.showsNetwork && !restored.active)
        restored.alerts = true
        #expect(restored.active && restored.minutes == 10)
    }

    @Test @MainActor func menuDefaultsAndSamplingPreferences() throws {
        let suite = "SystemMonitor.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = MemoryOptions(defaults: defaults)
        #expect(settings.showsNetwork && settings.active)
        settings.overview = false
        settings.menuStyle = .rates
        #expect(settings.showsNetwork && !settings.active)
        settings.menuStyle = .memory
        settings.memoryStyle = .available
        let restored = MemoryOptions(defaults: defaults)
        #expect(!restored.showsNetwork && restored.active && restored.memoryStyle == .available)
        restored.status = false
        #expect(!restored.showsNetwork && !restored.active)
    }
}
