import AppKit
import Testing
@testable import WindowPeek

@MainActor
struct PreviewCacheTests {
    private func entry(_ id: CGWindowID, pid: pid_t = 101, app: String = "编辑器",
                       title: String = "文档") -> WindowEntry {
        WindowEntry(id: id, pid: pid, appName: app, title: title,
                    frame: CGRect(x: 0, y: 0, width: 800, height: 500), onScreen: true)
    }

    private func bitmap(_ seed: Int = 0) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 48, height: 30, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: CGFloat(seed % 256) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 48, height: 30))
        return try #require(context.makeImage())
    }

    // 不调用 start()，避免安装系统监听或触发真实的窗口枚举和截屏。
    private func withLoader(_ test: (PreviewLoader, Preferences, UserDefaults) throws -> Void) throws {
        let suite = "WindowPeekTests.Previews.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = Preferences(defaults: defaults)
        try test(PreviewLoader(preferences: preferences), preferences, defaults)
    }

    @Test func sixtyWarmPreviewsAreAvailableBeforeForegroundCapture() throws {
        try withLoader { loader, _, _ in
            var images: [CGWindowID: NSImage] = [:]
            let entries = (1...60).map { entry(CGWindowID($0)) }
            for item in entries {
                let cg = try bitmap(Int(item.id))
                let image = NSImage(cgImage: cg, size: .zero)
                images[item.id] = image
                loader.remember(image, bitmap: cg, for: item)
            }
            loader.begin()
            let frame = loader.initialImages(Array(entries.reversed()), allowed: true)
            #expect(frame.count == 60)
            #expect(entries.allSatisfy { frame[$0.id] === images[$0.id] })
            #expect(loader.refreshOrder(entries).isEmpty)
        }
    }

    @Test func reusedIdsAndChangedDocumentsNeverShowThePreviousImage() throws {
        let original = entry(1)
        let image = NSImage(cgImage: try bitmap(), size: .zero)
        for other in [entry(2), entry(1, pid: 102), entry(1, app: "其他应用"), entry(1, title: "其他文档")] {
            var cache = PreviewCache()
            cache.store(image, for: original, bytes: 8, now: 100)
            cache.reconcile([other], allowed: true, now: 101)
            #expect(cache.images.isEmpty)
            #expect(cache.bytes == 0)
        }
    }

    @Test func closingExcludingAndExpiringWindowsReleaseTheirImages() throws {
        var cache = PreviewCache()
        let open = entry(1), closed = entry(2), excluded = entry(3, pid: 103, app: "排除应用")
        let image = NSImage(cgImage: try bitmap(), size: .zero)
        for item in [open, closed, excluded] {
            cache.store(image, for: item, bytes: 16, now: 100)
        }
        // 实时列表已去掉关闭的窗口与被排除的应用。
        cache.reconcile([open], allowed: true, now: 100 + PreviewCache.lifetime - 1)
        #expect(cache.images.count == 1)
        #expect(cache.images[open.id] === image)
        #expect(cache.bytes == 16)
        cache.reconcile([open], allowed: true, now: 100 + PreviewCache.lifetime)
        #expect(cache.images.isEmpty)
        #expect(cache.bytes == 0)
    }

    @Test func revokingCaptureAccessDiscardsTheCacheEvenIfAccessReturns() throws {
        try withLoader { loader, _, _ in
            let item = entry(1)
            let cg = try bitmap()
            loader.remember(NSImage(cgImage: cg, size: .zero), bitmap: cg, for: item)
            #expect(loader.initialImages([item], allowed: true).count == 1)
            #expect(loader.initialImages([item], allowed: false).isEmpty)
            #expect(loader.initialImages([item], allowed: true).isEmpty)
        }
    }

    @Test func replacingAnImageUsesOnlyTheDifferenceInCost() throws {
        var cache = PreviewCache(byteLimit: 20)
        let a = entry(1), b = entry(2)
        let first = NSImage(cgImage: try bitmap(), size: .zero)
        let second = NSImage(cgImage: try bitmap(1), size: .zero)
        cache.store(first, for: a, bytes: 10, now: 0)
        cache.store(first, for: b, bytes: 8, now: 0)
        cache.store(second, for: a, bytes: 13, now: 1)
        #expect(cache.bytes == 18)
        #expect(cache.images[a.id] === first)
        cache.store(second, for: a, bytes: 12, now: 2)
        #expect(cache.bytes == 20)
        #expect(cache.images[a.id] === second)
        #expect(cache.needsRefresh(b.id, now: 2, after: 2))
        #expect(!cache.needsRefresh(a.id, now: 2, after: 2))
        cache.store(first, for: a, bytes: 3, now: 3)
        cache.store(first, for: b, bytes: 0, now: 3)
        cache.store(first, for: entry(3), bytes: 21, now: 3)
        #expect(cache.bytes == 11)
        #expect(cache.images.count == 2)
    }

    @Test func itemLimitStillAllowsRefreshingExistingWindows() throws {
        var cache = PreviewCache()
        let image = NSImage(cgImage: try bitmap(), size: .zero)
        for id in 1...(PreviewCache.limit + 1) {
            cache.store(image, for: entry(CGWindowID(id)), bytes: 1, now: 0)
        }
        #expect(cache.images.count == PreviewCache.limit)
        #expect(cache.images[CGWindowID(PreviewCache.limit + 1)] == nil)
        let replacement = NSImage(cgImage: try bitmap(2), size: .zero)
        cache.store(replacement, for: entry(1), bytes: 2, now: 1)
        #expect(cache.images[1] === replacement)
        #expect(cache.bytes == PreviewCache.limit + 1)
    }

    @Test func disablingPreloadingPersistsAndDropsExistingAndIncomingImages() throws {
        try withLoader { loader, preferences, defaults in
            #expect(preferences.preloadPreviews)
            let item = entry(1)
            let cg = try bitmap()
            let image = NSImage(cgImage: cg, size: .zero)
            loader.remember(image, bitmap: cg, for: item)
            #expect(loader.initialImages([item], allowed: true).count == 1)
            preferences.preloadPreviews = false
            #expect(!Preferences(defaults: defaults).preloadPreviews)
            #expect(loader.initialImages([item], allowed: true).isEmpty)
            loader.remember(image, bitmap: cg, for: item)
            preferences.preloadPreviews = true
            #expect(loader.initialImages([item], allowed: true).isEmpty)
        }
    }

    @Test func foregroundFillsGapsBeforeRefreshingCachedWindowsInPriorityOrder() throws {
        try withLoader { loader, _, _ in
            let ordered = [entry(3), entry(4), entry(1), entry(2)]
            let cg = try bitmap()
            for item in [ordered[0], ordered[2]] {
                loader.remember(NSImage(cgImage: cg, size: .zero), bitmap: cg, for: item)
            }
            let now = CACurrentMediaTime()
            #expect(loader.refreshOrder(ordered, now: now).map(\.id) == [4, 2])
            #expect(loader.refreshOrder(ordered, now: now + 3).map(\.id) == [4, 2, 3, 1])
        }
    }
}
