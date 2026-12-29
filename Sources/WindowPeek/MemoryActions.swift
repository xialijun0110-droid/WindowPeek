import AppKit
import Darwin

// 从采样列表到确认结束始终绑定这一个应用实例。即使 PID 或包名被复用也不重新选目标。
struct MemoryQuitIdentity: Equatable {
    let pid: pid_t
    let started: UInt64
    let bundleID: String
    let path: String

    private static let reserved = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.controlcenter",
        "com.apple.systemuiserver", "com.apple.windowmanager", "com.apple.windowserver",
        "com.apple.securityagent", "com.apple.systemsettings", "com.apple.systempreferences",
        "io.github.xialijun0110-droid.windowpeek"
    ]

    init?(_ group: MemoryGroup, protected: Set<String>) {
        let root = group.root
        guard root.pid > 1, root.pid != getpid(), root.started != 0,
              let bundle = group.bundleID, !bundle.isEmpty,
              !Self.reserved.contains(bundle.lowercased()), bundle != Bundle.main.bundleIdentifier,
              !protected.contains(where: { $0.caseInsensitiveCompare(bundle) == .orderedSame }),
              let path = group.path, path.hasPrefix("/"), path.lowercased().hasSuffix(".app"),
              !path.hasPrefix("/System/Library/"), !path.hasPrefix("/Library/Apple/System/"),
              !path.lowercased().contains(".app/contents/") else { return nil }
        self.pid = root.pid
        self.started = root.started
        self.bundleID = bundle
        self.path = path
    }

    func matches(pid: pid_t, started: UInt64?, bundleID: String?, path: String?) -> Bool {
        self.pid == pid && self.started == started && self.bundleID == bundleID && self.path == path
    }

    func ownedByCurrentUser() -> Bool {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        let uid = getuid()
        guard uid != 0, uid == geteuid(),
              proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbsi_pid == pid && info.pbsi_ruid == uid && info.pbsi_uid == uid && info.pbsi_svuid == uid
            && info.pbsi_flags & UInt32(PROC_FLAG_SYSTEM | PROC_FLAG_INEXIT) == 0
    }
}

struct MemoryQuitResult: Equatable {
    let message: String
    let exitedIDs: Set<String>
    let issues: [String: String]

    init(message: String, exitedIDs: Set<String> = [], issues: [String: String] = [:]) {
        self.message = message
        self.exitedIDs = exitedIDs
        self.issues = issues
    }
}

@MainActor enum MemoryActions {
    private static var inProgress = false

    private static func resolve(_ group: MemoryGroup, protected: Set<String>) -> NSRunningApplication? {
        guard let target = MemoryQuitIdentity(group, protected: protected),
              let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated,
              app.activationPolicy == .regular, app.isFinishedLaunching,
              app.executableURL?.deletingLastPathComponent().path == target.path + "/Contents/MacOS",
              target.ownedByCurrentUser(),
              target.matches(pid: app.processIdentifier, started: MemoryReader.startTime(target.pid),
                             bundleID: app.bundleIdentifier, path: app.bundleURL?.path) else { return nil }
        return app
    }

    static func canQuit(_ group: MemoryGroup, protected: Set<String>) -> Bool {
        resolve(group, protected: protected) != nil
    }

    static func request(_ groups: [MemoryGroup], force: Bool, protection: @escaping () -> Set<String>,
                        confirm: @MainActor ([MemoryGroup], Bool) async -> Bool) async -> MemoryQuitResult? {
        guard !inProgress else { return MemoryQuitResult(message: "正在处理上一次退出请求") }
        inProgress = true
        defer { inProgress = false }
        return await perform(groups, force: force, protection: protection, resolve: resolve, confirm: confirm,
                             send: { force ? $0.forceTerminate() : $0.terminate() },
                             exited: { $0.isTerminated })
    }

    // 执行前后分别核验。仅“请求已送达”不能算作“已退出”，也不能自动升级为强制退出。
    static func perform<App: Equatable>(_ groups: [MemoryGroup], force: Bool, protection: () -> Set<String>,
                                       resolve: (MemoryGroup, Set<String>) -> App?,
                                       confirm: @MainActor ([MemoryGroup], Bool) async -> Bool, send: (App) -> Bool,
                                       exited: (App) -> Bool) async -> MemoryQuitResult? {
        guard !groups.isEmpty, Set(groups.map { $0.root.pid }).count == groups.count else {
            return MemoryQuitResult(message: "请重新选择要退出的应用")
        }
        guard !force || groups.count == 1 else { return MemoryQuitResult(message: "一次只能强制退出一个应用") }
        let initial = protection()
        let unavailable = "应用已变化或受保护，未发送退出请求"
        var issues = [String: String]()
        var targets = [(group: MemoryGroup, original: App)]()
        for group in groups {
            if let app = resolve(group, initial) { targets.append((group, app)) }
            else { issues[group.id] = unavailable }
        }
        guard issues.isEmpty else {
            return MemoryQuitResult(message: "应用已变化或受保护，请重新选择", issues: issues)
        }
        guard !Task.isCancelled, await confirm(groups, force) else { return nil }

        var pending = [(id: String, app: App)]()
        var skipped = 0, refused = 0
        for (group, original) in targets {
            guard !Task.isCancelled else { return nil }
            guard let current = resolve(group, protection()), original == current else {
                issues[group.id] = unavailable
                skipped += 1
                continue
            }
            if send(original) {
                pending.append((group.id, original))
            } else {
                issues[group.id] = "退出请求未送达，请检查应用状态"
                refused += 1
            }
            await Task.yield()
        }
        var exitedIDs = Set<String>()
        for attempt in 0...20 {
            pending.removeAll { item in
                guard exited(item.app) else { return false }
                exitedIDs.insert(item.id)
                return true
            }
            if pending.isEmpty || attempt == 20 { break }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
        }
        for item in pending {
            issues[item.id] = force ? "应用仍在运行，请稍后检查" : "应用仍在运行，请查看是否需要保存"
        }
        if groups.count == 1 {
            let message = issues[groups[0].id] ?? "已退出“\(groups[0].name)”"
            return MemoryQuitResult(message: message, exitedIDs: exitedIDs, issues: issues)
        }
        var result = ["已退出 \(exitedIDs.count) 个应用"]
        if !pending.isEmpty { result.append("\(pending.count) 个仍在运行") }
        if refused > 0 { result.append("\(refused) 个请求未送达") }
        if skipped > 0 { result.append("\(skipped) 个已变化或受保护") }
        return MemoryQuitResult(message: result.joined(separator: "，"), exitedIDs: exitedIDs, issues: issues)
    }
}
