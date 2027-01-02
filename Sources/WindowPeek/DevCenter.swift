import AppKit
import SwiftUI

// 保留 Docker 的完整映射，列表仍以第一个 TCP 端口为主入口。
struct DevPort: Equatable,Hashable {
    let host: String
    let local: UInt16?
    let target: String
    let transport: String
    var endpoint: String? {
        guard let local else { return nil }
        let ip = ["","0.0.0.0","*"].contains(host) ? "127.0.0.1" : host == "[::]" ? "[::1]" : host
        return "\(ip):\(local)"
    }
    var description:String {
        (endpoint.map { $0+" → " } ?? "") + target+" / "+transport
    }
    static func parse(_ text:String) -> [Self] {
        var results = [Self]()
        for entry in text.components(separatedBy:",") {
            let item = entry.trimmingCharacters(in:.whitespaces)
            let parts = item.components(separatedBy:"->")
            guard let remote = parts.last?.split(separator:"/"),remote.count == 2 else { continue }
            let proto = remote[1].uppercased()
            let origins = parts.count == 2 ? parts[0] : ""
            let sep = origins.lastIndex(of:":")
            let host = sep.map { String(origins[..<$0]) } ?? ""
            let ports = sep.map { String(origins[origins.index(after:$0)...]) } ?? origins
            let range = ports.split(separator:"-").compactMap { UInt16($0) }
            let dest = remote[0].split(separator:"-").compactMap { UInt16($0) }
            guard let base = dest.first else { continue }
            let count = range.count == 2 ? Int(range[1])-Int(range[0])+1 : 1
            if count > 1 && count <= 512 && dest.count == 2 && Int(dest[1])-Int(base)+1 == count {
                for i in 0..<count {
                    results.append(Self(host:host,local:range[0]+UInt16(i),target:String(base+UInt16(i)),transport:proto))
                }
            } else {
                results.append(Self(host:host,local:range.first,target:String(remote[0]),transport:proto))
            }
        }
        var seen = Set<Self>()
        return results.filter { seen.insert($0).inserted }
    }
}

struct DevService: Identifiable, Equatable {
    let id: String
    var name: String
    var source: String
    var port: UInt16
    var running: Bool
    var docker = ""
    var image = ""
    var state = ""
    var process: LocalPort?
    var config: LocalService?
    var ports = [DevPort]()
    var project: String?
    var executablePath: String?
    var address: String {
        if let endpoint = ports.first(where:{ $0.local == port && $0.transport == "TCP" })?.endpoint { return endpoint }
        let host = process?.address ?? ""
        return (["", "*", "0.0.0.0","[::]"].contains(host) ? "127.0.0.1" : host) + ":\(port)"
    }
    var displayName: String { project ?? name }
    var portList: String { ports.isEmpty ? (port == 0 ? "未映射本机端口" : address) : ports.map(\.description).joined(separator:"\n") }
    var statusText:String {
        guard running else { return "已停止" }
        let units = ["second":"秒","minute":"分钟","hour":"小时","day":"天","week":"周","month":"个月","year":"年"]
        let time = state.lowercased().firstMatch(of:#/up (?:about )?(\d+|an?|less than a) (second|minute|hour|day|week|month|year)s?/#)
        let span = time.map { match in
            let amount = match.1 == "less than a" ? "不到 1" : String(Int(match.1) ?? 1)
            return amount+" "+(units[String(match.2)] ?? "")
        } ?? label
        if state.contains("unhealthy") { return span+" · 异常" }
        if state.contains("starting") { return span+" · 启动中" }
        if state.contains("(healthy)") { return span+" · 健康" }
        return span
    }
    var details: String { !docker.isEmpty ? image : config?.executable ?? executablePath ?? source }
    var ready: Bool { running && !state.contains("starting") && !state.contains("unhealthy") }
    var label: String { ready ? "运行中" : running ? (state.contains("starting") ? "启动中" : "异常") : "已停止" }
    var symbol: String {
        let text = (image + name).lowercased()
        if text.contains("redis") { return "square.3.layers.3d" }
        if text.contains("mysql") { return "cylinder.split.1x2.fill" }
        if text.contains("postgres") { return "cylinder.fill" }
        if text.contains("minio") { return "externaldrive.fill" }
        if text.contains("nginx") { return "n.square.fill" }
        if text.contains("rabbit") { return "point.3.connected.trianglepath.dotted" }
        return docker.isEmpty ? "terminal.fill" : "shippingbox.fill"
    }
}

struct LocalService: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var name = ""
    var port: UInt16 = 0
    var executable = ""
    var arguments = [String]()
    var directory = ""
    var log: URL { DevReader.folder.appendingPathComponent(id+".log") }
}

