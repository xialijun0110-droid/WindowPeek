import AppKit
import Testing
@testable import WindowPeek

struct RemovalAndIslandTests {
    private func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        return root
    }

    private func example(in root: URL, id: String = "org.example.UnitCheck") throws -> RemovalApp {
        let app = root.appendingPathComponent("UnitCheck.app",isDirectory:true)
        let folder = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let plist = ["CFBundleIdentifier":id, "CFBundlePackageType":"APPL","CFBundleShortVersionString":"2.1.9"]
        try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0)
            .write(to:folder.appendingPathComponent("Info.plist"))
        return try #require(RemovalApp.read(app))
    }

    @Test func protectedAndMalformedIDs() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at:root) }
        for key in ["../Mail","org.demo/../../Mail","org..test",".","org.project\n","Downloads",""] {
            #expect(RemovalPlan.candidates(key).isEmpty)
        }
        for key in ["com.apple.finder","io.github.xialijun0110-droid.WindowPeek","com.apple.Terminal","../Mail"] {
            let app = try example(in:root,id:key)
            #expect(app.protected)
            #expect(throws:RemovalPlan.Failure.self) { try RemovalPlan.scan(app,shared:false,library:root) }
        }
    }

    @Test func onlyExactIDsAndNoSymlinks() throws {
        let root = try scratch(), fm = FileManager.default
        defer { try? fm.removeItem(at:root) }
        let app = try example(in:root)
        let directory = root.appendingPathComponent("Caches")
        let prefs = root.appendingPathComponent("Preferences")
        try fm.createDirectory(at:directory,withIntermediateDirectories:true)
        try fm.createDirectory(at:prefs,withIntermediateDirectories:true)
        for key in [app.bundleID, app.bundleID+".Trial", "UnitCheck", app.bundleID+"x"] {
            try Data(repeating:1,count:128).write(to:directory.appendingPathComponent(key))
        }
        let link = prefs.appendingPathComponent(app.bundleID+".plist")
        try fm.createSymbolicLink(at:link,withDestinationURL:directory)
        let plan = try RemovalPlan.scan(app,shared:false,library:root)
        #expect(plan.items.map(\.kind) == [.app,.cache])
        #expect(plan.items.last?.bytes == 128)
        #expect(plan.skipped == 1)
        let selected = Set(plan.items.map(\.url))
        #expect(throws:RemovalPlan.Failure.self) { try plan.validate(selected,running:false,duplicate:true) }
        #expect(throws:RemovalPlan.Failure.self) { try plan.validate([app.url],running:true,duplicate:false) }
        #expect(throws:RemovalPlan.Failure.self) { try plan.validate([root],running:false,duplicate:false) }
        #expect(try plan.validate([app.url],running:false,duplicate:true).count == 1)
    }

    @Test func replacementAfterSelectionIsRejected() throws {
        let root = try scratch(), fm = FileManager.default
        defer { try? fm.removeItem(at:root) }
        let app = try example(in:root)
        let plan = try RemovalPlan.scan(app,shared:false,library:root)
        try fm.moveItem(at:app.url,to:root.appendingPathComponent("Original.app"))
        _ = try example(in:root)
        #expect(throws:RemovalPlan.Failure.self) { try plan.validate([app.url],running:false,duplicate:false) }
        let receipt = RemovalActions.Receipt(original:plan.items[0],trash:app.url,stamp:app.stamp,moved:Date())
        #expect(throws:RemovalPlan.Failure.self) { try receipt.verify(permanent:true) }
        #expect(fm.fileExists(atPath:app.url.path))
    }

    @Test func codexTransitionsAndUncertainState() {
        let now = Date()
        var reader = AgentEvents(.codex,id:UUID(),updated:now)
        reader.consume(Data(#"{"type":"session_meta","payload":{"cwd":"/private/test/Sample"}}"#.utf8))
        reader.consume(Data(#"{"type":"event_msg","payload":{"type":"task_started"}}"#.utf8))
        #expect(reader.session.project == "Sample")
        #expect(reader.session.phase == .working)
        reader.consume(Data(#"{"type":"response_item","payload":{"type":"function_call","name":"request_user_input","arguments":"sensitive"}}"#.utf8))
        #expect(reader.session.phase == .waiting)
        #expect(reader.session.shown(at:now.addingTimeInterval(3700)).phase == .quiet)
        #expect(!reader.session.detail.contains("sensitive"))
        reader.consume(Data(#"{"type":"event_msg","payload":{"type":"token_count"}}"#.utf8))
        #expect(reader.session.phase == .waiting)
        reader.consume(Data(#"{"type":"response_item","payload":{"type":"function_call_output"}}"#.utf8))
        #expect(reader.session.shown(at:now.addingTimeInterval(901)).phase == .quiet)
        reader.consume(Data(#"{"type":"event_msg","payload":{"type":"task_complete"}}"#.utf8))
        reader.consume(Data("broken".utf8))
        #expect(reader.session.phase == .completed)
        #expect(reader.session.link?.scheme == "codex")
        reader.consume(Data(#"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#.utf8))
        #expect(reader.session.phase == .stopped)
    }

    @Test func claudeToolAndResult() {
        var reader = AgentEvents(.claude,id:UUID(),updated:Date())
        reader.consume(Data(#"{"type":"assistant","cwd":"/tmp/Sample","message":{"content":[{"type":"tool_use","name":"Edit"}],"stop_reason":"tool_use"}}"#.utf8))
        #expect(reader.session.phase == .working)
        #expect(reader.session.link == nil)
        reader.consume(Data(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"AskUserQuestion"}]}}"#.utf8))
        #expect(reader.session.phase == .waiting)
        reader.consume(Data(#"{"type":"assistant","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"secret"}]}}"#.utf8))
        #expect(reader.session.phase == .completed)
        #expect(!reader.session.detail.contains("secret"))
        #expect(reader.session.resume.hasPrefix("claude --resume "))
    }

    @Test func tailParsingHandlesPartialWritesAndFiltering() async throws {
        let root = try scratch(), fm = FileManager.default
        defer { try? fm.removeItem(at:root) }
        let dir = root.appendingPathComponent(".codex/sessions/2025/11/04")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        let id = UUID()
        let file = dir.appendingPathComponent("rollout-test-\(id.uuidString).jsonl")
        let second = dir.appendingPathComponent("rollout-child-\(UUID().uuidString).jsonl")
        let started = #"{"type":"event_msg","payload":{"type":"task_started"}}"# + "\n"
        let end = #"{"type":"event_msg","payload":{"type":"task_complete"}}"#
        let child = #"{"type":"session_meta","payload":{"parent_thread_id":"parent"}}"# + "\n"
        try Data((child + started).utf8).write(to:second)
        try Data((started + end).utf8).write(to:file)
        try fm.createSymbolicLink(at:dir.appendingPathComponent("rollout-fake-\(UUID().uuidString).jsonl"),withDestinationURL:file)
        let agent = AgentSessions(home:root)
        let first = await agent.read([.codex])
        #expect(first.rows.map(\.uuid) == [id])
        #expect(first.rows.first?.phase == .working)
        let handle = try FileHandle(forWritingTo:file)
        try handle.seekToEnd()
        try handle.write(contentsOf:Data([10]))
        try handle.close()
        let next = await agent.read([.codex])
        #expect(next.rows.first?.phase == .completed)
        let disabled = await agent.read([])
        #expect(disabled.rows.isEmpty)
        let missing = await agent.read([.claude])
        #expect(missing.notes[.claude] != nil)
    }

    @Test func claudeLongLogAndDisabledSources() async throws {
        let root = try scratch(), fm = FileManager.default
        defer { try? fm.removeItem(at:root) }
        let dir = root.appendingPathComponent(".claude/projects/example")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        let file = dir.appendingPathComponent(UUID().uuidString + ".jsonl")
        var log = Data((#"{"type":"user","cwd":"/tmp/Sample","message":{"content":"private"}}"# + "\n").utf8)
        log += Data(repeating:65,count:540_000)
        log += Data(("\n" + #"{"type":"assistant","message":{"stop_reason":"end_turn"}}"# + "\n").utf8)
        try log.write(to:file)
        let agent = AgentSessions(home:root)
        let first = await agent.read([.claude])
        #expect(first.rows.count == 1)
        #expect(first.rows.first?.project == "Sample")
        #expect(first.rows.first?.phase == .completed)
        try Data((#"{"type":"assistant","isApiErrorMessage":true}"# + "\n").utf8).write(to:file)
        let replaced = await agent.read([.claude])
        #expect(replaced.rows.first?.phase == .failed)
        let other = await agent.read([.codex])
        #expect(other.rows.isEmpty && other.notes[.claude] == nil)
    }

    @Test func sessionDirectoryLinkIsIgnored() async throws {
        let root = try scratch(), fm = FileManager.default
        defer { try? fm.removeItem(at:root) }
        let dir = root.appendingPathComponent("redirect/projects/demo")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        try fm.createSymbolicLink(at:root.appendingPathComponent(".claude"),withDestinationURL:root.appendingPathComponent("redirect"))
        let file = dir.appendingPathComponent(UUID().uuidString + ".jsonl")
        try Data((#"{"type":"assistant","message":{"stop_reason":"end_turn"}}"# + "\n").utf8).write(to:file)
        let result = await AgentSessions(home:root).read([.claude])
        #expect(result.rows.isEmpty)
        #expect(result.notes[.claude] != nil)
    }

    @Test func islandRespectsNotchAndScreenOrigins() {
        let screen = CGRect(x:-1500,y:160,width:1500,height:960)
        let notch = IslandGeometry(frame:screen,safeTop:36,left:CGRect(x:-1500,y:1084,width:660,height:36),
                                   right:CGRect(x:-660,y:1084,width:660,height:36))
        #expect(notch.gap > 180)
        let compact = notch.rect(expanded:false,available:screen.size)
        let full = notch.rect(expanded:true,available:screen.size)
        #expect(compact.midX == screen.midX && compact.maxY == screen.maxY)
        #expect(full.maxY == compact.maxY && full.width > compact.width)
        let flat = IslandGeometry(frame:screen,safeTop:0,left:nil,right:nil)
        #expect(flat.gap == 0)
        #expect(screen.contains(flat.rect(expanded:true,available:screen.size)))
    }

    @Test func newShortSessionDoesNotWaitForListing() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent(".codex/sessions/2026/12/24")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let since = Date()
        let reader = AgentSessions(home: root)
        let initial = await reader.read([.codex], now: since)
        #expect(initial.rows.isEmpty)
        let file = dir.appendingPathComponent("rollout-check-\(UUID().uuidString).jsonl")
        let begin = #"{"type":"event_msg","payload":{"type":"task_started"}}"#
        let complete = #"{"type":"event_msg","payload":{"type":"task_complete"}}"#
        try Data((begin + "\n" + complete + "\n").utf8).write(to: file)
        let updated = await reader.read([.codex], now: since.addingTimeInterval(1), changes: [file.path])
        let session = try #require(updated.rows.first)
        #expect(session.phase == .completed)
        let late = since.addingTimeInterval(18)
        let catchUp = await TaskIsland.shouldAnnounce(session, previous: nil, since: since, now: late)
        let history = await TaskIsland.shouldAnnounce(session, previous: nil, since: late, now: late)
        let duplicate = await TaskIsland.shouldAnnounce(session, previous: session, since: since, now: late)
        #expect(catchUp && !history && !duplicate)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((begin + "\n" + complete + "\n").utf8))
        try handle.close()
        let second = await reader.read([.codex], now: late)
        let next = try #require(second.rows.first)
        let newTurn = await TaskIsland.shouldAnnounce(next, previous: session, since: since, now: late)
        #expect(newTurn)
    }

    @Test func islandSizeAndReverseAnimation() {
        let bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let layout = IslandGeometry(frame: bounds, safeTop: 0, left: nil, right: nil)
        let small = layout.rect(expanded: false, available: bounds.size)
        let single = layout.rect(expanded: true, available: bounds.size, count: 1)
        let four = layout.rect(expanded: true, available: bounds.size, count: 4)
        let many = layout.rect(expanded: true, available: bounds.size, count: 20)
        #expect(single.height < four.height && four == many)
        #expect(small.maxY == single.maxY && single.maxY == four.maxY)
        let a = IslandPose(size: small.size, open: 0), b = IslandPose(size: four.size, open: 1)
        let mid = a.towards(b, progress: 0.5)
        #expect(a.radius < mid.radius && mid.radius < b.radius)
        #expect(a.opacity == 0 && b.opacity == 1)
        #expect(mid.towards(a, progress: 0) == mid)
        #expect(mid.towards(a, progress: 0.3).size.height < mid.size.height)
        #expect(mid.towards(a, progress: 1) == a)
        #expect(mid.towards(b, progress: 1.1) == b)
    }

    @Test func islandHoverFollowsTheVisiblePanelOnReversal() {
        let display = CGRect(x: -1512, y: 80, width: 1512, height: 982)
        let layout = IslandGeometry(frame: display, safeTop: 0, left: nil, right: nil)
        let compact = IslandPose(size: layout.rect(expanded: false, available: display.size).size, open: 0)
        let full = IslandPose(size: layout.rect(expanded: true, available: display.size).size, open: 1)
        let middle = compact.towards(full, progress: 0.5)
        let bottom = CGPoint(x: layout.center, y: layout.top - full.size.height + 8)
        // 展开时可直接移向列表底部，收起后空白区域不应触发二次展开。
        #expect(layout.contains(bottom, size: middle.hoverSize(towards: full)))
        #expect(!layout.contains(bottom, size: middle.hoverSize(towards: compact)))
        #expect(!layout.contains(bottom, size: compact.size))
        let edge = CGPoint(x: layout.center + middle.size.width / 2 - 1, y: layout.top - 12)
        #expect(layout.contains(edge, size: middle.hoverSize(towards: compact)))
        #expect(!layout.contains(edge, size: compact.size))
    }

    @Test func islandPointerAtScreenTopAndOutsideEdges() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let layout = IslandGeometry(frame: screen, safeTop: 32,
                                    left: CGRect(x: 0, y: 950, width: 664, height: 32),
                                    right: CGRect(x: 848, y: 950, width: 664, height: 32))
        let rect = layout.rect(expanded: false, available: screen.size)
        #expect(layout.contains(CGPoint(x: layout.center, y: screen.maxY), size: rect.size))
        #expect(!layout.contains(CGPoint(x: rect.minX - 1, y: rect.midY), size: rect.size))
        #expect(!layout.contains(CGPoint(x: rect.maxX + 1, y: rect.midY), size: rect.size))
        #expect(!layout.contains(CGPoint(x: rect.midX, y: rect.minY - 1), size: rect.size))
    }

    @MainActor @Test func islandIconsFollowHeadlineAndDeduplicateActiveSources() {
        let codex = AgentSession(source: .codex, uuid: UUID(), project: "Demo", phase: .working, updated: Date())
        let claude = AgentSession(source: .claude, uuid: UUID(), project: "Demo", phase: .waiting, updated: Date())
        #expect(IslandHeader.sources(headline: nil, active: []).isEmpty)
        #expect(IslandHeader.sources(headline: .codex, active: []) == [.codex])
        #expect(IslandHeader.sources(headline: .codex, active: [codex, codex]) == [.codex])
        #expect(IslandHeader.sources(headline: .claude, active: [codex, claude, codex]) == [.claude, .codex])
        #expect(IslandHeader.sources(headline: .codex, active: [claude]) == [.codex, .claude])
    }

    @MainActor @Test func islandDistinguishesOnlyRepeatedProjectsInTheSameSource() {
        let codex = AgentSession(source: .codex, uuid: UUID(), project: "WindowPeek", updated: Date())
        let claude = AgentSession(source: .claude, uuid: UUID(), project: "WindowPeek", updated: Date())
        let second = AgentSession(source: .claude, uuid: UUID(), project: "WindowPeek", updated: Date())
        let other = AgentSession(source: .claude, uuid: UUID(), project: "API", updated: Date())
        #expect(SessionRows.repeatedProjects([codex, claude, other]).isEmpty)
        let repeated = SessionRows.repeatedProjects([codex, claude, other, second])
        #expect(repeated[.codex] == nil)
        #expect(repeated[.claude] == Set(["WindowPeek"]))
        #expect(SessionRows.repeatedProjects([other, second, claude]) == repeated)
    }

    @MainActor @Test func rowsRemainStableDuringInteraction() {
        let a = AgentSession(source: .codex, uuid: UUID(), project: "First", updated: Date())
        let b = AgentSession(source: .claude, uuid: UUID(), project: "Second", updated: Date())
        let c = AgentSession(source: .codex, uuid: UUID(), project: "New", updated: Date())
        var fresh = b
        fresh.phase = .waiting
        let live = [fresh, c, a]
        #expect(SessionRows.ordered(live, by: [a.id,b.id]) == [a,fresh,c])
        #expect(SessionRows.ordered(live, by: nil) == live)
        #expect(SessionRows.ordered([fresh,c], by: [a.id,b.id]) == [fresh,c])
    }

    @Test func manifestDisambiguatesSameNamedFolders() throws {
        let root = try scratch(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let app = try example(in: root)
        for name in ["WebKit", "HTTPStorages"] {
            let dir = root.appendingPathComponent(name).appendingPathComponent(app.bundleID)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let plan = try RemovalPlan.scan(app, shared: false, library: root)
        let personal = plan.items.filter { $0.group == .personal }
        #expect(personal.count == 2)
        #expect(Set(personal.map(\.displayPath)).count == 2)
        #expect(Set(personal.map { $0.url.lastPathComponent }).count == 1)
        #expect(plan.items.first?.group == .application)
    }

    @MainActor @Test func canceledScanCannotReplaceNewTarget() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = RemovalModel()
        let example = try example(in: root)
        model.inspect(example)
        model.back()
        try await Task.sleep(for: .milliseconds(80))
        #expect(model.target == nil && model.plan == nil && !model.loading)
        #expect(model.stage.isEmpty && model.selected.isEmpty && !model.canTrash)
    }
}
