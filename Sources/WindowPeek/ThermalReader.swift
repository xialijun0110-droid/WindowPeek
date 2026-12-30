import Foundation
import IOKit

struct ThermalReading: Sendable {
    struct Fan: Sendable {
        let index: Int
        let rpm: Double
        let maximum: Double?
    }

    struct Sensor: Sendable {
        let name: String
        let celsius: Double
        let group: String
    }

    let fans: [Fan]
    let sensors: [Sensor]
}

// 由采样队列独占。主应用只有读取能力，调速指令仅编入专用辅助程序。
final class ThermalReader {
    private var connection: io_connect_t = 0
    private let chip = hardwareString("machdep.cpu.brand_string")
    private let model = hardwareString("hw.model")

    private static func hardwareString(_ name: String) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        var length = buffer.count
        guard sysctlbyname(name, &buffer, &length, nil, 0) == 0,
              (1...buffer.count).contains(length), buffer[length - 1] == 0 else { return "" }
        return String(cString: buffer)
    }

    deinit { disconnect() }

    private func disconnect() {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
    }

    private func connect() -> Bool {
        if connection != 0 { return true }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else {
            connection = 0
            return false
        }
        return connection != 0
    }

    func read() -> ThermalReading {
        guard connect() else { return ThermalReading(fans: [], sensors: []) }
        let reading = Self.sample(chip: chip) { readValue($0) }
        // 睡眠唤醒后旧连接可能失效。清空过期连接，下一次采样重新连接。
        if reading.fans.isEmpty && reading.sensors.isEmpty { disconnect() }
        return reading
    }

    static func validTemperature(_ value: Double) -> Bool {
        value > 0 && value <= 125
    }

    static func sample(chip: String, value: (String) -> Double?) -> ThermalReading {
        var fans: [ThermalReading.Fan] = []
        if let count = value("FNum"), (0...10).contains(count), count.rounded() == count {
            for index in 0..<Int(count) {
                guard let rpm = value("F\(index)Ac"), (0...20000).contains(rpm) else { continue }
                let maximum = value("F\(index)Mx").flatMap { (1...20000).contains($0) ? $0 : nil }
                fans.append(.init(index: index, rpm: rpm, maximum: maximum))
            }
        }

        var sensors: [ThermalReading.Sensor] = []
        func add(_ group: String, _ name: String, keys: [String]) {
            for (index, key) in keys.enumerated() {
                // 无数据时部分 SMC 返回 0 或异常高值，不能让它们影响平均温度。
                guard let t = value(key), validTemperature(t) else { continue }
                let label = keys.count == 1 ? name : "\(name) \(index + 1)"
                sensors.append(.init(name: label, celsius: t, group: group))
            }
        }

        // SMC 温区不等同于逻辑核心，同名键也可能在不同芯片上代表不同部件。
        // 按代次选取已知映射，未知型号不猜测。参考 macos-smc 的 smc-keys 表。
        switch chip.split(separator: " ").prefix(2).joined(separator: " ") {
        case "Apple M1":
            add("CPU", "CPU 能效区", keys: ["Tp09", "Tp0T"])
            add("CPU", "CPU 性能区", keys: ["Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"])
            add("GPU", "GPU 温区", keys: ["Tg05", "Tg0D", "Tg0L", "Tg0T"])
        case "Apple M2":
            add("CPU", "CPU 能效区", keys: ["Tp1h", "Tp1t", "Tp1p", "Tp1l"])
            add("CPU", "CPU 性能区", keys: ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j"])
            add("GPU", "GPU 温区", keys: ["Tg0f", "Tg0j"])
        case "Apple M3":
            add("CPU", "CPU 能效区", keys: ["Te05", "Te0H", "Te0Q", "Te0S"])
            add("CPU", "CPU 性能区", keys: ["Tp05", "Tp0D", "Tp0L", "Tp0b", "Tp0h", "Tp0n", "Tp1F", "Tp1R"])
            add("GPU", "GPU 温区", keys: ["Tg05", "Tg0D", "Tg0L"])
        case "Apple M4":
            add("CPU", "CPU 能效区", keys: ["Te05", "Te0S", "Te09", "Te0H"])
            add("CPU", "CPU 性能区", keys: ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e"])
            add("GPU", "GPU 温区", keys: ["Tg0G", "Tg0H", "Tg1U", "Tg1k", "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"])
        case "Apple M5":
            add("CPU", "CPU 温区", keys: ["Tp00", "Tp04", "Tp08", "Tp0C", "Tp0G", "Tp0K",
                                     "Tp0O", "Tp0R", "Tp0U", "Tp0X", "Tp0a", "Tp0d",
                                     "Tp0g", "Tp0j", "Tp0m", "Tp0p", "Tp0u", "Tp0y"])
        default:
            if chip.contains("Intel") {
                let cores = (0...9).map { "TC\($0)c" }
                add("CPU", "CPU 温区", keys: cores)
                if sensors.isEmpty { add("CPU", "CPU 温区", keys: cores.map { $0.uppercased() }) }
                if sensors.isEmpty { add("CPU", "CPU 二极管", keys: ["TC0D"]) }
                if sensors.isEmpty { add("CPU", "CPU 邻近", keys: ["TC0P"]) }
                add("GPU", "GPU 二极管", keys: ["TG0D", "TG1D"])
                add("存储", "硬盘", keys: ["TH0A", "TH1A"])
            }
        }
        add("电池", "电池", keys: ["TB1T", "TB2T"])
        if !sensors.contains(where: { $0.group == "电池" }) { add("电池", "电池", keys: ["TB0T"]) }
        add("存储", "NAND", keys: ["TH0x"])
        add("其他", "Wi-Fi", keys: ["TW0P"])
        return ThermalReading(fans: fans, sensors: sensors)
    }

    // AppleSMC 的结构体接口固定为 80 字节，使用对齐的 32 位字避免依赖 Swift 结构体布局。
    private enum Operation: UInt32 {
        case read = 5, metadata = 9
        #if FAN_HELPER
        case write = 6
        #endif
    }

    private func query(_ operation: Operation, key: UInt32, size: UInt32 = 0, word: UInt32 = 0) -> [UInt32]? {
        var request = [UInt32](repeating: 0, count: 20)
        request[0] = key
        request[7] = size
        request[10] = operation.rawValue << 16 // 字节 42 为操作码
        #if FAN_HELPER
        if operation == .write { request[12] = word }
        #endif
        var reply = [UInt32](repeating: 0, count: 20)
        var length = 80
        let result = request.withUnsafeBytes { input in
            reply.withUnsafeMutableBytes { output in
                IOConnectCallStructMethod(connection, 2, input.baseAddress, input.count, output.baseAddress, &length)
            }
        }
        // 即使传输成功也必须同时核验 SMC 的 result 和 status 两个字节。
        guard result == KERN_SUCCESS, length == 80, reply[10] & 0xffff == 0 else { return nil }
        return reply
    }

    private func readValue(_ name: String, validateFan: Bool = false) -> Double? {
        guard name.utf8.count == 4 else { return nil }
        let key = name.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard let info = query(.metadata, key: key), [1, 2, 4].contains(info[7]),
              !validateFan || Self.validFanMetadata(name, size: info[7], type: info[8], attributes: info[9]),
              let data = query(.read, key: key, size: info[7]) else { return nil }
        return Self.decode(type: info[8], size: info[7], word: data[12])
    }

    static func decode(type: UInt32, size: UInt32, word: UInt32) -> Double? {
        // Apple Silicon 多为小端 Float，Intel 还会返回大端有符号温度、无符号转速定点数。
        switch (type, size) {
        case (0x666c7420, 4): // flt
            let value = Float(bitPattern: word)
            return value.isFinite ? Double(value) : nil
        case (0x73703738, 2): // sp78
            return Double(Int16(bigEndian: Int16(truncatingIfNeeded: word))) / 256
        case (0x66706532, 2): // fpe2
            return Double(UInt16(bigEndian: UInt16(truncatingIfNeeded: word))) / 4
        case (0x75693820, 1): // ui8
            return Double(word & 0xff)
        default:
            return nil
        }
    }
}

struct FanSample: Sendable, Equatable {
    let index: Int
    let current: Double
    let minimum: Double
    let maximum: Double
    let mode: Int
    let target: Double

    func accepts(_ rpm: Int) -> Bool {
        mode == 1 && Double(rpm) >= minimum && Double(rpm) <= maximum
    }
}

extension ThermalReader {
    // 调速仅限已实测的 MacBookPro18,3 两个风扇，其他机型仍可正常使用基础监控。
    static func supportsFanControl(chip: String, model: String) -> Bool {
        chip == "Apple M1 Pro" && model == "MacBookPro18,3"
    }

    static func validFanMetadata(_ name: String, size: UInt32, type: UInt32, attributes: UInt32) -> Bool {
        let byte = size == 1 && type == 0x75693820  // ui8
        let float = size == 4 && type == 0x666c7420 // flt
        switch name {
        case "FNum": return byte && attributes == 0x80
        case "F0Ac", "F1Ac", "F0Mn", "F1Mn": return float && attributes == 0x84
        case "F0Mx", "F1Mx": return float && attributes == 0x85
        case "F0Md", "F1Md": return byte && attributes == 0xd0
        case "F0Tg", "F1Tg": return float && attributes == 0xd4
        default: return false
        }
    }

    static func validatedFans(value: (String) -> Double?) -> [FanSample]? {
        guard value("FNum") == 2 else { return nil }
        var result: [FanSample] = []
        for index in 0...1 {
            let prefix = "F\(index)"
            guard let minimum = value(prefix + "Mn"), minimum == 1200,
                  let maximum = value(prefix + "Mx"), maximum == (index == 0 ? 5779 : 6241),
                  let rpm = value(prefix + "Ac"), (0...maximum + 500).contains(rpm),
                  let target = value(prefix + "Tg"), (0...maximum).contains(target),
                  let mode = value(prefix + "Md"), mode == 0 || mode == 1 else { return nil }
            result.append(FanSample(index: index, current: rpm, minimum: minimum, maximum: maximum,
                                    mode: Int(mode), target: target))
        }
        return result
    }

    func fanSamples() -> [FanSample]? {
        guard Self.supportsFanControl(chip: chip, model: model), connect() else { return nil }
        let samples = Self.validatedFans { readValue($0, validateFan: true) }
        if samples == nil { disconnect() }
        return samples
    }

    // 设备接受命令后，读数可能稍晚才更新。只重读，不重复写入。
    static func confirmFanWrite(wait: () -> Void = { Thread.sleep(forTimeInterval: 0.04) },
                                matches: () -> Bool) -> Bool {
        for attempt in 0..<6 {
            if attempt > 0 { wait() }
            if matches() { return true }
        }
        return false
    }

    #if FAN_HELPER
    func fanMode(_ index: Int) -> Int? {
        guard (0...1).contains(index), Self.supportsFanControl(chip: chip, model: model), connect(),
              let value = readValue("F\(index)Md", validateFan: true), value == 0 || value == 1 else {
            disconnect()
            return nil
        }
        return Int(value)
    }

    func setManual(_ enabled: Bool, index: Int) -> Bool {
        guard (0...1).contains(index), Self.supportsFanControl(chip: chip, model: model), connect() else { return false }
        // 退出手动模式时，不依赖转速、目标值或另一个风扇能否读到。
        if enabled {
            guard fanSamples() != nil else { return false }
        } else {
            guard readValue("FNum", validateFan: true) == 2 else { return false }
        }
        let name = "F\(index)Md"
        guard let current = readValue(name, validateFan: true), current == 0 || current == 1 else { return false }
        if (current == 1) == enabled { return true }
        guard sendFanWord(enabled ? 1 : 0, name: name) else { return false }
        return Self.confirmFanWrite { self.fanMode(index) == (enabled ? 1 : 0) }
    }

    func setTarget(_ rpm: Int, index: Int) -> Bool {
        guard (0...1).contains(index), let samples = fanSamples(), samples[index].accepts(rpm),
              readValue("F\(index)Md", validateFan: true) == 1 else { return false }
        let name = "F\(index)Tg"
        guard sendFanWord(Float(rpm).bitPattern, name: name) else { return false }
        return Self.confirmFanWrite {
            guard let actual = self.readValue(name, validateFan: true) else { return false }
            return abs(actual - Double(rpm)) <= 1
        }
    }

    private func sendFanWord(_ word: UInt32, name: String) -> Bool {
        guard ["F0Md", "F1Md", "F0Tg", "F1Tg"].contains(name) else { return false }
        let key = name.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard let info = query(.metadata, key: key),
              Self.validFanMetadata(name, size: info[7], type: info[8], attributes: info[9]) else { return false }
        return query(.write, key: key, size: info[7], word: word) != nil
    }
    #else
    // 公共设置页可在关闭监控时预留已知机型的两行，不连接 SMC 或读取传感器。
    static let knownDualFanLayout = supportsFanControl(
        chip: hardwareString("machdep.cpu.brand_string"), model: hardwareString("hw.model")
    )
    #endif
}
