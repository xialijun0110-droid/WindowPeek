import Foundation

enum FanResult: Int32 {
    case applied, restored, unsupported, occupied, range, hot, hardware, expired, restoreFailed, moved, ready
    // XPC 旧服务用 hot 表示所有温度异常。新状态只在末尾追加，保留原有编号。
    case manualLimit, thermalPressure, missingSensors
}

struct FanThermalCheck {
    static let manualLimit = 85
    let sensors: Set<String>
    let failure: FanResult?

    init(_ reading: ThermalReading, state: ProcessInfo.ThermalState,
         required: Set<String>, enforceManualLimit: Bool) {
        let zones = reading.sensors.filter { $0.group == "CPU" || $0.group == "GPU" }
        sensors = Set(zones.map(\.name))
        guard state == .nominal || state == .fair else {
            failure = .thermalPressure
            return
        }
        guard zones.filter({ $0.group == "CPU" }).count == 10,
              zones.filter({ $0.group == "GPU" }).count >= 2,
              sensors.count == zones.count, required.isSubset(of: sensors),
              zones.allSatisfy({ ThermalReader.validTemperature($0.celsius) }) else {
            failure = .missingSensors
            return
        }
        failure = enforceManualLimit && zones.contains { $0.celsius >= Double(Self.manualLimit) } ? .manualLimit : nil
    }
}

protocol FanHardware: AnyObject {
    func fanSamples() -> [FanSample]?
    func read() -> ThermalReading
    func fanMode(_ index: Int) -> Int?
    func setManual(_ enabled: Bool, index: Int) -> Bool
    func setTarget(_ rpm: Int, index: Int) -> Bool
}

#if FAN_HELPER
extension ThermalReader: FanHardware {}
#endif

// 整个会话只在服务端的串行队列上访问。收到的数字从不直接作为设备寄存器值。
final class FanControlCore {
    private let hardware: FanHardware
    private let clock: () -> ContinuousClock.Instant
    private let thermal: () -> ProcessInfo.ThermalState
    private let wait: () -> Void
    private var owner: UUID?
    private var touched = Set<Int>()
    private var targets = [Int]()
    private var deadline: ContinuousClock.Instant?
    private var releaseReason: FanResult = .restored
    private var sensors = Set<String>()
    private var lowSince = [Int: ContinuousClock.Instant]()
    var controlling: Bool { !touched.isEmpty }

