import Foundation

enum MemoryFormat {
    static let gib: UInt64 = 1 << 30

    static func bytes(_ value: UInt64) -> String {
        if value >= gib {
            return String(format: "%.2f GB", Double(value) / Double(gib))
        }
        if value == 0 { return "0 MB" }
        return value < 1 << 20 ? "<1 MB" : String(format: "%.0f MB", Double(value) / 1_048_576)
    }

    static func cpu(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        return String(format: value >= 100 ? "%.0f%%" : "%.1f%%", value)
    }
}

struct MemoryPoint: Identifiable {
    let date: Date
    let bytes: UInt64
    var id: Date { date }
}

// 只保存最近十分钟的采样。进程重启、休眠或采样中断都不能沿用上次计时。
struct MemoryActivity {
    private struct Track {
        var points: [MemoryPoint] = []
        var aboveSince: Date?
        var lastActive: Date
        var growing = false
        var notified = false

        mutating func add(_ bytes: UInt64, at date: Date, threshold: UInt64) {
            if bytes >= threshold {
                aboveSince = aboveSince ?? date
            } else {
                aboveSince = nil
                notified = false
            }
            // 每 10 秒最多保留一个点。增长提示需跨越 5 分钟、多个时间段连续上升。
            if let last = points.last, date.timeIntervalSince(last.date) < 10 { return }
            points.removeAll { date.timeIntervalSince($0.date) > 600 }
            points.append(MemoryPoint(date: date, bytes: bytes))
            growing = false
            guard bytes >= MemoryFormat.gib, let first = points.first,
                  date.timeIntervalSince(first.date) >= 300 else { return }
            var previous = bytes
            for age in [60, 120, 180, 240, 300] {
                guard let prior = points.last(where: { date.timeIntervalSince($0.date) >= Double(age) }),
                      previous > prior.bytes else { return }
                previous = prior.bytes
            }
            growing = bytes - previous >= 512 * 1_048_576
        }
    }

    private var tracks: [String: Track] = [:]
    private var lastDate: Date?
    private var lastNotice: Date?
    private(set) var system: [MemoryPoint] = []

    func points(_ id: String) -> [MemoryPoint] { tracks[id]?.points ?? [] }
    func growing(_ id: String) -> Bool { tracks[id]?.growing == true }

    mutating func resetReminders() {
        for id in tracks.keys {
            tracks[id]?.aboveSince = nil
            tracks[id]?.notified = false
        }
    }

    mutating func activated(_ id: String, at date: Date) {
        tracks[id]?.lastActive = date
    }

    func isIdle(_ id: String, at date: Date) -> Bool {
        guard let last = tracks[id]?.lastActive else { return false }
        return date.timeIntervalSince(last) >= 300
    }

    mutating func record(_ data: MemorySnapshot, frontmost: Int32?, threshold: UInt64,
                         remindAfter: TimeInterval?) -> String? {
        let date = data.date
        if let lastDate, !(0...35).contains(date.timeIntervalSince(lastDate)) {
            self = MemoryActivity()
        }
        lastDate = date
        system.removeAll { date.timeIntervalSince($0.date) > 600 }
        if system.last.map({ date.timeIntervalSince($0.date) >= 3 }) ?? true {
            system.append(.init(date: date, bytes: data.used))
        }
        var next = [String: Track]()
        next.reserveCapacity(data.groups.count)
        var largest: MemoryGroup?
        for group in data.groups {
            let id = group.id
            var track = tracks.removeValue(forKey: id) ?? Track(lastActive: date)
            if frontmost == group.root.pid { track.lastActive = date }
            track.add(group.bytes, at: date, threshold: threshold)
            if let delay = remindAfter, group.bundleID != nil, !track.notified,
               let since = track.aboveSince, date.timeIntervalSince(since) >= delay,
               group.bytes > (largest?.bytes ?? 0) { largest = group }
            next[id] = track
        }
        tracks = next
        guard let group = largest, date.timeIntervalSince(lastNotice ?? .distantPast) >= 600 else { return nil }
        tracks[group.id]?.notified = true
        lastNotice = date
        return "\(group.name) 持续占用 \(MemoryFormat.bytes(group.bytes))，可在「系统监控」查看"
    }
}

enum MemoryScope: String, CaseIterable {
    case all = "全部", large = "高占用", background = "后台", protected = "已保护", suggested = "建议"
}

enum MemoryOrder { case memory, cpu }

struct MemoryQuery: Hashable {
    var text = ""
    var scope = MemoryScope.all
    var order = MemoryOrder.memory

    func results(_ snapshot: MemorySnapshot, threshold: UInt64, protected: Set<String>,
                 activity: MemoryActivity) -> [MemoryGroup] {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = order == .memory ? snapshot.groups : snapshot.groupsByCPU
        if scope == .all && term.isEmpty { return groups }
        let pid = Int32(term).flatMap { String($0) == term ? $0 : nil }
        return groups.filter { group in
            switch scope {
            case .all: break
            case .large: guard group.bytes >= threshold else { return false }
            case .background: guard group.isBackground else { return false }
            case .protected: guard let id = group.bundleID, protected.contains(id) else { return false }
            case .suggested:
                guard let id = group.bundleID, !protected.contains(id), !group.isBackground, group.bytes >= MemoryFormat.gib,
                      activity.isIdle(group.id, at: snapshot.date) else { return false }
            }
            return term.isEmpty || group.name.localizedStandardContains(term) ||
                group.processes.contains { $0.pid == pid || $0.name.localizedStandardContains(term) }
        }
    }
}
