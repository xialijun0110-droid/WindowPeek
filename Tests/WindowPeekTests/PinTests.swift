import AppKit
import Testing
@testable import WindowPeek

struct PinTests {
    @Test func selectionStaysOnItsOwnScreenAndIgnoresClipboardStagger() {
        let area = CGRect(x: -1440, y: -260, width: 1440, height: 840)
        let rect = CGRect(x: -735, y: 93, width: 332, height: 186)
        #expect(PinLayout.placement(size: rect.size, selection: rect, area: area, stagger: 4) == rect)
        let edge = rect.offsetBy(dx: 400, dy: 325)
        let adjusted = PinLayout.placement(size: edge.size, selection: edge, area: area, stagger: 0)
        #expect(area.contains(adjusted))
        #expect(adjusted.size == rect.size)
        let large = PinLayout.placement(size: area.size, selection: area, area: area, stagger: 0)
        #expect(area.contains(large))
        // 按比例缩小再加回半宽时可能有一个浮点末位的舍入差。
        #expect(abs(large.midX - area.midX) <= area.midX.ulp)
        #expect(abs(large.midY - area.midY) <= area.midY.ulp)
        let clipboard = PinLayout.placement(size: rect.size, selection: nil, area: area, stagger: 2)
        #expect(clipboard.midX == area.midX + 40 && clipboard.midY == area.midY - 40)
    }

    @Test @MainActor func imageInputValidatesPixelsBeforeDisplaying() throws {
        let note = try #require(PinBoard.note("测试贴图"))
        let data = try #require(note.tiffRepresentation)
        let image = try #require(PinBoard.readImage(data))
        #expect(image.size == note.size)
        #expect(PinBoard.readImage(Data("这不是图片".utf8)) == nil)
    }

    @Test @MainActor func overlayRemainsLegibleWhenPinIsDimmedOrLocked() throws {
        _ = NSApplication.shared
        let area = CGRect(x: 0, y: 0, width: 900, height: 600)
        let image = NSImage(size: CGSize(width: 320, height: 180))
        let panel = PinPanel(image: image, text: nil, area: area, selection: nil, stagger: 0)
        defer { panel.close() }
        let surface = try #require(panel.contentView as? PinSurface)
        #expect(!surface.showsToolbar && surface.layer?.borderWidth == 0)
        #expect(panel.hasShadow)
        #expect(panel.isFloatingPanel && !panel.hidesOnDeactivate && panel.level == .floating)
        #expect(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        let menu = panel.pinMenu()
        let opacity = try #require(menu.items.first { $0.title.hasPrefix("不透明度") }?.submenu)
        let quarter = try #require(opacity.item(withTitle: "25%"))
        opacity.performActionForItem(at: opacity.index(of: quarter))
        #expect(surface.imageOpacity == 0.25 && surface.alphaValue == 1 && panel.alphaValue == 1)
        let lock = try #require(menu.item(withTitle: "锁定位置与缩放"))
        menu.performActionForItem(at: menu.index(of: lock))
        #expect(surface.locked)
        #expect(panel.pinMenu().items.first { $0.title.hasPrefix("缩放") }?.isEnabled == false)
        #expect(!panel.isVisible)
    }

    @Test @MainActor func hoverGlowOnlyDrawsOutsideAndCannotTakeClicks() throws {
        _ = NSApplication.shared
        let pin = NSPanel(contentRect: CGRect(x: 80, y: 80, width: 160, height: 90), styleMask: .borderless,
                          backing: .buffered, defer: false)
        pin.isReleasedWhenClosed = false
        let glow = PinGlow(for: pin)
        defer { glow.close(); pin.close() }
        #expect(glow.ignoresMouseEvents && !glow.canBecomeKey)
        let view = try #require(glow.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let edge = Int((pin.frame.minX - glow.frame.minX) * scale)
        let y = rep.pixelsHigh / 2
        let halo = try #require(rep.colorAt(x: edge - 2, y: y)?.usingColorSpace(.deviceRGB))
        #expect(halo.blueComponent > halo.redComponent && halo.alphaComponent > 0)
        #expect(rep.colorAt(x: edge + 1, y: y)?.alphaComponent == 0)
        #expect(rep.colorAt(x: rep.pixelsWide / 2, y: y)?.alphaComponent == 0)
    }

    @Test func zoomKeepsCursorOnSamePixelOnLeftScreen() {
        let screen = CGRect(x: -1440, y: -300, width: 1440, height: 900)
        let size = CGSize(width: 300, height: 200)
        let point = CGPoint(x: -700, y: 100)
        let fraction = CGPoint(x: 0.25, y: 0.75)
        for zoom: CGFloat in [0.5, 1, 2] {
            let frame = PinLayout.frame(size: size, anchor: point, ratio: fraction, zoom: zoom, area: screen)
            #expect(frame.minX + frame.width * fraction.x == point.x)
            #expect(frame.minY + frame.height * fraction.y == point.y)
        }
        let offscreen = PinLayout.frame(size: size, anchor: CGPoint(x: 999, y: -1800),
                                         ratio: fraction, zoom: 1, area: screen)
        #expect(screen.intersection(offscreen).size == CGSize(width: 32, height: 32))
        #expect(PinLayout.initialZoom(size: size, area: screen) == 1)
        #expect(PinLayout.initialZoom(size: CGSize(width: 2880, height: 1800), area: screen) <= 0.41)
    }

    @Test @MainActor func noteRejectsOversizedText() {
        #expect(PinBoard.note("") == nil)
        #expect(PinBoard.note(String(repeating: "🗒", count: 2049)) == nil)
        #expect(PinBoard.note("林夕\n第二行") != nil)
    }

    @Test func onlyOverviewReservesReverseShortcut() {
        let overview = HotKeyAction.overview.combinations(for: .optionTab)
        #expect(overview.map(\.modifiers) == [.option, [.option, .shift]])
        #expect(HotKeyAction.overview.combinations(for: .defaultSnip) == [.defaultSnip])
        #expect(HotKeyAction.snip.combinations(for: .optionTab) == [.optionTab])
        #expect(HotKeyAction.pin.combinations(for: .optionTab) == [.optionTab])
    }
}