struct DevGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var members = [String]()
    var wait = true
    var onFailure = "暂停并询问"
    var space: UUID?
    static func stopOrder(_ group: Self, owned: Set<String>, other: [Set<String>]) -> [String] {
        group.members.reversed().filter { id in owned.contains(id) && !other.contains(where:{ $0.contains(id) }) }
    }
}

enum DevReader {
    static var folder: URL { URL.applicationSupportDirectory.appending(path:(Bundle.main.bundleIdentifier ?? "WindowPeek") + "/DevLogs") }
    static var cli: String? {
        ["/Applications/Docker.app/Contents/Resources/bin/docker","/opt/homebrew/bin/docker","/usr/local/bin/docker"]
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }
    static var socket: String? {
        [URL.homeDirectory.appending(path:".docker/run/docker.sock").path,"/var/run/docker.sock"].first(where:FileManager.default.fileExists(atPath:))
    }
    // 显式限定本机 Unix socket，忽略用户 CLI 中的远端上下文。不经过 shell。
    static func docker(_ args: [String], timeout: TimeInterval = 6) throws -> String {
        guard let cli,let socket else { throw ToolProblem("本机 Docker 未连接") }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath:cli)
        p.environment = ["HOME":URL.homeDirectory.path,"PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        p.arguments = ["--host","unix://" + socket] + args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+timeout) { if p.isRunning { p.terminate() } }
        let reader = pipe.fileHandleForReading
        var bytes = Data()
        while let chunk = try reader.read(upToCount:65536),!chunk.isEmpty {
            bytes.append(chunk)
            if bytes.count > 2_097_152 { bytes.removeFirst(bytes.count-1_048_576) }
        }
        p.waitUntilExit()
        let text = String(decoding:bytes,as:UTF8.self)
        guard p.terminationStatus == 0 else { throw ToolProblem("本机 Docker 未响应或操作失败，请检查容器状态。") }
        return text
    }
    static func containers(_ value:String) -> [DevService] {
        value.split(separator:"\n").compactMap { line in
            let cols = line.components(separatedBy:"\t")
            guard cols.count == 6,cols[0].count == 64,cols[0].allSatisfy(\.isHexDigit) else { return nil }
            let ports = DevPort.parse(cols[4])
            let primary = ports.first { $0.local != nil && $0.transport == "TCP" }
            let name = cols[1].split(separator:",").first.map(String.init) ?? cols[1]
            return DevService(id:"docker."+cols[0],name:name,source:"Docker",port:primary?.local ?? 0,
                              running:cols[3] == "running",docker:cols[0],image:cols[2],state:cols[5],ports:ports)
        }
    }
    // 仅提取本地开发进程的工作目录名称，不读取进程参数或环境变量。
    private static func projectName(_ pid:Int32,command:String) -> String? {
        guard ["node","python","java","ruby","deno","bun","php","vite","go","uvicorn"].contains(where:command.lowercased().hasPrefix) else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue:info))
        guard proc_pidinfo(pid,PROC_PIDVNODEPATHINFO,0,&info,size) == size else { return nil }
        let path = withUnsafeBytes(of:&info.pvi_cdir.vip_path) { String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self) }
        guard !path.isEmpty,path != "/",path != NSHomeDirectory(),!path.hasPrefix("/System/") else { return nil }
        let name = URL(fileURLWithPath:path).lastPathComponent
        return ["bin","Contents","MacOS","lib","tmp"].contains(name) ? nil : name
    }
    static func read(_ saved:[LocalService], owned:[String:Int32]) -> ([DevService],String) {
        var rows = [DevService](), note = ""
        if cli != nil, socket != nil {
            do {
                rows = containers(try docker(["ps","-a","--no-trunc","--format","{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.State}}\t{{.Ports}}\t{{.Status}}"]))
            } catch { note = error.localizedDescription }
        } else { note = "Docker 未连接" }
        let ports: [LocalPort]
        do { ports = try PortReader.read().filter { $0.transport == "TCP" } }
        catch { ports = []; note = error.localizedDescription }
        for item in saved {
            let port = ports.first { $0.number == item.port }
            let pid = owned[item.id]
            rows.append(DevService(id:item.id,name:item.name,source:"本地服务",port:item.port,running:pid != nil || port != nil,
                                   state:pid != nil && port == nil ? "starting" : "",process:port,config:item))
        }
        let used = Set(rows.map(\.port) + rows.flatMap { $0.ports.filter { $0.transport == "TCP" }.compactMap(\.local) })
        for port in ports where !used.contains(port.number) && PortReader.canStop(port) {
            let path = PortReader.path(port.pid)
            let name = URL(fileURLWithPath:path ?? port.command).lastPathComponent
            rows.append(DevService(id:"listen.\(port.number).\(name)",name:name,source:"本机进程",port:port.number,running:true,process:port,project:projectName(port.pid,command:name),executablePath:path))
        }
        var ids = Set<String>()
        return (rows.filter { ids.insert($0.id).inserted },note)
    }
    static func sample(_ item: DevService) -> (Double,Double)? {
        guard !item.docker.isEmpty, item.running,
              let output = try? docker(["stats","--no-stream","--format","{{.CPUPerc}}\t{{.MemUsage}}",item.docker]) else { return nil }
        let parts = output.components(separatedBy:"\t")
        guard parts.count == 2,let cpu = Double(parts[0].replacingOccurrences(of:"%",with:"")),
              let mem = parts[1].split(separator:" ").first,let n = Double(mem.prefix { $0.isNumber || $0 == "." }) else { return nil }
        return (cpu,n*(mem.contains("GiB") ? 1024 : mem.contains("KiB") ? 1/1024 : mem.contains("MiB") ? 1 : 1/1048576))
    }
}

