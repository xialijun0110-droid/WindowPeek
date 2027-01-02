import Foundation
import Testing
@testable import WindowPeek

struct SettingsNavigationTests {
    @Test func resizingKeepsGeometryContinuous() {
        for width in [682.0, 744, 759, 760, 832, 970] {
            var changes = 0
            var previous = SettingsLayout(size: CGSize(width: width, height: 496))
            for height in 496...720 {
                let layout = SettingsLayout(size: CGSize(width: width, height: CGFloat(height)))
                if layout.usesTriggerMenu != previous.usesTriggerMenu { changes += 1 }
                let delta = layout.topHeight(grouped: true) - previous.topHeight(grouped: true)
                #expect(delta >= 0 && delta < 1)
                #expect(layout.expansion >= previous.expansion && layout.expansion <= 1)
                #expect(layout.expansion - previous.expansion < 0.01)
                previous = layout
            }
            #expect(changes == 1)
            #expect(previous.topHeight(grouped: true) == 103)
        }
        #expect(SettingsLayout.sidebarWidth(for: 682) == 155)
        #expect(SettingsLayout.sidebarWidth(for: 832) == 173)
    }

    @Test func preparationPrioritizesUncachedDestinations() {
        var loaded: Set<SettingsPage> = [.wheel]
        #expect(SettingsPreparation.next(after: .wheel, hint: .voice, cached: loaded) == .voice)
        #expect(SettingsPreparation.next(after: .wheel, hint: nil, cached: loaded) == .windows)
        loaded.insert(.windows)
        #expect(SettingsPreparation.next(after: .wheel, hint: .windows, cached: loaded) == .memory)
        while let page = SettingsPreparation.next(after: .wheel, hint: nil, cached: loaded) {
            guard loaded.insert(page).inserted else {
                Issue.record("重复准备了已缓存的设置页")
                break
            }
        }
        #expect(loaded == Set(SettingsPage.allCases))
    }

    @Test func everyPageHasExactlyOneDestination() {
        let tools = SettingsCategory.allCases.flatMap(\.pages)
        let pages = tools + [.general, .shortcuts, .about]
        #expect(pages.count == Set(pages).count)
        #expect(Set(pages) == Set(SettingsPage.allCases))
        for group in SettingsCategory.allCases {
            #expect((2...3).contains(group.pages.count))
            #expect(group.pages.allSatisfy { $0.category == group })
        }
        #expect(SettingsCategory.files.pages == [.history, .transfer, .wheel])
        #expect(SettingsCategory.system.pages == [.memory, .thermal, .uninstall])
    }

    @Test func searchCanReachTheOriginalDestinations() {
        for page in SettingsPage.allCases {
            #expect(SettingsPage.matches(page.title).first == page)
        }
        #expect(SettingsPage.matches("文件  轮盘") == [.wheel])
        #expect(SettingsPage.matches("  文件  ").first == .transfer)
        #expect(SettingsPage.matches("pdF") == [.wheel])
        #expect(SettingsPage.matches("docker") == [.development])
        #expect(SettingsPage.matches("CODEX") == [.island])
        #expect(SettingsPage.matches("贴图").first == .snipping)
        #expect(SettingsPage.matches("端口") == [.memory])
        #expect(SettingsPage.matches(" \n\t").isEmpty)
        #expect(SettingsPage.matches("工作区 轮盘").isEmpty)
    }
}
