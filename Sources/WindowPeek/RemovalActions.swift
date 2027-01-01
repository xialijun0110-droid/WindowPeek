import AppKit
import UniformTypeIdentifiers
import Darwin

enum RemovalActions {
    struct Receipt: Identifiable, Sendable {
        let original: RemovalItem
        let trash: URL
        let stamp: RemovalStamp
        let moved: Date
        var id: URL { original.url }

        func verify(permanent: Bool) throws {
            let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
            guard trash.deletingLastPathComponent().standardizedFileURL.path == root.path,
                  trash.resolvingSymlinksInPath().path == trash.path, RemovalStamp(trash) == stamp,
                  stamp.inode == original.stamp.inode, stamp.device == original.stamp.device else { throw RemovalPlan.Failure.outside }
            // 废纸篓里仍能编辑包内文件。拒绝删掉移入之后增改的内容，也不跨挂载点。
            if permanent && stamp.directory {
                var failed = false
                guard let children = FileManager.default.enumerator(at:trash, includingPropertiesForKeys:[],
                                                                   errorHandler:{ _,_ in failed = true; return false })
                else { throw RemovalPlan.Failure.outside }
                for case let url as URL in children {
                    var file = stat()
                    guard lstat(url.path,&file) == 0, file.st_dev == stamp.device,
                          Double(file.st_ctimespec.tv_sec) + Double(file.st_ctimespec.tv_nsec) / 1e9 <= moved.timeIntervalSince1970
                    else { throw RemovalPlan.Failure.outside }
                }
                guard !failed, RemovalStamp(trash) == stamp else { throw RemovalPlan.Failure.outside }
            }
        }
    }

    struct Result: Sendable {
        var receipts: [Receipt] = []
        var issue: String = ""
    }

    static func running(_ app: RemovalApp) -> Bool {
        NSWorkspace.shared.runningApplications.contains { process in
            !process.isTerminated && (process.bundleIdentifier?.lowercased() == app.bundleID.lowercased() ||
            process.bundleURL?.resolvingSymlinksInPath().path == app.url.path)
        }
    }

    static func trash(_ plan: RemovalPlan, selected: Set<URL>) -> Result {
        var result = Result()
        do {
            let targets = try plan.validate(selected, running:running(plan.app), duplicate:RemovalPlan.hasOtherCopy(plan.app))
            for item in targets {
                guard !running(plan.app) else { throw RemovalPlan.Failure.running }
                guard item.matches else { throw RemovalPlan.Failure.changed }
                var actual: NSURL?
                try FileManager.default.trashItem(at:item.url,resultingItemURL:&actual)
                guard let location = actual as URL?, let stamp = RemovalStamp(location) else {
                    result.issue = "项目已移走，但无法取得恢复位置。请在废纸篓中查看。"
                    break
                }
                result.receipts.append(Receipt(original:item,trash:location,stamp:stamp,moved:Date()))
            }
        } catch { result.issue = error.localizedDescription }
        return result
    }

    static func finish(_ receipts: [Receipt], permanent: Bool) -> Result {
        var result = Result(receipts:receipts)
        do {
            for item in receipts {
                try item.verify(permanent:permanent)
                if !permanent && FileManager.default.fileExists(atPath:item.original.url.path) { throw RemovalPlan.Failure.occupied }
            }
            for item in receipts {
                guard RemovalStamp(item.trash) == item.stamp else { throw RemovalPlan.Failure.outside }
                if permanent {
                    try FileManager.default.removeItem(at:item.trash)
                } else {
                    guard item.original.url.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                            item.original.url.deletingLastPathComponent().path else { throw RemovalPlan.Failure.changed }
                    try FileManager.default.moveItem(at:item.trash,to:item.original.url)
                }
                result.receipts.removeFirst()
            }
        } catch { result.issue = error.localizedDescription }
        return result
    }
}

@MainActor final class RemovalModel: ObservableObject {
    @Published var apps = [RemovalApp]()
    @Published var query = ""
    @Published var target: RemovalApp?
    @Published var plan: RemovalPlan?
    @Published var selected = Set<URL>()
    @Published var moved = [RemovalActions.Receipt]()
    @Published var notice = ""
    @Published var loading = false
    @Published var changing = false
    @Published private(set) var running = false
    @Published private(set) var stage = ""
    private var scanID = UUID()

    var canTrash: Bool {
        plan != nil && !selected.isEmpty && !changing && !loading && !running && moved.isEmpty
    }

    func recheckRunning() {
        guard let app = target, moved.isEmpty else { return }
        let active = RemovalActions.running(app)
        if running != active { running = active }
    }
    private var scan: Task<RemovalPlan,Error>?

    func refresh() async {
        guard !changing, target == nil, !loading else { return }
        loading = true
        apps = await Task.detached(priority:.userInitiated) { RemovalApp.installed() }.value
        loading = false
    }

    func choose() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.prompt = "检查应用"
        picker.directoryURL = URL(fileURLWithPath:"/Applications")
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard let app = RemovalApp.read(url) else { notice = "无法读取应用信息。请选择本机的完整应用。"; return }
        inspect(app)
    }

    func inspect(_ app: RemovalApp) {
        guard !changing else { return }
        if app.protected { notice = "系统应用、星期五和受保护的路径不支持卸载。"; return }
        back()
        target = app
        loading = true
        let id = scanID
        stage = "正在检查其他版本…"
        recheckRunning()
        let report: @Sendable (RemovalItem.Kind) -> Void = { [weak self] kind in
            Task { @MainActor [weak self] in
                guard let self, self.scanID == id, self.loading else { return }
                self.stage = "正在检查\(kind.rawValue)…"
            }
        }
        let task = Task.detached(priority:.userInitiated) {
            try RemovalPlan.scan(app, shared: RemovalPlan.hasOtherCopy(app), progress: report)
        }
        scan = task
        Task {
            let result = await task.result
            guard !task.isCancelled, scanID == id else { return }
            loading = false
            switch result {
            case .success(let value):
                plan = value
                selected = value.items.first?.partial == false ? [app.url] : []
                recheckRunning()
            case .failure(let error): notice = error.localizedDescription
            }
        }
    }

    func back() {
        guard !changing else { return }
        scanID = UUID()
        running = false
        stage = ""
        scan?.cancel()
        scan = nil
        loading = false
        target = nil
        plan = nil
        moved = []
        selected = []
        notice = ""
    }

    enum Action: String, Identifiable {
        case trash = "移入废纸篓", erase = "彻底删除"
        var id: String { rawValue }
    }

    func perform(_ action: Action?) {
        guard !changing, let plan else { return }
        if action == .trash {
            recheckRunning()
            guard canTrash else { return }
        }
        let picked = selected, receipts = moved
        guard action == .trash ? (!picked.isEmpty && receipts.isEmpty) : !receipts.isEmpty else { return }
        changing = true
        notice = ""
        Task {
            let result = await Task.detached(priority:.userInitiated) {
                action == .trash ? RemovalActions.trash(plan,selected:picked)
                    : RemovalActions.finish(receipts,permanent:action == .erase)
            }.value
            changing = false
            moved = result.receipts
            if !result.issue.isEmpty {
                notice = result.issue
                if moved.isEmpty { recheckRunning(); if !running { selected = [] } }
            } else if moved.isEmpty {
                back()
                notice = action == .erase ? "本次项目已彻底删除。" : "本次项目已恢复到原位置。"
                await refresh()
            }
        }
    }
}
