import AppKit
import SwiftUI
import Testing
@testable import WindowPeek

@Test @MainActor func processScrollDefersOnlySamplesInTheCurrentFilter() throws {
    _ = NSApplication.shared
    typealias List = MemoryTable<MemoryProcess, Text>
    func sample(_ count: Int, filter: MemoryScope = .all) -> List {
        let rows = (0..<count).map {
            MemoryProcess(pid: Int32($0), started: 1, name: "test", bytes: 1, cpu: nil)
        }
        return List(items: rows, contextID: MemoryQuery(scope: filter), sample: Date(timeIntervalSince1970: Double(count))) {
            _, process in Text(process.name)
        }
    }
    let scroll = List.Viewport(sample(1))
    let table = try #require(scroll.documentView as? NSTableView)
    table.reloadData()
    let center = NotificationCenter.default
    center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    scroll.receive(sample(2), reduceMotion: true)
    scroll.receive(sample(3), reduceMotion: true)
    #expect(table.numberOfRows == 1)
    center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    #expect(table.numberOfRows == 3)

    center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    scroll.receive(sample(4), reduceMotion: true)
    scroll.receive(sample(1, filter: .protected), reduceMotion: true)
    #expect(table.numberOfRows == 1)
    center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    #expect(table.numberOfRows == 1)

    scroll.receive(sample(0, filter: .suggested), reduceMotion: true)
    #expect(table.numberOfRows == 0)
    scroll.receive(sample(580), reduceMotion: true)
    #expect(table.numberOfRows == 580)
    #expect(scroll.contentView.bounds.minY == 0)
}

@Test @MainActor func returningFromSuggestionsUsesTheUpdatedAllTable() throws {
    _ = NSApplication.shared
    typealias List = MemoryGroupList<Text>
    let host = List.Container(frame: NSRect(x: 0, y: 0, width: 438, height: 296))
    let groups = (1...30).map { i in
        let process = MemoryProcess(pid: Int32(i), started: 1, name: "test \(i)", bytes: 1, cpu: nil)
        return MemoryGroup(root: process, bundleID: nil, path: nil, name: process.name,
                           isBackground: false, processes: [process])
    }
    func update(count: Int, suggestions: Int?) {
        func table(_ scope: MemoryScope, _ size: Int) -> List.Table {
            List.Table(items: Array(groups.prefix(size)), contextID: MemoryQuery(scope: scope),
                       sample: Date(timeIntervalSince1970: Double(count))) { _, group in Text(group.name) }
        }
        host.update(List(all: table(.all, count), filtered: suggestions.map { table(.suggested, $0) }),
                    reduceMotion: true)
        host.layoutSubtreeIfNeeded()
    }
    update(count: 30, suggestions: nil)
    let all = try #require(host.subviews.first as? NSScrollView)
    let table = try #require(all.documentView as? NSTableView)
    #expect(table.numberOfRows == 30)
    all.contentView.scroll(to: NSPoint(x: 0, y: 145))
    update(count: 30, suggestions: 2)
    let other = try #require(host.subviews.last as? NSScrollView)
    let filtered = try #require(other.documentView as? NSTableView)
    #expect(all.isHidden && !other.isHidden)
    #expect(filtered.numberOfRows == 2)
    update(count: 30, suggestions: 0)
    #expect(filtered.numberOfRows == 0)
    update(count: 28, suggestions: 1)
    #expect(table.numberOfRows == 28)
    #expect(filtered.numberOfRows == 1)
    update(count: 28, suggestions: nil)
    #expect(!all.isHidden && other.isHidden)
    #expect(host.subviews.count == 2)
    #expect(all.contentView.bounds.minY == 0)
}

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
