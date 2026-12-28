import Foundation
import Testing
@testable import WindowPeek

// 独立的模拟设备，不连接 AppleSMC，也不注册或启动后台服务。
private final class SimulatedFans: FanHardware {
    var modes = [0, 0]
    var targets = [2300, 2500]
    var actual = [2300, 2500]
    var writes = 0
    var hot = false
    var sensorCount = 12
    var failedTarget: Int?
    var rejectRestore = false
    var missing = false
    var ignoreWrite = false
    var now = ContinuousClock.now
    var pressure = ProcessInfo.ThermalState.nominal
    let owner = UUID()
    lazy var service = FanControlCore(hardware: self, clock: { [unowned self] in now },
                                      thermal: { [unowned self] in pressure })

    func read() -> ThermalReading {
        .init(fans: [], sensors: (0..<sensorCount).map {
            .init(name: "区\($0)", celsius: hot && $0 == 0 ? 85 : 63, group: $0 < 10 ? "CPU" : "GPU")
        })
    }

    func fanSamples() -> [FanSample]? {
        guard !missing else { return nil }
        return (0...1).map { i in
            .init(index: i, current: Double(actual[i]), minimum: 1200, maximum: i == 0 ? 5779 : 6241,
                  mode: modes[i], target: Double(targets[i]))
        }
    }

    func fanMode(_ index: Int) -> Int? { missing ? nil : modes[index] }

    func setManual(_ enabled: Bool, index: Int) -> Bool {
        writes += 1
        if !enabled && rejectRestore { return false }
        modes[index] = enabled ? 1 : 0
        return true
    }

    func setTarget(_ rpm: Int, index: Int) -> Bool {
        writes += 1
        guard failedTarget != index && modes[index] == 1 else { return false }
        if !ignoreWrite { targets[index] = rpm }
        return true
    }

    func enter() -> FanResult { service.apply([3200, 3600], from: owner) }
}

struct FanControlCoreTests {
    @Test func bothFansCanBeAdjustedThenReleased() {
        let device = SimulatedFans()
        #expect(device.enter() == .applied)
        #expect(device.modes == [1, 1])
        #expect(device.targets == [3200, 3600])
        #expect(device.service.apply([5779, 6241], from: device.owner) == .applied)
        #expect(device.targets == [5779, 6241])
        #expect(device.service.apply([1800, 2000], from: device.owner) == .applied)
        #expect(device.service.disconnect(device.owner) == .restored)
        #expect(device.modes == [0, 0])
    }

    @Test func rejectsOutOfRangeUnderCoolingAndOtherTools() {
        let device = SimulatedFans()
        for values in [[2300], [5779, 6242], [6000, 2500], [-1, 0], [1200, 1200], [Int.max, Int.min]] {
            #expect(device.service.apply(values, from: device.owner) == .range)
        }
        device.modes = [0, 1]
        #expect(device.enter() == .occupied)
        #expect(device.writes == 0)
        #expect(device.modes == [0, 1])
    }

    @Test func incompleteTemperatureOrPressureRejectsControl() {
        let device = SimulatedFans()
        device.sensorCount = 11
        #expect(device.enter() == .hot)
        device.sensorCount = 12
        device.pressure = .serious
        #expect(device.enter() == .hot)
        device.pressure = .nominal
        #expect(device.enter() == .applied)
        device.hot = true
        #expect(device.service.watch() == .hot)
        #expect(device.modes == [0, 0])
    }

    @Test func partialWritesAndBadReadbackRollBothFansBack() {
        for index in 0...1 {
            let device = SimulatedFans()
            device.failedTarget = index
            #expect(device.enter() == .hardware)
            #expect(device.modes == [0, 0])
        }
        let device = SimulatedFans()
        device.ignoreWrite = true
        #expect(device.enter() == .hardware)
        #expect(!device.service.controlling)
        #expect(device.modes == [0, 0])
    }

    @Test func failedReleaseRetainsResponsibilityUntilVerified() {
        let device = SimulatedFans()
        #expect(device.enter() == .applied)
        device.rejectRestore = true
        #expect(device.service.disconnect(device.owner) == .restoreFailed)
        #expect(device.service.controlling)
        device.rejectRestore = false
        device.missing = true
        #expect(device.service.watch() == .restoreFailed)
        device.missing = false
        #expect(device.service.watch() == .restored)
        #expect(!device.service.controlling)
        #expect(device.modes == [0, 0])
    }

    @Test func leasesExpireAndCannotBeRenewedByOthers() {
        let device = SimulatedFans()
        #expect(device.enter() == .applied)
        device.now += .seconds(6)
        #expect(device.service.heartbeat(device.owner) == .applied)
        device.now += .seconds(3)
        #expect(device.service.heartbeat(UUID()) == .occupied)
        #expect(device.service.disconnect(UUID()) == .occupied)
        #expect(device.service.apply([3200, 3600], from: UUID()) == .occupied)
        device.now += .seconds(6)
        #expect(device.service.watch() == .expired)
        #expect(device.service.heartbeat(device.owner) == .expired)
        #expect(device.modes == [0, 0])
    }

    @Test func reapplyingDoesNotMaskAStalledFan() {
        let device = SimulatedFans()
        device.actual[0] = 0
        #expect(device.enter() == .applied)
        device.now += .seconds(5)
        #expect(device.enter() == .applied)
        device.now += .seconds(5)
        #expect(device.service.watch() == .hardware)
        #expect(device.modes == [0, 0])
    }

    @Test func stallOrChangedTargetYieldsToSystem() {
        let device = SimulatedFans()
        #expect(device.enter() == .applied)
        device.actual[0] = 0
        device.now += .seconds(5)
        #expect(device.service.watch() == .applied)
        #expect(device.service.heartbeat(device.owner) == .applied)
        device.now += .seconds(5)
        #expect(device.service.watch() == .hardware)
        #expect(device.modes == [0, 0])
        #expect(device.enter() == .applied)
        device.targets[1] = 2400
        #expect(device.service.watch() == .moved)
        #expect(device.modes == [0, 0])
    }
}
