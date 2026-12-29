import Testing
@testable import WindowPeek

struct MemoryReaderTests {
    private typealias Reader = MemoryReader
    private let bundle = "/Applications/Sample.app"

    private func app(_ path: String, regular: Bool = true, hidden: Bool = false) -> Reader.Application {
        .init(name: "示例", path: path, bundleID: "test.example", regular: regular, hidden: hidden)
    }

    private func row(_ pid: Int32, parent: Int32 = 1, executable: String,
                     app: Reader.Application? = nil, started: UInt64? = nil, cpu: Double? = nil) -> Reader.Row {
        let process = MemoryProcess(pid: pid, started: started ?? UInt64(pid), name: "示例进程",
                                    bytes: UInt64(pid), cpu: cpu)
        return Reader.Row(process: process, parent: parent, executable: executable, app: app)
    }

    @Test func cpuNeedsTwoConsistentSamplesForTheSameProcess() {
        let current = Reader.Counter(started: 5, time: 100, ticks: 125)
        #expect(current.percent(since: nil) == nil)
        #expect(current.percent(since: .init(started: 4, time: 50, ticks: 25)) == nil)
        #expect(current.percent(since: .init(started: 5, time: 100, ticks: 25)) == nil)
        #expect(current.percent(since: .init(started: 5, time: 50, ticks: 130)) == nil)
        #expect(current.percent(since: .init(started: 5, time: 50, ticks: 25)) == 200)
        #expect(current.percent(since: .init(started: 5, time: 50, ticks: 125)) == 0)
    }

    @Test func groupsNestedHelpersOnceAndKeepsDistinctInstancesSeparate() throws {
        let binary = bundle + "/Contents/MacOS/Sample"
        let helper = bundle + "/Contents/Frameworks/Helper.app"
        let rows = [
            row(10, executable: binary, app: app(bundle), cpu: 50),
            row(11, executable: binary, app: app(bundle, hidden: true)),
            row(12, parent: 10, executable: helper + "/Contents/MacOS/Helper", app: app(helper, regular: false)),
            row(13, parent: 12, executable: helper + "/Contents/MacOS/Renderer", cpu: 70),
            row(14, executable: bundle + "/Contents/XPCServices/Ambiguous")
        ]
        let groups = Reader.groups(rows.reversed())
        #expect(groups.map(\.root.pid) == [10, 14, 11])
        let first = try #require(groups.first)
        #expect(first.processes.map(\.pid) == [13, 12, 10])
        #expect(first.bytes == 35 && first.cpu == 120 && !first.isBackground)
        #expect(groups[1].bundleID == nil && groups[1].path == nil)
        #expect(groups[2].cpu == nil && groups[2].isBackground)
        #expect(Set(groups.map(\.id)).count == 3)
        #expect(Reader.groups([row(10, executable: binary, started: 50)]).first?.id != first.id)
    }

    @Test func launchdHelpersAndTheirChildrenBelongToTheUniqueHost() throws {
        let helper = bundle + "/Contents/Helpers/Service.app"
        let rows = [
            row(10, executable: bundle + "/Contents/MacOS/Main", app: app(bundle)),
            row(15, executable: helper + "/Contents/MacOS/Service", app: app(helper, regular: false)),
            row(16, parent: 15, executable: helper + "/Contents/MacOS/Worker"),
            row(17, parent: 10, executable: "/Library/Application Support/test.example/Analyzer")
        ]
        let group = try #require(Reader.groups(rows).first)
        #expect(group.root.pid == 10)
        #expect(group.processes.map(\.pid) == [17, 16, 15, 10])
        #expect(group.bytes == 58)
    }

    @Test func doesNotMergeUnrelatedCommandsRegularAppsOrReusedParentIDs() {
        let child = bundle + "/Contents/Helpers/Standalone.app"
        let rows = [
            row(10, executable: bundle + "/Contents/MacOS/Main", app: app(bundle)),
            row(11, parent: 10, executable: "/bin/zsh"),
            row(12, parent: 11, executable: "/opt/bin/Server"),
            row(13, parent: 10, executable: child + "/Contents/MacOS/Standalone", app: app(child)),
            row(14, parent: 10, executable: bundle + "/Contents/MacOS/Worker", started: 5),
            row(15, parent: 10, executable: bundle + ".backup/Contents/MacOS/Helper")
        ]
        let groups = Reader.groups(rows)
        #expect(groups.count == rows.count)
        #expect(groups.allSatisfy { $0.processes == [$0.root] })
        #expect(Reader.startTime(0) == nil)
        #expect(Reader.startTime(1) == nil)
    }
}
