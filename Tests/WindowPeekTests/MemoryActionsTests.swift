import Foundation
import Testing
@testable import WindowPeek

@MainActor struct MemoryActionsTests {
    private func app(_ pid: Int32 = .max, bundle: String? = "example.editor",
                     path: String? = "/Applications/Editor.app", started: UInt64 = 100) -> MemoryGroup {
        let root = MemoryProcess(pid: pid, started: started, name: "Editor", bytes: 100, cpu: nil)
        return MemoryGroup(root: root, bundleID: bundle, path: path, name: "编辑器", isBackground: false, processes: [root])
    }

    @Test func unknownProtectedSystemAndSelfAreReadOnly() {
        for group in [app(1), app(getpid()), app(started: 0), app(bundle: nil), app(path: nil),
                      app(path: "/usr/bin/editor"), app(bundle: "com.apple.Finder"),
                      app(bundle: "io.github.xialijun0110-droid.WindowPeek"),
                      app(path: "/System/Library/CoreServices/Example.app"),
                      app(path: "/Applications/Editor.app/Contents/Helpers/Child.app")] {
            #expect(MemoryQuitIdentity(group, protected: []) == nil)
        }
        #expect(MemoryQuitIdentity(app(), protected: ["EXAMPLE.editor"]) == nil)
    }

    @Test func identityIncludesLaunchTimePIDBundleAndPath() throws {
        let id = try #require(MemoryQuitIdentity(app(), protected: []))
        #expect(id.matches(pid: .max, started: 100, bundleID: id.bundleID, path: id.path))
        #expect(!id.matches(pid: .max, started: 101, bundleID: id.bundleID, path: id.path))
        #expect(!id.matches(pid: .max, started: nil, bundleID: id.bundleID, path: id.path))
        #expect(!id.matches(pid: 2, started: 100, bundleID: id.bundleID, path: id.path))
        #expect(!id.matches(pid: .max, started: 100, bundleID: "other", path: id.path))
        #expect(!id.matches(pid: .max, started: 100, bundleID: id.bundleID, path: "/Applications/Other.app"))
    }

    @Test func cancelAndInvalidRequestsSendNothing() async {
        var asked = 0
        let a = app(), b = app(.max - 1)
        for (groups, force) in [([a], true), ([a, b], true), ([a, a], false), ([], false)] {
            _ = await MemoryActions.perform(groups, force: force, protection: { [] },
                resolve: { group, _ in group.id }, confirm: { _, _ in asked += 1; return false },
                send: { _ in Issue.record("取消或无效操作不应发送退出请求"); return false }, exited: { _ in false })
        }
        #expect(asked == 1)
    }

    @Test func turningOnProtectionOrRelaunchingDuringAlertCancelsQuit() async {
        for protect in [false, true] {
            var confirmed = false
            let result = await MemoryActions.perform([app()], force: true,
                protection: { confirmed && protect ? ["example.editor"] : [] },
                resolve: { group, protected -> String? in
                    guard MemoryQuitIdentity(group, protected: protected) != nil else { return nil }
                    return confirmed && !protect ? "新实例" : "旧实例"
                }, confirm: { _, _ in
                    await Task.yield()
                    confirmed = true
                    return true
                },
                send: { _ in Issue.record("不能对受保护应用或新实例发送请求"); return false }, exited: { _ in false })
            #expect(confirmed)
            #expect(result?.message.contains("未发送") == true)
            #expect(result?.exitedIDs.isEmpty == true)
            #expect(result?.issues[app().id] == result?.message)
        }
    }

    @Test func batchSendsOnlyConfirmedTargetsAndDistinguishesRefusals() async {
        let groups = [app(), app(.max - 1), app(.max - 2)]
        var sent = [Int32](), approved = false
        let result = await MemoryActions.perform(groups, force: false, protection: { [] },
            resolve: { group, _ in approved && group == groups[1] ? nil : group.root.pid },
            confirm: { shown, force in
                #expect(!force && shown == groups)
                approved = true
                return true
            }, send: { pid in sent.append(pid); return pid == .max }, exited: { _ in true })
        #expect(sent == [.max, .max - 2])
        #expect(result?.exitedIDs == [groups[0].id])
        #expect(result?.issues.count == 2)
        #expect(result?.issues[groups[1].id]?.contains("受保护") == true)
        #expect(result?.issues[groups[2].id]?.contains("未送达") == true)
        #expect(result?.message.contains("已退出 1 个应用") == true)
        #expect(result?.message.contains("1 个请求未送达") == true)
        #expect(result?.message.contains("1 个已变化或受保护") == true)
    }

    @Test func protectedWhileConfirmationIsOpenAndStillRunningAreNotSuccesses() async throws {
        let groups = [app(), app(.max - 1, bundle: "example.other"), app(.max - 2)]
        var protected = Set<String>()
        var sent = [String]()
        let action = await MemoryActions.perform(groups, force: false, protection: { protected },
            resolve: { group, protection in
                MemoryQuitIdentity(group, protected: protection) == nil ? nil : group.id
            }, confirm: { _, _ in
                await Task.yield()
                protected.insert("example.other")
                return true
            }, send: { id in sent.append(id); return true }, exited: { $0 == groups[2].id })
        let result = try #require(action)
        #expect(sent == [groups[0].id, groups[2].id])
        #expect(result.exitedIDs == [groups[2].id])
        #expect(result.issues.count == 2)
        #expect(result.issues[groups[0].id]?.contains("仍在运行") == true)
        #expect(result.issues[groups[1].id]?.contains("受保护") == true)
        #expect(result.message.contains("1 个仍在运行"))
    }

    @Test func staleBeforeConfirmationAbortsEntireBatch() async {
        let groups = [app(), app(.max - 1)]
        let result = await MemoryActions.perform(groups, force: false, protection: { [] },
            resolve: { group, _ in group == groups[1] ? nil : group.id },
            confirm: { _, _ in Issue.record("无效目标不应进入确认"); return true },
            send: { _ in Issue.record("确认前已有无效目标，不应发送请求"); return false }, exited: { _ in true })
        #expect(result?.exitedIDs.isEmpty == true)
        #expect(result?.issues.count == 1)
        #expect(result?.issues[groups[1].id] != nil)
    }
}
