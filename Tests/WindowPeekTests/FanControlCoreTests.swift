import Foundation
import Testing
@testable import WindowPeek

// 独立的模拟设备，不连接 AppleSMC，也不注册或启动后台服务。
private final class SimulatedFans: FanHardware {
    var modes = [0, 0]
    var targets = [2300, 2500]
    var actual = [2300, 2500]
    var writes = 0
    var restoreAttempts = [Int]()
    var onWait: (() -> Void)?
    var cpu = 63.0
    var gpu = 63.0
    var sensorCount = 12
    var failedTarget: Int?
    var rejectRestore = false
    var missing = false
    var ignoreWrite = false
    var now = ContinuousClock.now
    var pressure = ProcessInfo.ThermalState.nominal
    let owner = UUID()
    lazy var service = FanControlCore(hardware: self, clock: { [unowned self] in now },
                                      thermal: { [unowned self] in pressure },
                                      wait: { [unowned self] in onWait?() })

    func read() -> ThermalReading {
        // 单个温区偏高时，平均温度仍可能远低于保护阈值。
        .init(fans: [], sensors: (0..<sensorCount).map { index in
            let value = index == 0 ? cpu : (index == 10 ? gpu : 63)
            return .init(name: "区\(index)", celsius: value, group: index < 10 ? "CPU" : "GPU")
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
        if !enabled { restoreAttempts.append(index) }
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
    func maximum() -> FanResult { service.apply([5779, 6241], from: owner) }
}

struct FanControlCoreTests {
    @Test func recoveryOnlyRestoresTheConfirmedManualFans() {
        for mask: Int32 in [1, 2, 3] {
            let device = SimulatedFans()
            device.modes = [Int(mask & 1), Int((mask >> 1) & 1)]
            let manual = device.modes.indices.filter { device.modes[$0] == 1 }
            let targets = device.targets
            #expect(device.service.recover(mask: mask) == .restored)
            #expect(device.modes == [0, 0])
            #expect(device.restoreAttempts.sorted() == manual)
            #expect(device.writes == manual.count)
            #expect(device.targets == targets)
            #expect(!device.service.controlling)
            // 再次确认时两只已自动，不重复写入，也不占用下一个控制会话。
            #expect(device.service.recover(mask: mask) == .restored)
            #expect(device.writes == manual.count)
            #expect(device.service.apply([3200, 3600], from: UUID()) == .applied)
        }
    }

    @Test func invalidOrOutdatedRecoveryRequestsNeverWrite() {
        let device = SimulatedFans()
        device.modes = [1, 0]
        for mask: Int32 in [.min, -1, 0, 4, 5, .max] {
            #expect(device.service.recover(mask: mask) == .range)
        }
        #expect(device.service.recover(mask: 2) == .moved)
        #expect(device.service.recover(mask: 3) == .moved)
        device.modes = [1, 1]
        #expect(device.service.recover(mask: 1) == .moved)
        device.missing = true
        #expect(device.service.recover(mask: 3) == .unsupported)
        #expect(device.writes == 0)
        #expect(!device.service.controlling)
    }

    @Test func recoveryCannotInterruptAnOwnerOrPendingRelease() {
        let device = SimulatedFans()
        #expect(device.enter() == .applied)
        let writes = device.writes
        #expect(device.service.recover(mask: 3) == .occupied)
        #expect(device.writes == writes)
        device.rejectRestore = true
        #expect(device.service.disconnect(device.owner) == .restoreFailed)
        let pendingWrites = device.writes
        #expect(device.service.recover(mask: 3) == .occupied)
        #expect(device.writes == pendingWrites)
        #expect(device.service.controlling)
    }

    @Test func failedOneTimeRecoveryDoesNotGrantBackgroundControl() {
        let device = SimulatedFans()
        device.modes = [0, 1]
        #expect(device.service.disconnect(device.owner) == .occupied)
        #expect(device.writes == 0)
        device.rejectRestore = true
        #expect(device.service.recover(mask: 2) == .restoreFailed)
        #expect(device.restoreAttempts == [1])
        #expect(device.writes == 1)
        #expect(!device.service.controlling)
        device.rejectRestore = false
        device.service.watch()
        #expect(device.service.disconnect(device.owner) == .occupied)
        #expect(device.modes == [0, 1])
        #expect(device.writes == 1)
    }

    @Test func recoveryDoesNotTrustTwoTransientAutomaticReadings() {
        let device = SimulatedFans()
        device.modes = [1, 0]
        var waits = 0
        device.onWait = { [unowned device] in
            guard !device.restoreAttempts.isEmpty else { return }
            waits += 1
            if waits == 2 { device.modes[0] = 1 }
        }
        #expect(device.service.recover(mask: 1) == .restoreFailed)
        #expect((2...5).contains(waits))
        #expect(!device.service.controlling)
        device.service.watch()
        #expect(device.modes == [1, 0])
        #expect(device.writes == 1)
    }

    @Test func transientManualReadingRestartsTheThreeSampleConfirmation() {
        let device = SimulatedFans()
        device.modes = [1, 0]
        var waits = 0
        device.onWait = { [unowned device] in
            waits += 1
            // 六次读回为 0、0、1、0、0、0，最后一次才能确认恢复。
            device.modes[0] = waits == 2 ? 1 : 0
        }
        #expect(device.service.recover(mask: 1) == .restored)
        #expect(waits == 5)
        #expect(device.restoreAttempts == [0])
        #expect(device.writes == 1)
    }

    @Test func watchRetriesOnlyOwnedFansAfterDelayedRebound() {
        let device = SimulatedFans()
        // 左风扇已进入手动，但写目标失败；右风扇始终未被林夕接管。
        device.failedTarget = 0
        var waits = 0
        device.onWait = { [unowned device] in
            guard !device.restoreAttempts.isEmpty else { return }
            waits += 1
            if waits == 2 { device.modes[0] = 1 }
        }
        #expect(device.enter() == .restoreFailed)
        #expect((2...5).contains(waits))
        #expect(device.service.controlling)
        device.modes[1] = 1
        waits = 0
        device.onWait = { waits += 1 }
        device.service.watch()
        #expect(waits == 2)
        #expect(device.restoreAttempts == [0, 0])
        #expect(device.modes == [0, 1])
        #expect(!device.service.controlling)
    }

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
        #expect(device.enter() == .missingSensors)
        device.sensorCount = 12
        device.pressure = .serious
        #expect(device.enter() == .thermalPressure)
        device.pressure = .nominal
        #expect(device.enter() == .applied)
        device.cpu = 85
        #expect(device.service.watch() == .manualLimit)
        #expect(device.modes == [0, 0])
    }

    @Test func onlyBothHardwareMaximaCanRunAboveManualLimit() {
        let device = SimulatedFans()
        device.cpu = 86.2
        for request in [[5778, 6241], [5779, 6240], [3200, 3600]] {
            #expect(device.service.apply(request, from: device.owner) == .manualLimit)
        }
        #expect(device.writes == 0)
        #expect(device.maximum() == .applied)
        device.actual = device.targets
        device.pressure = .fair
        device.gpu = 91
        #expect(device.service.watch() == .applied)
        #expect(device.service.heartbeat(device.owner) == .applied)
        #expect(device.targets == [5779, 6241])
        #expect(device.modes == [1, 1])
        #expect(device.service.disconnect(device.owner) == .restored)
        #expect(device.modes == [0, 0])
    }

    @Test func changingModesUsesNewTargetsAndNeverWritesLowerSpeedsWhenHot() {
        let device = SimulatedFans()
        device.gpu = 84.9
        #expect(device.enter() == .applied)
        device.gpu = 85
        #expect(device.maximum() == .applied)
        #expect(device.enter() == .manualLimit)
        #expect(device.targets == [5779, 6241])
        #expect(device.modes == [0, 0])
        device.gpu = 75
        #expect(device.service.watch() == .manualLimit)
        #expect(device.modes == [0, 0])
        // 降温不会自动重放旧请求。系统尚未降低目标时，首次接管仍不得降速。
        #expect(device.enter() == .range)
        device.targets = device.actual
        #expect(device.enter() == .applied)
    }

    @Test func malformedRequestCannotBypassActiveSessionProtection() {
        let device = SimulatedFans()
        #expect(device.enter() == .applied)
        device.cpu = 85
        #expect(device.service.apply([5779], from: device.owner) == .manualLimit)
        #expect(device.modes == [0, 0])
    }

    @Test func maximumStillRequiresCompleteValidSensors() {
        for temperature in [0, -1, 126, Double.infinity, .nan] {
            let device = SimulatedFans()
            device.gpu = temperature
            #expect(device.maximum() == .missingSensors)
            #expect(device.writes == 0)
        }
        let device = SimulatedFans()
        device.sensorCount = 11
        #expect(device.maximum() == .missingSensors)
        #expect(device.writes == 0)
        device.sensorCount = 13
        #expect(device.maximum() == .applied)
        device.sensorCount = 12
        #expect(device.service.watch() == .missingSensors)
        #expect(device.modes == [0, 0])
    }

    @Test func thermalPressurePreventsAndReleasesMaximum() {
        for state in [ProcessInfo.ThermalState.serious, .critical] {
            let device = SimulatedFans()
            device.pressure = state
            #expect(device.maximum() == .thermalPressure)
            #expect(device.writes == 0)
            device.pressure = .nominal
            #expect(device.maximum() == .applied)
            device.pressure = state
            #expect(device.service.watch() == .thermalPressure)
            #expect(device.modes == [0, 0])
        }
    }

    @Test func maximumStillYieldsOnTimeoutOrStall() {
        for heartbeat in [false, true] {
            let device = SimulatedFans()
            device.cpu = 90
            #expect(device.maximum() == .applied)
            device.now += .seconds(5)
            if heartbeat { #expect(device.service.heartbeat(device.owner) == .applied) }
            device.now += .seconds(5)
            #expect(device.service.watch() == (heartbeat ? .hardware : .expired))
            #expect(device.modes == [0, 0])
        }
    }

    @Test func maximumRetriesRecoveryEvenWithoutCompleteReadings() {
        let device = SimulatedFans()
        device.cpu = 86.2
        #expect(device.maximum() == .applied)
        device.rejectRestore = true
        device.pressure = .critical
        #expect(device.service.watch() == .restoreFailed)
        device.missing = true
        #expect(device.service.watch() == .restoreFailed)
        device.missing = false
        device.rejectRestore = false
        #expect(device.service.watch() == .thermalPressure)
        #expect(device.modes == [0, 0])
        #expect(!device.service.controlling)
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
