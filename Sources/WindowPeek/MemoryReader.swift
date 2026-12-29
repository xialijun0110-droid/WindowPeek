import AppKit

struct MemoryProcess: Identifiable, Equatable, Sendable {
    let pid: Int32
    let started: UInt64
    let name: String
    let bytes: UInt64
    let cpu: Double?
    var id: Int32 { pid }
}

struct MemoryGroup: Identifiable, Equatable, Sendable {
    let root: MemoryProcess
    let bundleID: String?
    let path: String?
    let name: String
    let isBackground: Bool
    let processes: [MemoryProcess]
    let id: String
    let bytes: UInt64
    let cpu: Double?

    init(root: MemoryProcess, bundleID: String?, path: String?, name: String, isBackground: Bool,
         processes: [MemoryProcess]) {
        self.root = root
        self.bundleID = bundleID
        self.path = path
        self.name = name
        self.isBackground = isBackground
        self.processes = processes
        id = "\(root.pid):\(root.started)"

        // 同一次采样的进程列表不会变。只在分组时汇总，避免每次排序、切页、绘制重复遍历子进程。
        var total: UInt64 = 0
        var usage: Double?
        for process in processes {
            total += process.bytes
            if let value = process.cpu { usage = (usage ?? 0) + value }
        }
        bytes = total
        cpu = usage
    }

    static func memoryOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        lhs.bytes == rhs.bytes ? lhs.root.pid < rhs.root.pid : lhs.bytes > rhs.bytes
    }
}

enum MemoryPressure: Equatable, Sendable { case normal, warning, critical, unknown }

struct MemorySnapshot: Equatable, Sendable {
    let date: Date
    let total: UInt64
    let used: UInt64
    let compressed: UInt64
    let swap: UInt64?
    let pressure: MemoryPressure
    let groups: [MemoryGroup]
    let groupsByCPU: [MemoryGroup]

    init(date: Date, total: UInt64, used: UInt64, compressed: UInt64, swap: UInt64?,
         pressure: MemoryPressure, groups: [MemoryGroup]) {
        self.date = date
        self.total = total
        self.used = used
        self.compressed = compressed
        self.swap = swap
        self.pressure = pressure
        // 实机采样已按内存排序。两种顺序都在后台准备，主线程切换分类时只需筛选。
        let needsSort = groups.indices.dropFirst().contains { MemoryGroup.memoryOrder(groups[$0], groups[$0 - 1]) }
        self.groups = needsSort ? groups.sorted(by: MemoryGroup.memoryOrder) : groups
        groupsByCPU = self.groups.sorted { lhs, rhs in
            if lhs.cpu != rhs.cpu { return (lhs.cpu ?? -1) > (rhs.cpu ?? -1) }
            return MemoryGroup.memoryOrder(lhs, rhs)
        }
    }
}

// 由后台串行队列独占。只采集占用、进程身份和应用归属，不读取命令行和窗口内容。
final class MemoryReader {
    struct Counter {
        let started: UInt64
        let time: UInt64
        let ticks: UInt64

        func percent(since previous: Counter?) -> Double? {
            guard let previous, previous.started == started,
                  time > previous.time, ticks >= previous.ticks else { return nil }
            // 两者都以 mach_absolute_time 为单位，100% 代表一个逻辑核心。
            return Double(ticks - previous.ticks) * 100 / Double(time - previous.time)
        }
    }

    struct Application {
        let name: String
        let path: String
        let bundleID: String?
        let regular: Bool
        let hidden: Bool
    }

    struct Row {
        let process: MemoryProcess
        let parent: Int32
        let executable: String
        let app: Application?
    }

    private var previous: [Int32: Counter] = [:]

