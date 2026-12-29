import Foundation
import Testing
@testable import WindowPeek

@MainActor
struct MemoryTrendTests {
    @Test func changeUsesSignedDifferenceWithoutWrapping() {
        let gb = MemoryFormat.gib
        #expect(MemoryTrend.change(from: gb, to: gb) == "持平")
        #expect(MemoryTrend.change(from: gb, to: gb + 64) == "+64 B")
        #expect(MemoryTrend.change(from: gb, to: gb - 2048) == "−2 KB")
        #expect(MemoryTrend.change(from: gb, to: gb + gb / 2) == "+512 MB")
        #expect(MemoryTrend.change(from: 2 * gb, to: gb) == "−1.00 GB")
    }

    @Test func hoverFollowsTimeAcrossSamplingIntervals() {
        let points = [0, 10, 13, 16].map {
            MemoryPoint(date: Date(timeIntervalSince1970: Double($0)), bytes: 10)
        }
        #expect(MemoryTrend.nearestIndex(in: [], fraction: 0) == nil)
        #expect(MemoryTrend.nearestIndex(in: points, fraction: .nan) == nil)
        #expect(MemoryTrend.nearestIndex(in: points, fraction: -1) == 0)
        #expect(MemoryTrend.nearestIndex(in: points, fraction: 0.26) == 0)
        #expect(MemoryTrend.nearestIndex(in: points, fraction: 0.63) == 1)
        #expect(MemoryTrend.nearestIndex(in: points, fraction: 0.8) == 2)
        #expect(MemoryTrend.nearestIndex(in: points, fraction: 1.1) == 3)
    }
}
