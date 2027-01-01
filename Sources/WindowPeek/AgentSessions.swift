import Foundation

enum AgentSource: String, CaseIterable, Sendable {
    case codex = "Codex", claude = "Claude Code"
    var directory: String { self == .codex ? ".codex/sessions" : ".claude/projects" }
    var symbol: String { self == .codex ? "terminal.fill" : "asterisk" }
}

struct AgentSession: Identifiable, Equatable, Sendable {
    enum Phase: String, Sendable {
        case working = "进行中", waiting = "等你确认", completed = "已完成", stopped = "已中断", failed = "出错", quiet = "暂无更新"
        var active: Bool { self == .working || self == .waiting }
        var symbol: String {
            switch self {
            case .working: "waveform"
            case .waiting: "hand.raised.fill"
            case .completed: "checkmark.circle.fill"
            case .stopped: "pause.circle"
            case .failed: "exclamationmark.triangle.fill"
            case .quiet: "clock"
            }
        }
    }
    let source: AgentSource
    let uuid: UUID
    var project: String
    var phase: Phase = .quiet
    var detail = ""
    var updated: Date
    var finishedTurns = 0
    var id: String { source.rawValue + uuid.uuidString }
    var shortID: String { String(uuid.uuidString.suffix(6)).lowercased() }
    var link: URL? {
        source == .codex ? URL(string:"codex://threads/" + uuid.uuidString.lowercased()) : nil
    }
    var resume: String { (source == .codex ? "codex resume " : "claude --resume ") + uuid.uuidString.lowercased() }

    func shown(at now: Date) -> Self {
        var value = self
        // 日志中断时不能把沉默当成成功，也不要让一次崩溃永久占用屏幕。
        if phase.active && now.timeIntervalSince(updated) > (phase == .waiting ? 3600 : 900) {
            value.phase = .quiet
            value.detail = "未收到新事件"
        }
        return value
    }
}

// 只解码状态字段。不向界面传递消息正文、工具参数、文件内容、模型响应或完整项目路径。
struct AgentEvents {
    private struct Record: Decodable {
        struct Payload: Decodable {
            let type: String?
            let cwd: String?
            let name: String?
            let item: Item?
            let parent_thread_id: String?
            struct Item: Decodable { let type: String? }
        }
        struct Message: Decodable {
            struct Part: Decodable { let type: String?; let name: String? }
            let stop_reason: String?
            let content: [Part]?
            enum CodingKeys: String, CodingKey { case stop_reason, content }
            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy:CodingKeys.self)
                stop_reason = try values.decodeIfPresent(String.self,forKey:.stop_reason)
                content = try? values.decode([Part].self,forKey:.content)
            }
        }
        let type: String
        let payload: Payload?
        // 用户消息正文可能是字符串或数组，两种都不需要解析。
        let message: Message?
        let subtype: String?
        let cwd: String?
        let isSidechain: Bool?
        let isApiErrorMessage: Bool?
    }

    var session: AgentSession
    private(set) var child = false
    private(set) var recognized = false
    private let decoder = JSONDecoder()
    init(_ source: AgentSource, id: UUID, updated: Date) {
        session = AgentSession(source:source,uuid:id,project:source.rawValue,updated:updated)
    }

    mutating func consume(_ line: Data) {
        guard !line.isEmpty, line.count <= 512 * 1024, let r = try? decoder.decode(Record.self,from:line) else { return }
        if r.isSidechain == true || (r.type == "session_meta" && r.payload?.parent_thread_id != nil) {
            child = true
            return
        }
        if let path = r.payload?.cwd ?? r.cwd, path.hasPrefix("/"), !path.contains("\n") {
            let name = URL(fileURLWithPath:path).lastPathComponent
            if !name.isEmpty && name != "/" { session.project = String(name.prefix(80)) }
        }
        if session.source == .claude {
            switch r.type {
            case "user": change(.working,"处理请求")
            case "progress": change(.working,"执行工具")
            case "assistant":
                if r.isApiErrorMessage == true { change(.failed,"请求失败") }
                else if let tool = r.message?.content?.last(where:{ $0.type == "tool_use" })?.name {
                    change(tool == "AskUserQuestion" || tool == "ExitPlanMode" ? .waiting : .working,toolLabel(tool))
                } else if ["end_turn","stop_sequence"].contains(r.message?.stop_reason ?? "") { change(.completed,"本轮结束") }
                else if r.message?.stop_reason == "max_tokens" { change(.stopped,"到达输出上限") }
                else { change(.working,"生成回复") }
            case "system" where r.subtype == "turn_duration": change(.completed,"本轮结束")
            default: break
            }
            return
        }
        guard let p = r.payload, let event = p.type else { return }
        if r.type == "response_item" {
            if event == "function_call" || event == "custom_tool_call" {
                change(p.name == "request_user_input" ? .waiting : .working,toolLabel(p.name ?? ""))
            } else if event == "function_call_output" || event == "custom_tool_call_output" {
                change(.working,"处理工具结果")
            }
        } else if r.type == "event_msg" {
            switch event {
            case "task_started","turn_started","user_message": change(.working,"处理请求")
            case "task_complete","turn_complete": change(.completed,"本轮结束")
            case "turn_aborted","task_cancelled": change(.stopped,"本轮已中断")
            case "error": change(.failed,"查看会话详情")
            case "request_user_input","exec_approval_request","apply_patch_approval_request": change(.waiting,"请回到会话确认")
            case "exec_command_begin": change(.working,"运行命令")
            case "patch_apply_begin": change(.working,"编辑文件")
            case "item_completed":
                switch p.item?.type {
                case "Reasoning": change(.working,"思考中")
                case "CommandExecution": change(.working,"处理命令结果")
                case "FileChange": change(.working,"编辑文件")
                case "AgentMessage": change(.working,"生成回复")
                case "UserMessage": change(.working,"处理请求")
                default: break
                }
            default: break
            }
        }
    }

    private func toolLabel(_ name: String) -> String {
        switch name {
        case "AskUserQuestion","ExitPlanMode","request_user_input": "请回到会话确认"
        case "Edit","Write","MultiEdit","apply_patch": "编辑文件"
        case "Read","Grep","Glob": "查阅文件"
        case "exec_command","Bash": "运行命令"
        case "web_search","WebSearch": "搜索资料"
        default: "使用工具"
        }
    }

    private mutating func change(_ phase: AgentSession.Phase, _ detail: String) {
        // 同一批写入可能同时包含开始和结束。记录结束次数，避免上一轮也是已完成时错过提醒。
        if [.completed, .failed, .stopped].contains(phase), session.phase.active || !recognized {
            session.finishedTurns += 1
        }
        session.phase = phase
        session.detail = detail
        recognized = true
    }
}