    init(hardware: FanHardware, clock: @escaping () -> ContinuousClock.Instant = { .now },
         thermal: @escaping () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState },
         wait: @escaping () -> Void = { Thread.sleep(forTimeInterval: 0.08) }) {
        self.wait = wait
        self.hardware = hardware
        self.clock = clock
        self.thermal = thermal
    }

    static func valid(_ request: [Int], fans: [FanSample], initial: Bool) -> Bool {
        guard fans.map(\.index) == [0, 1], request.count == 2 else { return false }
        return zip(request, fans).allSatisfy { rpm, fan in
            let value = Double(rpm)
            return fan.minimum > 0 && fan.maximum <= 20000 &&
                value >= fan.minimum && value <= fan.maximum &&
                (!initial || value >= min(fan.maximum.rounded(.down), max(fan.current - 80, fan.target)))
        }
    }

    private func matches(_ samples: [FanSample]) -> Bool {
        samples.map(\.index) == [0, 1] && targets.count == 2 &&
            zip(samples, targets).allSatisfy { $0.mode == 1 && abs($0.target - Double($1)) <= 1 }
    }

    // 申请、换挡和巡检共用同一套保护。换挡时按将要写入的转速判断，
    // 避免先用旧的低速目标拒绝升至最大。无效请求仍要检查当前会话。
    private func check(request: [Int]? = nil) -> FanResult {
        if controlling {
            // 恢复重试只需要读取风扇模式。部分传感器掉线时也不能中断重试。
            guard let deadline else { return release(releaseReason) }
            guard deadline > clock() else { return release(.expired) }
        }
        guard let fans = hardware.fanSamples(), fans.map(\.index) == [0, 1] else {
            return controlling ? release(.hardware) : .unsupported
        }
        if controlling {
            guard matches(fans) else { return release(.moved) }
            if stalled(fans) { return release(.hardware) }
        } else {
            guard fans.allSatisfy({ $0.mode == 0 }) else { return .occupied }
            sensors.removeAll()
        }
        let next = request ?? targets
        let valid = Self.valid(next, fans: fans, initial: !controlling)
        guard valid || controlling else { return .range }
        if !valid && request == nil { return release(.hardware) }
        // 仅双侧精确匹配硬件上限才是最大档。不能使用回读时允许的 1 RPM 误差。
        let atMaximum = zip(valid ? next : targets, fans).allSatisfy { Double($0) == $1.maximum }
        let temperatures = FanThermalCheck(hardware.read(), state: thermal(), required: sensors,
                                           enforceManualLimit: !atMaximum)
        if let failure = temperatures.failure { return release(failure) }
        sensors = temperatures.sensors
        return valid ? .applied : .range
    }

    func apply(_ values: [Int], from client: UUID) -> FanResult {
        guard owner == nil || owner == client else { return .occupied }
        let result = check(request: values)
        guard result == .applied else { return result }
        owner = client
        for i in values.indices {
            // 即使切换命令报错也可能已部分生效，先记录恢复责任。
            if !touched.contains(i) {
                touched.insert(i)
                guard hardware.setManual(true, index: i) else { return release(.hardware) }
            }
            guard hardware.setTarget(values[i], index: i) else { return release(.hardware) }
        }
        targets = values
        guard let actual = hardware.fanSamples(), matches(actual) else { return release(.hardware) }
        if stalled(actual) { return release(.hardware) }
        deadline = clock() + .seconds(8)
        return .applied
    }

    func heartbeat(_ client: UUID) -> FanResult {
        guard owner == client else { return owner == nil ? releaseReason : .occupied }
        guard let deadline, deadline > clock() else { return release(.expired) }
        self.deadline = clock() + .seconds(8)
        return .applied
    }

    @discardableResult func watch() -> FanResult {
        guard controlling else { return releaseReason }
        return check()
    }

    // 单独记录每只风扇连续低转速的时间。重复应用不能延长保护窗口。
    private func stalled(_ fans: [FanSample]) -> Bool {
        let now = clock()
        for fan in fans {
            if fan.current < fan.target * 0.75 {
                let since = lowSince[fan.index] ?? now
                lowSince[fan.index] = since
                if now - since > .seconds(8) { return true }
            } else { lowSince.removeValue(forKey: fan.index) }
        }
        return false
    }

    static func manualMask(_ fans: [FanSample]) -> Int32? {
        guard fans.map(\.index) == [0, 1], fans.allSatisfy({ $0.mode == 0 || $0.mode == 1 }) else { return nil }
        return Int32(fans[0].mode | (fans[1].mode << 1))
    }

    // 仅在用户确认后执行一次。未知来源的手动模式不会成为本服务的调速会话。
    func recover(mask: Int32) -> FanResult {
        guard (1...3).contains(mask) else { return .range }
        guard owner == nil, !controlling else { return .occupied }
        guard let fans = hardware.fanSamples(), let current = Self.manualMask(fans) else { return .unsupported }
        guard current == mask || current == 0 else { return .moved }
        for fan in fans where fan.mode == 1 {
            _ = hardware.setManual(false, index: fan.index)
        }
        return unconfirmed([0, 1]).isEmpty ? .restored : .restoreFailed
    }

    // 硬件回读可能滞后。只在独立服务的串行队列短暂等待，不阻塞应用界面。
    private func unconfirmed(_ indices: Set<Int>) -> Set<Int> {
        guard !indices.isEmpty else { return [] }
        var stable = [Int: Int]()
        for attempt in 0..<6 {
            if attempt > 0 { wait() }
            for i in indices {
                stable[i] = hardware.fanMode(i) == 0 ? stable[i, default: 0] + 1 : 0
            }
            if indices.allSatisfy({ stable[$0, default: 0] >= 3 }) { return [] }
        }
        return indices.filter { stable[$0, default: 0] < 3 }
    }

    @discardableResult func disconnect(_ client: UUID) -> FanResult {
        guard let owner else {
            guard let fans = hardware.fanSamples(), let mask = Self.manualMask(fans) else { return .unsupported }
            return mask == 0 ? .restored : .occupied
        }
        guard owner == client else { return .occupied }
        return release(.restored)
    }

    @discardableResult func release(_ reason: FanResult) -> FanResult {
        deadline = nil
        releaseReason = reason
        // 不覆盖未接管的风扇。只有逐只读回自动模式，才能宣告已恢复。
        for i in touched.sorted() {
            _ = hardware.setManual(false, index: i)
        }
        touched = unconfirmed(touched)
        guard touched.isEmpty else { return .restoreFailed }
        owner = nil
        targets = []
        lowSince.removeAll()
        sensors.removeAll()
        return reason
    }
}
