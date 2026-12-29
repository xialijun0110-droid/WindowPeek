import Testing
@testable import WindowPeek

struct MemoryNetworkReaderTests {
    private typealias Reader = MemoryNetworkReader
    private let wifi = Reader.Link(name: "en0", address: "192.0.2.10")
    private let ethernet = Reader.Link(name: "en1", address: "192.0.2.11")

    @Test func excludesTunnelsBridgesAndLoopbackEvenWithAVPNDefaultRoute() {
        let virtual = ["lo0", "utun4", "bridge0", "awdl0", "vmenet0", "en", "en0test"].map {
            Reader.Link(name: $0, address: "192.0.2.1")
        }
        #expect(Reader.preferred(virtual, primary: "utun4") == nil)
        #expect(Reader.preferred(virtual + [wifi], primary: "utun4") == wifi)
        #expect(Reader.preferred([wifi, ethernet], primary: "en1") == ethernet)
        #expect(Reader.preferred([], primary: nil) == nil)
    }

    private func counter(_ received: UInt64, _ sent: UInt64, _ time: UInt64,
                         link: Reader.Link? = nil, index: UInt32 = 4) -> Reader.Counter {
        Reader.Counter(link: link ?? wifi, index: index, received: received, sent: sent, time: time)
    }

    @Test func usesElapsedTimeAndFullWidthCounters() {
        let base = UInt64(UInt32.max)
        let first = counter(base - 10, base, 500_000_000)
        let second = counter(base + 590, base + 15, 2_000_000_000)
        #expect(first.rates(since: nil).download == nil)
        let rate = second.rates(since: first)
        #expect(rate.download == 400)
        #expect(rate.upload == 10)
        let idle = counter(base + 590, base + 15, 3_000_000_000).rates(since: second)
        #expect(idle.download == 0 && idle.upload == 0)
    }

    @Test func ignoresCounterResetSleepAndLinkChanges() {
        let first = counter(100, 20, 1_000_000_000)
        let changed = Reader.Link(name: "en0", address: "2001:db8::1")
        for next in [
            counter(1, 40, 2_000_000_000), counter(125, 1, 2_000_000_000),
            counter(125, 40, 2_000_000_000, link: ethernet), counter(125, 40, 2_000_000_000, link: changed),
            counter(125, 40, 2_000_000_000, index: 6), counter(125, 40, 9_000_000_000),
            counter(125, 40, 1_000_000_000), counter(125, 40, 1_001_000_000), counter(125, 40, 0)
        ] {
            let rate = next.rates(since: first)
            #expect(rate.download == nil && rate.upload == nil)
        }
    }
}
