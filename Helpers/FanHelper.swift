import Foundation

// 同一时刻只允许前台登录用户的一个林夕实例持有调速权。
private func consoleUser() -> uid_t? {
    var detail = stat()
    guard stat("/dev/console", &detail) == 0, detail.st_uid > 0 else { return nil }
    return detail.st_uid
}

private final class Session: NSObject, FanService {
    private let id = UUID()
    private let user: uid_t
    private let core: FanControlCore
    private var closed = false
    private var prepared = false

    init(user: uid_t, core: FanControlCore) {
        self.user = user
        self.core = core
    }

    func apply(left: Int32, right: Int32, reply: @escaping (Int32) -> Void) {
        DispatchQueue.main.async {
            guard self.allowed, self.prepared else { reply(FanResult.expired.rawValue); return }
            reply(self.core.apply([Int(left), Int(right)], from: self.id).rawValue)
        }
    }

    func heartbeat(reply: @escaping (Int32) -> Void) {
        DispatchQueue.main.async {
            guard self.allowed else {
                reply(self.prepared ? FanResult.expired.rawValue : FanResult.occupied.rawValue)
                return
            }
            // 复用旧版已有的心跳接口握手，避免新客户端向旧服务发送不支持的操作。
            if !self.prepared {
                guard !self.core.controlling else { reply(FanResult.occupied.rawValue); return }
                self.prepared = true
                reply(FanResult.ready.rawValue)
                return
            }
            reply(self.core.heartbeat(self.id).rawValue)
        }
    }

    func recover(mask: Int32, reply: @escaping (Int32) -> Void) {
        DispatchQueue.main.async {
            guard self.allowed, self.prepared else { reply(FanResult.expired.rawValue); return }
            reply(self.core.recover(mask: mask).rawValue)
        }
    }

    func restore(reply: @escaping (Int32) -> Void) {
        DispatchQueue.main.async { reply(self.core.disconnect(self.id).rawValue) }
    }

    private var allowed: Bool {
        if !closed, user == consoleUser() { return true }
        close()
        return false
    }

    func close() {
        guard !closed else { return }
        closed = true
        core.disconnect(id)
    }
}

@main private final class FanHelper: NSObject, NSXPCListenerDelegate {
    private let core = FanControlCore(hardware: ThermalReader())
    private let requirement: String
    private var terminating = false

    init(requirement: String) { self.requirement = requirement }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let user = consoleUser(), connection.effectiveUserIdentifier == user else { return false }
        connection.setCodeSigningRequirement(requirement)
        let session = Session(user: user, core: core)
        connection.exportedInterface = NSXPCInterface(with: FanService.self)
        connection.exportedObject = session
        connection.invalidationHandler = { DispatchQueue.main.async { session.close() } }
        connection.interruptionHandler = { DispatchQueue.main.async { session.close() } }
        connection.resume()
        return true
    }

    static func main() {
        guard geteuid() == 0, let requirement = FanIPC.peerRequirement(helper: false) else { exit(1) }
        let service = FanHelper(requirement: requirement)
        let listener = NSXPCListener(machServiceName: FanIPC.helper)
        listener.delegate = service
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler {
            service.core.watch()
            if service.terminating && !service.core.controlling { exit(0) }
        }
        timer.resume()
        // 热压力变化时立即复查，仍保留每秒巡检。所有硬件访问都在同一串行队列。
        let thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil
        ) { _ in
            DispatchQueue.main.async { service.core.watch() }
        }
        signal(SIGTERM, SIG_IGN)
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        stop.setEventHandler {
            listener.invalidate()
            service.terminating = true
            service.core.release(.restored)
            if !service.core.controlling { exit(0) }
        }
        stop.resume()
        listener.resume()
        withExtendedLifetime((timer, stop, listener, service, thermalObserver)) { dispatchMain() }
    }
}