@MainActor final class DevCenter: ObservableObject {
    static let shared = DevCenter()
    @Published var rows = [DevService]()
    @Published var groups: [DevGroup] = read("groups",[]) { didSet { store("groups",groups) } }
    @Published var favorites: Set<String> = read("stars",[]) { didSet { store("stars",favorites) } }
    @Published var locals: [LocalService] = read("local",[]) { didSet { store("local",locals) } }
    @Published var message = ""
    @Published var status = ""
    @Published var loading = false
    @Published var working = false
    @Published var loaded = false
    @Published var leases = [UUID:Set<String>]()
    private var launched = [String:Process]()
    private var managed = Set<String>()
    private var refreshing: Task<([DevService],String),Never>?
    private static func read<T:Decodable>(_ name: String,_ fallback:T) -> T {
        UserDefaults.standard.data(forKey:"dev."+name).flatMap { try? JSONDecoder().decode(T.self,from:$0) } ?? fallback
    }
    private func store<T:Encodable>(_ name:String,_ data:T) {
        do { UserDefaults.standard.set(try JSONEncoder().encode(data),forKey:"dev."+name) }
        catch { message = error.localizedDescription }
    }
    func find(_ id: String) -> DevService? { rows.first { $0.id == id } }
    func controllable(_ row: DevService) -> Bool {
        !row.docker.isEmpty || (row.config != nil && (!row.running || launched[row.id]?.isRunning == true))
    }
    func refresh() async {
        if let existing = refreshing { _ = await existing.value; return }
        loading = true
        let saved = locals, owners = launched.filter { $0.value.isRunning }.mapValues(\.processIdentifier)
        let task = Task.detached(priority:.utility) { DevReader.read(saved,owned:owners) }
        refreshing = task
        let result = await task.value
        if result.0 != rows { rows = result.0 }
        status = result.1
        loaded = true; loading = false; refreshing = nil
    }
    func watch() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
        }
    }
    func star(_ id:String) { if !favorites.insert(id).inserted { favorites.remove(id) } }
    func add() {
        MemoryMonitor.shared.close()
        ToolWindows.shared.show("dev.add",title:"添加本地服务",size:CGSize(width:538,height:424)) { LocalEditor(model:self) }
    }
    struct GroupFocus { let group:UUID?; let service:String? }
    @Published var focusGroup: GroupFocus?
    func showGroups() { openGroup(nil) }
    func openGroup(_ row:DevService?) {
        if let row {
            let group = groups.first { $0.members.contains(row.id) }
            focusGroup = GroupFocus(group:group?.id,service:group == nil && (row.config != nil || !row.docker.isEmpty) ? row.id : nil)
        }
        MemoryMonitor.shared.close()
        ToolWindows.shared.show("dev.groups",title:"服务组管理",size:CGSize(width:872,height:625),minimum:CGSize(width:718,height:505)) {
            ServiceGroups(model:self)
        }
    }
    func logs(_ row: DevService) {
        MemoryMonitor.shared.close()
        ToolWindows.shared.show("log."+row.id,title:row.name+" 日志",size:CGSize(width:940,height:638),minimum:CGSize(width:744,height:444)) {
            ServiceLogs(item:row)
        }
    }
    func perform(_ row: DevService, operation: String) {
        guard !working,controllable(row) else { return }
        let detail = row.config.map { ([$0.executable]+$0.arguments).joined(separator:" ") } ?? "Docker · \(row.docker.prefix(12))"
        guard toolConfirm("\(operation)「\(row.name)」？",detail,operation) else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await change(row,operation)
                if operation == "停止" {
                    managed.remove(row.id)
                    for key in Array(leases.keys) { leases[key]?.remove(row.id) }
                }
                message = "\(row.name) 已\(operation)"
            } catch { message = error.localizedDescription }
            await refresh()
        }
    }
    private func change(_ row: DevService,_ action: String) async throws {
        if !row.docker.isEmpty {
            let verb = action == "启动" ? "start" : action == "停止" ? "stop" : "restart"
            _ = try await Task.detached { try DevReader.docker([verb,row.docker],timeout:28) }.value
            return
        }
        guard let saved = row.config else { throw ToolProblem("外部启动的服务请在原应用中管理。") }
        if action != "启动" {
            guard let owned = launched[saved.id],owned.isRunning else { throw ToolProblem("仅可停止本次由星期五启动的程序。") }
            owned.terminate()
            for _ in 0..<50 where owned.isRunning { try await Task.sleep(for:.milliseconds(100)) }
            guard !owned.isRunning else { throw ToolProblem("服务暂未退出，请检查日志。") }
            launched[saved.id] = nil
            if action == "停止" { return }
        }
        let occupied = try await Task.detached { try PortReader.read().contains { $0.number == saved.port && $0.transport == "TCP" } }.value
        guard !occupied,launched[saved.id]?.isRunning != true else { throw ToolProblem("端口已占用，未重复启动。") }
        let fm = FileManager.default
        try fm.createDirectory(at:DevReader.folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        if !fm.fileExists(atPath:saved.log.path) { fm.createFile(atPath:saved.log.path,contents:nil,attributes:[.posixPermissions:0o600]) }
        let file = try FileHandle(forWritingTo:saved.log)
        defer { try? file.close() }
        try file.seekToEnd()
        let p = Process()
        p.executableURL = URL(fileURLWithPath:saved.executable)
        p.arguments = saved.arguments
        p.currentDirectoryURL = URL(fileURLWithPath:saved.directory)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = file; p.standardError = file
        p.terminationHandler = { [weak self] process in
            Task { @MainActor in
                if self?.launched[saved.id] === process {
                    self?.launched[saved.id] = nil
                    self?.managed.remove(saved.id)
                    if process.terminationStatus != 0 { self?.message = "\(saved.name) 已退出，请查看日志" }
                    await self?.refresh()
                }
            }
        }
        try p.run()
        launched[saved.id] = p
    }
    func stopCandidates(_ group:DevGroup) -> [String] {
        DevGroup.stopOrder(group,owned:managed.intersection(leases[group.id] ?? []),
                           other:leases.filter { $0.key != group.id }.map(\.value))
    }
    func changeGroup(_ group: DevGroup, stop: Bool) {
        guard !working,!group.members.isEmpty else { return }
        let ids = stop ? stopCandidates(group) : group.members.filter { find($0)?.running != true }
        let detail = ids.map { find($0)?.name ?? "未连接的服务" }.joined(separator:" → ")
        let prompt = stop ? (ids.isEmpty ? "解除关联" : "停止") : (ids.isEmpty ? "复用" : "启动")
        guard toolConfirm("\(prompt)服务组「\(group.name)」？",detail.isEmpty ? (stop ? "仅解除关联，保留共享或外部服务。" : "复用已运行的服务。") : detail,prompt) else { return }
        working = true; message = ""
        Task {
            defer { working = false }
            var failed = [String]()
            for id in stop ? ids : group.members {
                await refresh()
                do {
                    guard let row = find(id) else { throw ToolProblem("服务不可用，请检查配置。") }
                    if stop {
                        if row.running { try await change(row,"停止") }
                        managed.remove(id)
                        leases[group.id]?.remove(id)
                    } else {
                        if !row.running {
                            try await change(row,"启动")
                            managed.insert(id)
                        }
                        leases[group.id,default:[]].insert(id)
                        if group.wait {
                            for _ in 0..<25 {
                                await refresh()
                                if find(id)?.ready == true { break }
                                try await Task.sleep(for:.milliseconds(800))
                            }
                            if find(id)?.ready != true { throw ToolProblem("\(row.name) 等待就绪超时。") }
                        }
                    }
                } catch {
                    failed.append(error.localizedDescription)
                    if stop || group.onFailure == "停止后续" || (group.onFailure == "暂停并询问" && !toolConfirm("启动未完成",error.localizedDescription,"继续下一项")) { break }
                }
            }
            await refresh()
            if failed.isEmpty {
                if stop { leases[group.id] = nil }
                else if let space = WorkspaceStore.shared.list.first(where:{ $0.id == group.space }) { WorkspaceStore.shared.apply(space) }
                message = stop ? "已停止本组独用的服务" : "服务组启动完成"
            } else { message = failed.joined(separator:" · ") }
        }
    }
}