    func sample() -> MemorySnapshot? {
        guard let stats = Self.statistics(), let pids = Self.processIDs() else {
            previous.removeAll()
            return nil
        }
        let apps = Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) },
                              uniquingKeysWith: { first, _ in first })
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var next = [Int32: Counter]()
        var rows = [Row]()
        for pid in pids where pid > 1 {
            guard let usage = Self.usage(pid) else { continue }
            let counter = Counter(started: usage.ri_proc_start_abstime, time: mach_absolute_time(),
                                  ticks: usage.ri_user_time + usage.ri_system_time)
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size,
                  info.pbsi_pid == pid, info.pbsi_uid == geteuid() || info.pbsi_uid == 0 else { continue }
            let path = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
            let name: String
            if path.isEmpty {
                guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
                name = String(cString: buffer)
            } else {
                name = (path as NSString).lastPathComponent
            }
            var app: Application?
            if let running = apps[pid], !running.isTerminated, let url = running.bundleURL,
               url.pathExtension == "app", path.hasPrefix(url.path + "/Contents/") {
                app = Application(name: running.localizedName ?? name, path: url.path, bundleID: running.bundleIdentifier,
                                  regular: running.activationPolicy == .regular, hidden: running.isHidden)
            }
            guard Self.startTime(pid) == counter.started else { continue }
            let process = MemoryProcess(pid: pid, started: counter.started, name: name,
                                        bytes: usage.ri_phys_footprint, cpu: counter.percent(since: previous[pid]))
            rows.append(Row(process: process, parent: Int32(info.pbsi_ppid), executable: path, app: app))
            next[pid] = counter
        }
        previous = next
        guard !rows.isEmpty else { return nil }
        return MemorySnapshot(date: Date(), total: stats.total, used: stats.used, compressed: stats.compressed,
                              swap: Self.swapUsage(), pressure: Self.pressure(), groups: Self.groups(rows))
    }

    static func startTime(_ pid: Int32) -> UInt64? {
        usage(pid)?.ri_proc_start_abstime
    }

    private static func usage(_ pid: Int32) -> rusage_info_v0? {
        guard pid > 1 else { return nil }
        var value = rusage_info_v0()
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        guard status == 0, value.ri_proc_start_abstime > 0, value.ri_proc_exit_abstime == 0 else { return nil }
        return value
    }

    private static func processIDs() -> [Int32]? {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        // 两次调用间可能有新进程启动，缓冲区满时扩容再读一次。
        var ids = [Int32](repeating: 0, count: Int(count) + 64)
        for _ in 0..<2 {
            let bytes = Int32(ids.count * MemoryLayout<Int32>.stride)
            let actual = Int(proc_listallpids(&ids, bytes))
            guard actual > 0 else { return nil }
            if actual < ids.count { return Array(ids.prefix(actual)) }
            ids = [Int32](repeating: 0, count: actual * 2)
        }
        return nil
    }

    static func groups(_ rows: [Row]) -> [MemoryGroup] {
        let byPID = Dictionary(rows.map { ($0.process.pid, $0) }, uniquingKeysWith: { _, new in new })
        let byPath = Dictionary(grouping: byPID.values.filter { $0.app != nil }, by: { $0.app?.path })

        func owner(of row: Row) -> Int32 {
            let pid = row.process.pid
            guard row.app?.regular != true, !row.executable.isEmpty else { return pid }
            var owner = pid
            var child = row
            // 必须同时符合进程亲缘关系和文件归属。不能把终端里运行的任意程序都算给终端。
            while let parent = byPID[child.parent], parent.process.started < child.process.started {
                if let app = parent.app {
                    let packaged = row.executable.hasPrefix(app.path + "/Contents/")
                    let support = app.bundleID.map { row.executable.contains("/Application Support/\($0)/") } ?? false
                    guard packaged || support else { break }
                    owner = parent.process.pid
                    if app.regular { return owner }
                }
                child = parent
            }
            // launchd 代启的内嵌服务没有直接父链。仅在宿主路径唯一时合并，避免跨实例误算。
            if owner == pid, row.parent == 1, let range = row.executable.range(of: ".app/Contents/"),
               let candidates = byPath[String(row.executable[..<range.lowerBound]) + ".app"],
               candidates.count == 1, let root = candidates.first,
               root.process.started < row.process.started, root.executable != row.executable {
                return root.process.pid
            }
            return owner
        }

        // 嵌套服务也可能有自己的子进程。按启动时间归并，保证每个进程只计入一个有根的分组。
        var owners = [Int32: Int32]()
        var grouped = [Int32: [MemoryProcess]]()
        for row in byPID.values.sorted(by: { $0.process.started < $1.process.started }) {
            let candidate = owner(of: row)
            let root = owners[candidate] ?? candidate
            owners[row.process.pid] = root
            grouped[root, default: []].append(row.process)
        }
        var result = [MemoryGroup]()
        for (pid, members) in grouped {
            guard let row = byPID[pid] else { continue }
            let app = row.app
            let sorted = members.sorted {
                $0.bytes == $1.bytes ? $0.pid < $1.pid : $0.bytes > $1.bytes
            }
            result.append(MemoryGroup(root: row.process, bundleID: app?.bundleID, path: app?.path,
                                      name: app?.name ?? row.process.name,
                                      isBackground: app?.regular != true || app?.hidden == true, processes: sorted))
        }
        return result.sorted(by: MemoryGroup.memoryOrder)
    }

    private static func statistics() -> (total: UInt64, used: UInt64, compressed: UInt64)? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var info = vm_statistics64()
        let size = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: size) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        let total = ProcessInfo.processInfo.physicalMemory
        let pageSize = UInt64(vm_kernel_page_size)
        guard status == KERN_SUCCESS, total > 0, pageSize > 0 else { return nil }
        // 文件缓存可供系统回收。按匿名页扣除可清除页，再加联动页和压缩器实际占用的页。
        let anonymous = info.internal_page_count - min(info.internal_page_count, info.purgeable_count)
        let used = (UInt64(anonymous) + UInt64(info.wire_count) + UInt64(info.compressor_page_count)) * pageSize
        return (total, min(used, total), UInt64(info.compressor_page_count) * pageSize)
    }

    private static func swapUsage() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout.size(ofValue: usage)
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return usage.xsu_used
    }

    private static func pressure() -> MemoryPressure {
        var value: Int32 = 0
        var size = MemoryLayout.size(ofValue: value)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 else { return .unknown }
        switch value {
        case 1: return .normal
        case 2: return .warning
        case 4: return .critical
        default: return .unknown
        }
    }
}
