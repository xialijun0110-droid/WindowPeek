import Foundation
import Testing
@testable import WindowPeek

@MainActor struct MemoryQuitUITests {
    private let app: MemoryGroup = {
        let p = MemoryProcess(pid: .max, started: 10, name: "Demo", bytes: 312, cpu: nil)
        return MemoryGroup(root: p, bundleID: "example.demo", path: nil, name: "示例",
                           isBackground: false, processes: [p])
    }()

    @Test func cancelInPanelWithoutSendingAnExit() async throws {
        let monitor = MemoryMonitor()
        // 同一 MainActor 上先进入确认等待，再由下一轮任务模拟点击，避免依赖 yield 调度顺序。
        let click = Task { @MainActor in
            defer { monitor.respondToQuit(false) }
            let prompt = try #require(monitor.prompt)
            #expect(prompt.title == "退出“示例”？")
            #expect(!monitor.quitStatus.isBusy)
            #expect(!(await monitor.askToQuit([app], force: true)))
            monitor.respondToQuit(false)
            monitor.respondToQuit(true)
        }
        let answer = await monitor.askToQuit([app], force: false)
        try await click.value
        #expect(!answer)
        #expect(monitor.prompt == nil)
        #expect(!monitor.quitStatus.isBusy)
    }

    @Test func panelDismissalCancelsPendingForceQuit() async {
        let monitor = MemoryMonitor()
        let close = Task { @MainActor in
            #expect(monitor.prompt?.force == true)
            monitor.close()
        }
        let answer = await monitor.askToQuit([app], force: true)
        await close.value
        #expect(!answer)
        #expect(monitor.prompt == nil)
        #expect(!monitor.quitStatus.isBusy)
    }

    @Test func approvalOnlyMarksIdentityForProgress() async {
        let monitor = MemoryMonitor()
        let click = Task { @MainActor in monitor.respondToQuit(true) }
        let answer = await monitor.askToQuit([app], force: true)
        await click.value
        #expect(answer)
        #expect(monitor.prompt == nil)
        #expect(monitor.quitStatus.pending == [app.id])
        #expect(monitor.quitStatus.exited.isEmpty)
    }
}
