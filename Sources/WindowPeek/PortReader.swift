import AppKit
import Darwin

struct LocalPort: Identifiable, Hashable, Sendable {
    let number: UInt16
    let transport: String
    let address: String
    let pid: Int32
    let start: UInt64
    let command: String
    var key: String { "\(transport)/\(number)" }
    var id: String { "\(key)/\(pid)/\(start)" }
    var online: Bool { pid > 0 }
    var url: URL? {
        guard online, transport == "TCP" else { return nil }
        let host = ["*", "0.0.0.0", "[::]", "[::0]"].contains(address) ? "localhost" : address
        guard host == "localhost" || host.allSatisfy({ "0123456789abcdefABCDEF.:[]".contains($0) }) else { return nil }
        return URL(string: "\([443, 8443].contains(number) ? "https" : "http")://\(host):\(number)")
    }

    static func favorites(_ ports: [Self], names: [String: String]) -> [Self] {
        let saved = ports.filter { names[$0.key] != nil }
        let missing = names.keys.compactMap { key -> Self? in
            let parts = key.split(separator: "/")
            guard parts.count == 2, let number = UInt16(parts[1]), !saved.contains(where: { $0.key == key }) else { return nil }
            return Self(number: number, transport: String(parts[0]), address: "", pid: 0, start: 0, command: "")
        }
        return (saved + missing).sorted { ($0.number, $0.pid) < ($1.number, $1.pid) }
    }
}

enum PortReader {
    enum Failure: LocalizedError {
        case read, changed, refused
        var errorDescription: String? {
            switch self {
            case .read: "无法读取本机端口，请重试。"
            case .changed: "进程或监听端口已变化，本次操作已取消。"
            case .refused: "此进程受保护或不允许操作，请在原应用中停止。"
            }
        }
    }

    // 只查本机套接字，不发起网络请求。按同一进程的协议和端口合并 IPv4/IPv6。
    static func parse(_ output: String, start: (Int32) -> UInt64?) -> [LocalPort] {
        var pid: Int32 = 0, name = "", proto = ""
        var seen = Set<String>(), list = [LocalPort]()
        var birth: UInt64 = 0
        for row in output.split(separator: "\n") {
            let field = row.dropFirst()
            switch row.first {
            case "p":
                pid = Int32(field) ?? 0
                birth = start(pid) ?? 0
                name = ""; proto = ""
            case "c": name = String(field)
            case "P": proto = String(field)
            case "n":
                guard pid > 0, ["TCP","UDP"].contains(proto), !field.contains("->"),
                      let split = field.lastIndex(of: ":"), let number = UInt16(field[field.index(after: split)...]),
                      number > 0, seen.insert("\(pid)/\(proto)/\(number)").inserted else { continue }
                list.append(LocalPort(number: number, transport: proto, address: String(field[..<split]),
                                      pid: pid, start: birth, command: name))
            default: continue
            }
        }
        return list.sorted { ($0.number, $0.transport, $0.pid) < ($1.number, $1.transport, $1.pid) }
    }

    static func read() throws -> [LocalPort] {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-w", "-iTCP", "-sTCP:LISTEN", "-iUDP", "-FpcPn"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            if process.isRunning { process.terminate() }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, [0,1].contains(process.terminationStatus),
              !data.isEmpty || process.terminationStatus == 0 else { throw Failure.read }
        return parse(String(decoding: data, as: UTF8.self), start: MemoryReader.startTime)
    }

    static func path(_ pid: Int32) -> String? {
        var chars = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &chars, UInt32(chars.count)) > 0 ? String(cString: chars) : nil
    }

    // 停止仅限当前用户直接拥有的开发服务。没有可核验身份的记录、系统组件和 IDE 本身均只读。
    static func canStop(_ port: LocalPort) -> Bool {
        let uid = getuid()
        guard uid != 0, uid == geteuid(), port.pid > 1, port.pid != getpid(), port.start != 0,
              let file = path(port.pid), !file.hasPrefix("/System/"), !file.hasPrefix("/usr/libexec/"),
              ["java","node","deno","bun","ruby","python","python3","php","redis-server","uvicorn","vite"]
                .contains(URL(fileURLWithPath: file).lastPathComponent.lowercased()) else { return false }
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        return proc_pidinfo(port.pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size
            && info.pbsi_pid == port.pid && info.pbsi_ruid == uid && info.pbsi_uid == uid && info.pbsi_svuid == uid
            && info.pbsi_flags & UInt32(PROC_FLAG_SYSTEM | PROC_FLAG_INEXIT) == 0
            && MemoryReader.startTime(port.pid) == port.start
    }

    static func stop(_ port: LocalPort, related: Set<LocalPort>) throws {
        let current = try read().filter { $0.pid == port.pid }
        guard current.contains(port), Set(current) == related else { throw Failure.changed }
        guard canStop(port), Darwin.kill(port.pid, SIGTERM) == 0 else { throw Failure.refused }
    }
}
