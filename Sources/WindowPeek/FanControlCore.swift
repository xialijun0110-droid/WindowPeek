import Foundation

enum FanResult: Int32 {
    case applied, restored, unsupported, occupied, range, hot, hardware, expired, restoreFailed, moved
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
    private var owner: UUID?
    private var touched = Set<Int>()
    private var targets = [Int]()
    private var deadline: ContinuousClock.Instant?
    private var releaseReason: FanResult = .restored
    private var sensors = Set<String>()
    private var lowSince = [Int: ContinuousClock.Instant]()
    var controlling: Bool { !touched.isEmpty }

    init(hardware: FanHardware, clock: @escaping () -> ContinuousClock.Instant = { .now },
         thermal: @escaping () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }) {
        self.hardware = hardware
        self.clock = clock
        self.thermal = thermal
    }

    private func canControl() -> Bool {
        let state = thermal()
        guard state == .nominal || state == .fair else { return false }
        let readings = hardware.read().sensors.filter { $0.group == "CPU" || $0.group == "GPU" }
        let available = Set(readings.map(\.name))
        guard readings.filter({ $0.group == "CPU" }).count == 10,
              readings.filter({ $0.group == "GPU" }).count >= 2,
              readings.allSatisfy({ $0.celsius > 0 && $0.celsius < 85 }),
              sensors.isSubset(of: available) else { return false }
        sensors = available
        return true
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

    func apply(_ values: [Int], from client: UUID) -> FanResult {
        guard owner == nil || owner == client else { return .occupied }
        if controlling {
            let state = watch()
            guard state == .applied else { return state }
        }
        guard let fans = hardware.fanSamples(), fans.map(\.index) == [0, 1] else {
            return controlling ? release(.hardware) : .unsupported
        }
        if !controlling {
            guard fans.allSatisfy({ $0.mode == 0 }) else { return .occupied }
            sensors.removeAll()
        } else if !matches(fans) { return release(.moved) }
        guard Self.valid(values, fans: fans, initial: !controlling) else { return .range }
        guard canControl() else { return release(.hot) }
        owner = client
        for i in fans.indices {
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
        guard let deadline else { return release(releaseReason) }
        guard deadline > clock() else { return release(.expired) }
        guard canControl() else { return release(.hot) }
        guard let fans = hardware.fanSamples() else { return release(.hardware) }
        guard matches(fans) else { return release(.moved) }
        if stalled(fans) { return release(.hardware) }
        return .applied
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

    @discardableResult func disconnect(_ client: UUID) -> FanResult {
        guard owner == client else { return owner == nil ? .restored : .occupied }
        return release(.restored)
    }

    @discardableResult func release(_ reason: FanResult) -> FanResult {
        deadline = nil
        releaseReason = reason
        // 不覆盖未接管的风扇。只有逐只读回自动模式，才能宣告已恢复。
        for i in touched.sorted() {
            _ = hardware.setManual(false, index: i)
            if hardware.fanMode(i) == 0 { touched.remove(i) }
        }
        guard touched.isEmpty else { return .restoreFailed }
        owner = nil
        targets = []
        lowSince.removeAll()
        sensors.removeAll()
        return reason
    }
}
