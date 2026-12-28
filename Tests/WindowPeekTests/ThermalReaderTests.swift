import Testing
@testable import WindowPeek

struct ThermalReaderTests {
    @Test func decodesAppleSiliconAndIntelFormatsWithDifferentByteOrders() {
        #expect(ThermalReader.decode(type: 0x666c7420, size: 4, word: Float(58.25).bitPattern) == 58.25)
        #expect(ThermalReader.decode(type: 0x73703738, size: 2, word: 0x803a) == 58.5)
        #expect(ThermalReader.decode(type: 0x73703738, size: 2, word: 0x80ff) == -0.5)
        #expect(ThermalReader.decode(type: 0x66706532, size: 2, word: 0x603b) == 3800)
        #expect(ThermalReader.decode(type: 0x75693820, size: 1, word: 2) == 2)
        #expect(ThermalReader.decode(type: 0x666c7420, size: 4, word: Float.nan.bitPattern) == nil)
        #expect(ThermalReader.decode(type: 0x666c7420, size: 2, word: 1) == nil)
        #expect(ThermalReader.decode(type: 0, size: 4, word: 44) == nil)
    }

    @Test func m1ProGroupsOnlyKnownSensorsAndKeepsStoppedFans() {
        let values: [String: Double] = [
            "FNum": 2, "F0Ac": 0, "F0Mx": 5779, "F1Ac": 3513.75, "F1Mx": 6241,
            "Tp09": 59.9, "Tp0T": 56.9, "Tp01": 58.6, "Tg05": 49, "TB1T": 25.6, "TB2T": 26.1,
            "TB0T": 26.1, "TH0x": 28.4, "TW0P": 38.5, "TC10": 43, "Ta00": 102
        ]
        let reading = ThermalReader.sample(chip: "Apple M1 Pro") { values[$0] }
        #expect(reading.fans.map(\.index) == [0, 1])
        #expect(reading.fans.map(\.rpm) == [0, 3513.75])
        #expect(reading.fans.map(\.maximum) == [5779, 6241])
        #expect(reading.sensors.map(\.group) == ["CPU", "CPU", "CPU", "GPU", "电池", "电池", "存储", "其他"])
        #expect(reading.sensors.map(\.celsius) == [59.9, 56.9, 58.6, 49, 25.6, 26.1, 28.4, 38.5])
    }

    @Test func unavailableAndInvalidReadingsNeverMasqueradeAsRealData() {
        let values: [String: Double] = [
            "FNum": 3, "F0Ac": .infinity, "F1Ac": -1, "F2Ac": 2300, "F2Mx": 0,
            "Tp09": .nan, "Tp01": 0, "TB1T": 255, "TH0x": -20, "Tg05": .infinity
        ]
        let partial = ThermalReader.sample(chip: "Apple M1") { values[$0] }
        #expect(partial.fans.map(\.index) == [2])
        #expect(partial.fans.first?.maximum == nil)
        #expect(partial.sensors.isEmpty)
        let empty = ThermalReader.sample(chip: "") { _ in nil }
        #expect(empty.fans.isEmpty && empty.sensors.isEmpty)
    }

    @Test func unsupportedChipNeverReusesAnotherChipsCpuKeys() {
        for count in [0.0, -1, 1.5, 99, .nan, .infinity] {
            let values = ["FNum": count, "F0Ac": 2400, "Tp09": 44, "TC0P": 45, "TH0x": 33]
            let reading = ThermalReader.sample(chip: "Apple M10") { values[$0] }
            #expect(reading.fans.isEmpty)
            #expect(reading.sensors.map(\.group) == ["存储"])
        }
    }

    @Test func intelFallbackDoesNotDoubleCountCpu() {
        let values = ["TC0C": 61.0, "TC1C": 62, "TC0D": 65, "TC0P": 45, "TB0T": 28, "FNum": 1]
        let reading = ThermalReader.sample(chip: "Intel(R) Core(TM) i7") { values[$0] }
        #expect(reading.sensors.map(\.celsius) == [61, 62, 28])
        #expect(reading.fans.isEmpty)
    }
}
