import AppKit
import ServiceManagement

@MainActor
final class FanController: ObservableObject {
    @Published private(set) var samples = [FanSample]()
    @Published private(set) var availability: SMAppService.Status = .notRegistered
    @Published private(set) var legacyHelper = false
    @Published private(set) var probeFailed = false
    var canRefreshHelper: Bool { legacyHelper || probeFailed }
    @Published private(set) var active = false
    @Published private(set) var busy = false
    @Published private(set) var message: String? {
        // 新的服务或恢复提示不得被上一条温度告警的自动清除逻辑覆盖。
        didSet { thermalWarning = nil }
    }
    private var thermalWarning: ThermalWarning?
    private var observedSensors = Set<String>()
    var supported: Bool { samples.map(\.index) == [0, 1] }
    private(set) lazy var hasHelper = FanIPC.bundledHelperIsValid(in: Bundle.main.bundleURL)
    var onRefresh: (() -> Void)?

    private let service = SMAppService.daemon(plistName: FanIPC.helper + ".plist")
    private var connection: NSXPCConnection?
    private var refreshingHelper = false
    private var pulse: Timer?
    private var timeout: DispatchWorkItem?
    private var request = 0
    private var generation = 0

    func update(_ fans: [FanSample]?, reading: ThermalReading) {
        samples = fans ?? []
        checkStatus()
        if !refreshingHelper && (active || busy) && (!supported || availability != .enabled) {
            end("调速条件发生变化，已断开连接。请核实风扇是否恢复系统自动。")
        }
        guard supported else { return }
        let check = FanThermalCheck(reading, state: ProcessInfo.processInfo.thermalState,
                                    required: active || thermalWarning != nil ? observedSensors : [],
                                    enforceManualLimit: thermalWarning?.enforceManualLimit == true)
        if let failure = check.failure {
            if let warning = thermalWarning {
                let text = warning.text(for: failure)
                if message != text {
                    message = text
                    thermalWarning = warning
                }
            }
        } else {
            observedSensors = check.sensors
            if thermalWarning != nil && FanControlCore.manualMask(samples) == 0 {
                message = nil
            }
        }
    }

    private struct ThermalWarning {
        let wasActive: Bool
        let enforceManualLimit: Bool

        func text(for failure: FanResult) -> String {
            let reason: String
            switch failure {
            case .manualLimit: reason = "CPU 或 GPU 温度已达手动调速上限（\(FanThermalCheck.manualLimit)°C）"
            case .thermalPressure: reason = "系统热压力过高"
            default: reason = "CPU 或 GPU 温度读数不完整"
            }
            return reason + (wasActive ? "，已恢复系统自动调速。" : "，未应用目标转速。")
        }
    }

    private func checkStatus() {
        let status = service.status
        if availability != status {
            availability = status
            if status == .enabled || status == .requiresApproval { message = nil }
            if status != .enabled {
                probeFailed = false
                legacyHelper = false
            }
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
            message = "系统尚未识别调速服务，请确认\(AppBrand.name)已安装到「应用程序」，再重试。"
        }
    }

    func unregister() {
        guard !busy, !active, connection == nil,
              FanControlCore.manualMask(samples) == 0 else {
            message = "请先恢复系统自动调速。"
            return
        }
        do { try service.unregister(); message = nil }
        catch { message = "无法取消调速服务。\(error.localizedDescription)" }
        checkStatus()
    }

    // 旧服务可能还驻留在内存里。仅在握手失败且用户同意后更新，不重放原请求。
    func refreshHelper() {
        checkStatus()
        guard canRefreshHelper, !active, !busy, connection == nil, availability == .enabled else { return }
        guard FanIPC.bundledHelperIsValid(in: Bundle.main.bundleURL) else {
            message = "无法验证调速服务签名，请重新安装\(AppBrand.name)。"
            return
        }
        refreshingHelper = true
        busy = true
        message = nil
        Task { @MainActor in
            defer {
                refreshingHelper = false
                busy = false
                checkStatus()
                onRefresh?()
            }
            do {
                try await service.unregister()
                // 系统可能稍后才移除旧的启动约束。等注销稳定后再注册，不能把短暂的 enabled 当作可用。
                try await Task.sleep(for: .seconds(2))
                guard service.status == .notRegistered || service.status == .notFound else {
                    message = "系统尚未完成注销，请稍后核对调速服务。"
                    return
                }
                legacyHelper = false
                probeFailed = false
                try service.register()
            } catch {
                switch service.status {
                case .requiresApproval: break
                case .notRegistered, .notFound:
                    message = "调速服务尚未注册，请点「授权调速服务」继续。"
                default:
                    message = "无法更新调速服务。\(error.localizedDescription)"
                }
            }
        }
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
        guard active || FanControlCore.manualMask(samples) == 0 else {
            message = "检测到手动模式，请先恢复系统自动。"
            return
        }
        begin(.set(targets))
    }

