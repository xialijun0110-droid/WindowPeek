import AppKit
import ServiceManagement

@MainActor
final class FanController: ObservableObject {
    @Published private(set) var samples = [FanSample]()
    @Published private(set) var availability: SMAppService.Status = .notRegistered
    @Published private(set) var active = false
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    var supported: Bool { samples.map(\.index) == [0, 1] }
    private(set) lazy var hasHelper = FanIPC.bundledHelperIsValid(in: Bundle.main.bundleURL)
    var onRefresh: (() -> Void)?

    private let service = SMAppService.daemon(plistName: FanIPC.helper + ".plist")
    private var connection: NSXPCConnection?
    private var pulse: Timer?
    private var timeout: DispatchWorkItem?
    private var request = 0
    private var generation = 0

    func update(_ fans: [FanSample]?) {
        samples = fans ?? []
        checkStatus()
        if (active || busy) && (!supported || availability != .enabled) {
            end("调速条件发生变化，已断开连接。请核实风扇是否恢复系统自动。")
        }
    }

    private func checkStatus() {
        let status = service.status
        if availability != status {
            availability = status
            if status == .enabled { message = nil }
        }
    }

    // 仅由设置里的授权按钮触发，启动与读取传感器都不会注册服务。
    func register() {
        checkStatus()
        guard supported, !busy, availability == .notRegistered || availability == .notFound else { return }
        guard FanIPC.bundledHelperIsValid(in: Bundle.main.bundleURL) else {
            message = "未找到签名有效的调速服务，请检查应用安装。"
            return
        }
        message = nil
        do { try service.register() }
        catch {
            if service.status != .requiresApproval {
                let detail = error as NSError
                message = "无法注册调速服务（\(detail.domain) \(detail.code)）。\(error.localizedDescription)"
            }
        }
        checkStatus()
        if availability == .notFound && message == nil {
            message = "系统尚未识别调速服务，请确认林夕已安装到「应用程序」，再重试。"
        }
    }

    func unregister() {
        guard !busy, !active, connection == nil,
              service.status == .requiresApproval || (supported && samples.allSatisfy({ $0.mode == 0 })) else {
            message = "请先恢复系统自动调速。"
            return
        }
        do { try service.unregister(); message = nil }
        catch { message = "无法取消调速服务。\(error.localizedDescription)" }
        checkStatus()
    }

    func openApproval() { SMAppService.openSystemSettingsLoginItems() }

    private func connect() -> Bool {
        if connection != nil { return true }
        guard let rule = FanIPC.peerRequirement(helper: true) else {
            message = "无法核验调速服务签名，请使用正式安装包。"
            return false
        }
        let link = NSXPCConnection(machServiceName: FanIPC.helper, options: .privileged)
        link.remoteObjectInterface = NSXPCInterface(with: FanService.self)
        link.setCodeSigningRequirement(rule)
        generation &+= 1
        let session = generation
        let disconnect: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == session, self.connection != nil else { return }
                self.end("与调速服务断开连接。请核实风扇模式，必要时重启 Mac。")
            }
        }
        link.invalidationHandler = disconnect
        link.interruptionHandler = disconnect
        connection = link
        link.resume()
        return true
    }

    func apply(_ targets: [Int]) {
        guard !busy else { return }
        checkStatus()
        guard supported, availability == .enabled else { message = "请先在设置中授权调速服务。"; return }
        guard FanControlCore.valid(targets, fans: samples, initial: !active) else {
            message = "请在硬件范围内设置。首次调速请把目标提高到当前转速以上。"
            return
        }
        guard connect() else { return }
        message = nil
        send(.set(targets))
    }

    func restore() {
        guard connection != nil else { return }
        send(.restore)
    }

    func stop() {
        // 在退出、锁屏、休眠和关闭监控时断开。服务会在连接失效或心跳超时后独立恢复。
        end(nil)
        samples = []
    }

    private enum Action { case set([Int]), heartbeat, restore }

    private func send(_ action: Action) {
        guard let connection else { return }
        request &+= 1
        let ticket = request
        switch action {
        case .heartbeat: break
        case .set, .restore: busy = true
        }
        timeout?.cancel()
        let fail = DispatchWorkItem { [weak self] in
            guard let self, self.request == ticket else { return }
            self.end("调速服务没有回应。请核对后台服务和风扇模式。")
        }
        timeout = fail
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: fail)
        let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.request == ticket else { return }
                self.end("无法与调速服务通信。请检查授权及风扇模式。")
            }
        }
        guard let remote = proxy as? FanService else { end("调速服务不可用。"); return }
        let reply: (Int32) -> Void = { [weak self] code in
            DispatchQueue.main.async {
                guard let self, self.request == ticket else { return }
                self.timeout?.cancel()
                self.timeout = nil
                self.busy = false
                let result = FanResult(rawValue: code) ?? .hardware
                self.handle(result)
                if case .set = action, result == .applied { self.onRefresh?() }
            }
        }
        switch action {
        case .set(let values): remote.apply(left: Int32(values[0]), right: Int32(values[1]), reply: reply)
        case .heartbeat: remote.heartbeat(reply: reply)
        case .restore: remote.restore(reply: reply)
        }
    }

    private func handle(_ result: FanResult) {
        switch result {
        case .applied:
            if !active { active = true }
            message = nil
            if pulse == nil {
                let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.active, self.timeout == nil else { return }
                        self.send(.heartbeat)
                    }
                }
                pulse = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        case .restored: end(nil)
        case .range:
            if !active { end(nil) }
            message = "当前转速已变化，请提高目标转速再试。"
        case .occupied: end("已有其他应用在调速，请先恢复系统自动。")
        case .hot: end("温度偏高或温度读数不完整，已停止手动调速。")
        case .expired: end("连接超时，调速已停止。")
        case .unsupported: end("此设备未提供可用的调速接口。")
        case .hardware: end("风扇未确认目标转速，已停止调速。")
        case .moved: end("风扇模式或目标已改变，已停止调速。")
        case .restoreFailed:
            active = true
            pulse?.invalidate()
            pulse = nil
            message = "恢复系统调速尚未确认。服务正在重试，请点「恢复系统自动」复核。若持续失败，请重启 Mac。"
        }
    }

    private func end(_ reason: String?) {
        request &+= 1
        pulse?.invalidate()
        pulse = nil
        timeout?.cancel()
        timeout = nil
        let link = connection
        connection = nil
        link?.invalidate()
        busy = false
        active = false
        message = reason
        if link != nil { onRefresh?() }
    }
}
