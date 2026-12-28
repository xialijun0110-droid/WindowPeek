import Foundation
import Testing
@testable import WindowPeek

@Test func wheelAccumulationReversesImmediatelyAndClamps() {
    var wheel = WheelMotion()
    wheel.push(40, from: 50, limit: 200, now: 10)
    wheel.push(30, from: 50, limit: 200, now: 10)
    #expect(wheel.target == 120)
    let y = wheel.tick(from: 50, now: 10.016)
    #expect(y > 50 && y < 120)
    wheel.push(-6, from: y, limit: 200, now: 10.020)
    #expect(wheel.target == y - 6)
    #expect(wheel.tick(from: y, now: 10.036) < y)
    wheel.push(-500, from: y, limit: 200, now: 10.04)
    #expect(wheel.target == 0)
    wheel.push(500, from: y, limit: 200, now: 10.05)
    #expect(wheel.target == 200)
}

@Test func scrollSettlesDespitePixelRounding() {
    for rate in [60, 120, 144, 240] {
        for distance: CGFloat in [1, 10, 60, 500] {
            var wheel = WheelMotion()
            wheel.push(distance, from: 0, limit: 500, now: 10)
            var y: CGFloat = 0
            for frame in 1...rate {
                let t = 10 + Double(frame) / Double(rate)
                let next = wheel.tick(from: y, now: t).rounded()
                #expect(next >= y && next <= distance)
                y = next
                if wheel.target == nil { break }
            }
            #expect(y == distance)
            #expect(wheel.target == nil)
            #expect(!wheel.busy(now: 11))
        }
    }
}

@Test func preciseScrollWaitsForLastMomentumEvent() {
    var wheel = WheelMotion()
    #expect(!wheel.busy(now: 1))
    wheel.noteScroll(now: 1)
    wheel.noteScroll(now: 1.08)
    #expect(wheel.busy(now: 1.15))
    #expect(!wheel.busy(now: 1.2))
    #expect(wheel.target == nil)
}

@Test func wheelTimingDoesNotDependOnRefreshRate() {
    var positions = [CGFloat]()
    for rate in [60, 120, 240] {
        var wheel = WheelMotion()
        wheel.push(100, from: 0, limit: 180, now: 2)
        var y: CGFloat = 0
        for frame in 1...(rate / 20) {
            y = wheel.tick(from: y, now: 2 + Double(frame) / Double(rate))
        }
        positions.append(y)
    }
    #expect(positions.allSatisfy { abs($0 - positions[0]) < 0.01 })
}