    func recover(mask: Int32) {
        checkStatus()
        guard !active, !busy, availability == .enabled, connection == nil else { return }
        guard mask != 0, FanControlCore.manualMask(samples) == mask else {
            message = "风扇模式已变化，请重新确认。"
            return
        }
        begin(.recover(mask))
    }

    // 只验证连接和版本，不创建调速会话，不发送任何模式或目标。
    func checkHelper() {
        checkStatus()
        guard availability == .enabled, !legacyHelper, !busy, !active, connection == nil, connect() else { return }
        message = nil
        send(.probe(nil))
    }

    private func begin(_ action: Action) {
        let first = connection == nil
        guard !legacyHelper, !refreshingHelper, connect() else { return }
        message = nil
        send(first ? .probe(action) : action)
    }

    func restore() {
        guard active, !busy, connection != nil else { return }
        send(.restore)
    }

    func stop() {
        // 在退出、锁屏、休眠和关闭监控时断开。服务会在连接失效或心跳超时后独立恢复。
        end(nil)
        observedSensors.removeAll()
        if !samples.isEmpty { samples = [] }
    }

    private enum Action {
        indirect case probe(Action?)
        case set([Int]), heartbeat, restore, recover(Int32)
    }

    private func send(_ action: Action) {
        guard let connection else { return }
        request &+= 1
        let ticket = request
        switch action {
        case .heartbeat: break
        case .probe, .set, .restore, .recover: busy = true
        }
        timeout?.cancel()
        let fail = DispatchWorkItem { [weak self] in
            guard let self, self.request == ticket else { return }
            if case .probe = action {
                self.end("调速服务未响应。请检查后台授权后重试，若仍失败可在设置中更新调速服务。")
                self.probeFailed = true
            } else {
                self.end("调速服务没有回应。请核对后台服务和风扇模式。")
            }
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
                if case .probe(let next) = action {
                    self.probeFailed = false
                    if result == .ready {
                        self.legacyHelper = false
                        if let next { self.send(next) }
                        else { self.end("调速服务连接正常。") }
                    } else if result == .occupied {
                        self.handle(result)
                    } else {
                        self.end(nil)
                        self.legacyHelper = true
                    }
                    return
                }
                if case .recover = action, result == .restoreFailed || result == .moved {
                    self.end(result == .moved ? "风扇模式已变化，请重新确认。"
                             : "未确认已恢复系统自动。请退出其他调速工具后重试，若仍失败请重启 Mac。")
                    return
                }
                self.handle(result)
                if case .set = action, result == .applied { self.onRefresh?() }
            }
        }
        switch action {
        case .set(let values): remote.apply(left: Int32(values[0]), right: Int32(values[1]), reply: reply)
        case .heartbeat, .probe: remote.heartbeat(reply: reply)
        case .recover(let mask): remote.recover(mask: mask, reply: reply)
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
        case .ready: end("调速服务响应异常，请重试。")
        case .occupied: end("调速服务正忙或风扇仍处于手动模式，请稍后核对。")
        case .manualLimit, .thermalPressure, .missingSensors:
            let warning = ThermalWarning(wasActive: active, enforceManualLimit: result == .manualLimit)
            end(warning.text(for: result))
            thermalWarning = warning
        case .hot:
            end("旧版调速服务触发温度保护，请先更新调速服务。")
            legacyHelper = true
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
        // 调速面板在监控关闭后仍然挂载，避免重复发布未变化的状态。
        if busy != refreshingHelper { busy = refreshingHelper }
        if active { active = false }
        if message != reason { message = reason }
        if link != nil { onRefresh?() }
    }
}
