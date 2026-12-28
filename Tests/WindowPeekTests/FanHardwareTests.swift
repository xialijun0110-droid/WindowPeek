import Testing
@testable import WindowPeek

// 仅向解析器提供合成样本，测试进程不打开 SMC 连接，也不调用实际调速方法。
struct FanHardwareTests {
    private let values: [String: Double] = [
        "FNum": 2,
        "F0Ac": 2308.61, "F0Mn": 1200, "F0Mx": 5779, "F0Md": 0, "F0Tg": 2317,
        "F1Ac": 2521.25, "F1Mn": 1200, "F1Mx": 6241, "F1Md": 1, "F1Tg": 2502
    ]

    @Test func onlyVerifiedHardwareIsEligibleForControl() {
        #expect(ThermalReader.supportsFanControl(chip: "Apple M1 Pro", model: "MacBookPro18,3"))
        #expect(!ThermalReader.supportsFanControl(chip: "Apple M1 Max", model: "MacBookPro18,3"))
        #expect(!ThermalReader.supportsFanControl(chip: "Apple M1 Pro", model: "MacBookPro18,1"))
        #expect(!ThermalReader.supportsFanControl(chip: "", model: ""))
    }

    @Test func metadataMustMatchKeySizeTypeAndFlags() {
        let byte: UInt32 = 0x75693820
        let float: UInt32 = 0x666c7420
        for fan in ["F0", "F1"] {
            #expect(ThermalReader.validFanMetadata(fan + "Md", size: 1, type: byte, attributes: 0xd0))
            #expect(ThermalReader.validFanMetadata(fan + "Tg", size: 4, type: float, attributes: 0xd4))
            #expect(!ThermalReader.validFanMetadata(fan + "Md", size: 4, type: byte, attributes: 0xd0))
            #expect(!ThermalReader.validFanMetadata(fan + "Tg", size: 4, type: byte, attributes: 0xd4))
            #expect(!ThermalReader.validFanMetadata(fan + "Tg", size: 4, type: float, attributes: 0x84))
        }
        #expect(!ThermalReader.validFanMetadata("F2Md", size: 1, type: byte, attributes: 0xd0))
        #expect(!ThermalReader.validFanMetadata("F2Tg", size: 4, type: float, attributes: 0xd4))
    }

    @Test func onlyManualTargetsInsideTheSelectedFansRangeAreAccepted() throws {
        let fans = try #require(ThermalReader.validatedFans { values[$0] })
        #expect(fans.map(\.index) == [0, 1])
        #expect(fans.map(\.current) == [2308.61, 2521.25])
        #expect(fans.map(\.target) == [2317, 2502])
        #expect(!fans[0].accepts(3000))
        #expect(fans[1].accepts(1200))
        #expect(fans[1].accepts(6241))
        #expect(!fans[1].accepts(1199))
        #expect(!fans[1].accepts(6242))
        #expect(!fans[1].accepts(Int.max))
        var leftManual = values
        leftManual["F0Md"] = 1
        let left = try #require(ThermalReader.validatedFans { leftManual[$0] }?.first)
        #expect(left.accepts(5779))
        #expect(!left.accepts(5780))
    }

    @Test func delayedReadbackIsBoundedAndDoesNotRepeatTheWrite() {
        var waits = 0
        let wait = { waits += 1 }
        #expect(ThermalReader.confirmFanWrite(wait: wait) { true })
        #expect(waits == 0)
        #expect(ThermalReader.confirmFanWrite(wait: wait) { waits == 3 })
        #expect(waits == 3)
        waits = 0
        #expect(!ThermalReader.confirmFanWrite(wait: wait) { false })
        #expect(waits == 5)
    }

    @Test func malformedOrPartialDataNeverEnablesControl() {
        for missing in values.keys {
            #expect(ThermalReader.validatedFans { $0 == missing ? nil : values[$0] } == nil)
        }
        let invalid: [(String, Double)] = [
            ("FNum", 1), ("F0Ac", -.infinity), ("F0Ac", .nan), ("F1Ac", 20000), ("F0Tg", 5780),
            ("F1Tg", -1), ("F0Md", 2), ("F1Md", 0.5), ("F0Mn", 0), ("F1Mx", 5779)
        ]
        for (name, value) in invalid {
            #expect(ThermalReader.validatedFans { $0 == name ? value : values[$0] } == nil)
        }
        // 自动模式在停转时可能读到 0，不应当作传感器掉线。
        #expect(ThermalReader.validatedFans { ["F0Ac", "F0Tg"].contains($0) ? 0 : values[$0] } != nil)
    }
}