actor AgentSessions {
    struct Snapshot: Equatable, Sendable {
        var rows = [AgentSession]()
        var notes = [AgentSource:String]()
    }
    private struct Cursor {
        let inode: UInt64
        var size: UInt64
        var offset: UInt64
        var events: AgentEvents
    }
    private var cursors = [URL:Cursor]()
    private let home: URL
    private var inventory = [AgentSource:[URL]]()
    private var lastListing = Date.distantPast
    private var lastSources = Set<AgentSource>()
    private var missing = [AgentSource:String]()
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    func read(_ sources: Set<AgentSource>, now: Date = Date(), force: Bool = false,
              changes: Set<String> = []) -> Snapshot {
        let fm = FileManager.default
        var snapshot = Snapshot()
        var keep = Set<URL>()
        // 现有会话只增量读，发现新文件或有事件丢失才提前重新枚举。
        let known = Set(inventory.values.joined().map(\.path))
        let refresh = force || !changes.isSubset(of: known) || now.timeIntervalSince(lastListing) >= 15 || lastSources != sources
        if refresh {
            lastListing = now
            lastSources = sources
            missing.removeAll()
            inventory.removeAll()
        }
        for source in sources {
            let root = home.appendingPathComponent(source.directory)
            if let note = missing[source] {
                if fm.fileExists(atPath: root.path) { missing[source] = nil }
                else { snapshot.notes[source] = note; continue }
            }
            if inventory[source] == nil {
                do {
                    let list = try recentFiles(root,source:source,now:now)
                    inventory[source] = list
                } catch {
                    snapshot.notes[source] = fm.fileExists(atPath:root.path) ? "无法读取本地会话目录" : "尚未发现会话目录"
                    missing[source] = snapshot.notes[source]
                    continue
                }
            }
            var unreadable = false
            for file in inventory[source] ?? [] {
                if Task.isCancelled { return Snapshot() }
                guard let uuid = Self.sessionID(file,source:source) else { continue }
                do {
                    guard let row = try update(file,source:source,uuid:uuid,now:now) else { continue }
                    keep.insert(file)
                    if !row.child && row.recognized { snapshot.rows.append(row.session.shown(at:now)) }
                } catch { unreadable = true }
            }
            if unreadable { snapshot.notes[source] = "部分会话无法读取" }
            else if !snapshot.rows.contains(where:{ $0.source == source }) { snapshot.notes[source] = "近 24 小时没有可识别的任务" }
        }
        cursors = cursors.filter { keep.contains($0.key) }
        // 同一会话的日志被轮换或从备份恢复时，只显示最近一份。
        snapshot.rows = Array(Dictionary(snapshot.rows.map { ($0.id,$0) },uniquingKeysWith: {
            $0.updated >= $1.updated ? $0 : $1
        }).values)
        snapshot.rows.sort {
            if ($0.phase == .waiting) != ($1.phase == .waiting) { return $0.phase == .waiting }
            if $0.phase.active != $1.phase.active { return $0.phase.active }
            if $0.updated == $1.updated { return $0.id < $1.id }
            return $0.updated > $1.updated
        }
        return snapshot
    }

    static func sessionID(_ url: URL, source: AgentSource) -> UUID? {
        guard url.pathExtension == "jsonl" else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        if source == .codex && !name.hasPrefix("rollout-") { return nil }
        return UUID(uuidString:source == .codex ? String(name.suffix(36)) : name)
    }

    // 只检查用户目录以下的路径，避免 macOS 把 /private/var 与 /var 表示成不同路径。
    private func checkDirectory(_ directory: URL) throws {
        var path = directory.standardizedFileURL
        let base = home.standardizedFileURL.path
        while path.path != base {
            var st = stat()
            guard path.path.hasPrefix(base + "/"), lstat(path.path,&st) == 0,
                  st.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileReadNoPermission) }
            path.deleteLastPathComponent()
        }
    }

    private func recentFiles(_ root: URL, source: AgentSource, now: Date) throws -> [URL] {
        // 活跃线程可能创建于几个月前。按修改时间筛选，跳过子代理和附件目录。
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isSymbolicLinkKey,.contentModificationDateKey,.isRegularFileKey]
        var results = [(URL,Date)]()
        func visit(_ path: URL, depth: Int) throws {
            let contents = try fm.contentsOfDirectory(at:path,includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles)
            for url in contents {
                try Task.checkCancellation()
                guard let info = try? url.resourceValues(forKeys:keys) else { continue }
                if info.isSymbolicLink == true { continue }
                if depth > 0, info.isDirectory == true {
                    if source == .codex && Int(url.lastPathComponent) == nil { continue }
                    try visit(url,depth:depth-1)
                } else if depth == 0, info.isRegularFile == true, Self.sessionID(url,source:source) != nil,
                          let time = info.contentModificationDate, now.timeIntervalSince(time) < 86400 {
                    results.append((url,time))
                }
            }
        }
        try checkDirectory(root)
        try visit(root,depth:source == .codex ? 3 : 1)
        return results.sorted { $0.1 > $1.1 }.prefix(24).map(\.0)
    }

    private func update(_ file: URL, source: AgentSource, uuid: UUID, now: Date) throws -> AgentEvents? {
        var st = stat()
        guard lstat(file.path,&st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid() else { return nil }
        let updated = Date(timeIntervalSince1970:Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec)/1e9)
        guard now.timeIntervalSince(updated) < 86400 else { return nil }
        let size = UInt64(st.st_size), limit: UInt64 = 512 * 1024
        var cursor = cursors[file]
        if let previous = cursor, previous.inode != st.st_ino || size < previous.size || (size == previous.size && previous.events.session.updated != updated) { cursor = nil }
        if let cursor, cursor.size == size { return cursor.events }
        try checkDirectory(file.deletingLastPathComponent())
        let fd = open(file.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var current = stat()
        guard fstat(fd,&current) == 0, current.st_ino == st.st_ino, current.st_dev == st.st_dev else { return nil }
        var events = cursor?.events ?? AgentEvents(source,id:uuid,updated:updated)
        events.session.updated = updated
        var start = cursor?.offset ?? 0
        if size > start + limit {
            if start == 0, let head = try handle.read(upToCount:65536), let end = head.firstIndex(of:10) {
                events.consume(head.prefix(upTo:end))
                if events.child { return events }
            }
            start = size - limit
        }
        try handle.seek(toOffset:start)
        let data = try handle.read(upToCount:Int(size-start)) ?? Data()
        var offset = data.startIndex
        while offset < data.endIndex, let end = data[offset...].firstIndex(of:10) {
            if (offset != 0 || start == (cursor?.offset ?? 0)) && end - offset < 256 * 1024 { events.consume(data[offset..<end]) }
            offset = end+1
        }
        // 未写完的最后一行留到下次，超大行只保留偏移量。
        cursors[file] = Cursor(inode:st.st_ino,size:size,offset:start+UInt64(offset),events:events)
        return events
    }
}
