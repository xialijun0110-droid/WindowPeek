import Foundation
import Combine

enum NetworkFormat {
    // 网速按每秒字节显示，面板和菜单栏共用进位和舍入规则。
    static func speed(_ bytes: Double?) -> String {
        guard var rate = bytes, rate.isFinite, rate >= 0 else { return "—" }
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
        var index = 0
        while rate >= 999.5, index < units.count - 1 {
            rate /= 1000
            index += 1
        }
        let decimals = index == 0 || rate >= 99.95 ? 0 : (rate >= 9.995 ? 1 : 2)
        return String(format: "%.*f %@", decimals, rate, units[index])
    }
}

struct NetworkHistory {
    private(set) var latest: NetworkReading?
    private(set) var points: [NetworkReading] = []
    private(set) var failed = false

    mutating func record(_ reading: NetworkReading?) {
        let previous = latest
        latest = reading
        failed = reading == nil
        guard let reading, reading.download != nil, reading.upload != nil else {
            points.removeAll(keepingCapacity: true)
            return
        }
        if previous?.connection != reading.connection || previous?.address != reading.address {
            points.removeAll(keepingCapacity: true)
        }
        points.append(reading)
        if points.count > 60 { points.removeFirst(points.count - 60) }
    }
}

/// 只有网络卡片订阅每秒读数，不让进程列表随网速变化重新筛选或排序。
@MainActor final class MemoryNetworkFeed: ObservableObject {
    @Published private(set) var history = NetworkHistory()
    var onChange: (() -> Void)?
    private var timer: Timer?
    private let queue = DispatchQueue(label: "Linxi.NetworkRate", qos: .utility)
    private var worker: Worker?
    private var pending = false

    // 读数基线属于当前采样会话。锁屏或关停时丢弃它，旧回调也不能覆盖新读数。
    private final class Worker: @unchecked Sendable {
        var reader = MemoryNetworkReader()
    }

    func setActive(_ active: Bool) {
        guard active != (worker != nil) else { return }
        if !active {
            timer?.invalidate()
            timer = nil
            worker = nil
            pending = false
            history = NetworkHistory()
            onChange?()
            return
        }
        worker = Worker()
        refresh()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refresh() {
        guard let worker, !pending else { return }
        pending = true
        queue.async { [weak self] in
            let reading = worker.reader.sample()
            DispatchQueue.main.async {
                guard let self, self.worker === worker else { return }
                self.pending = false
                self.history.record(reading)
                self.onChange?()
            }
        }
    }
}
