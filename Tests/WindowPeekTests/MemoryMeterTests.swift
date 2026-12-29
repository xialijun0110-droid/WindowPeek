import SwiftUI
import Testing
@testable import WindowPeek

struct MemoryMeterTests {
    private let gib = MemoryFormat.gib

    @Test @MainActor func thresholdUsesBytesBeforeRoundingAndAnnouncesHighUsage() {
        let threshold = 5 * gib
        let below = MemoryMeter.memory(threshold - 1, peak: 10 * gib, threshold: threshold)
        let equal = MemoryMeter.memory(threshold, peak: 10 * gib, threshold: threshold)
        #expect(below.label == equal.label)
        #expect(!below.isHigh && below.tint == .blue && below.spokenLabel == below.label)
        #expect(equal.isHigh && equal.tint == .orange)
        #expect(equal.spokenLabel.contains("高占用") && equal.spokenLabel.contains(equal.label))
        #expect(equal.hint.contains("高占用") && equal.hint.contains("5.00 GB"))
        #expect(equal.width == below.width)
    }

    @Test @MainActor func scaleUsesProvidedPeakAndHandlesEmptySamples() {
        let usage = 128 * gib
        let all = MemoryMeter.memory(usage, peak: 512 * gib, threshold: 64 * gib)
        let detail = MemoryMeter.memory(usage, peak: usage, threshold: 64 * gib)
        let zero = MemoryMeter.memory(0, peak: 0, threshold: gib)
        #expect(all.fraction == 0.25 && detail.fraction == 1)
        #expect(all.label == "128.00 GB" && all.hint.contains("512.00 GB"))
        #expect(zero.fraction == 0 && !zero.isHigh)
    }
}
