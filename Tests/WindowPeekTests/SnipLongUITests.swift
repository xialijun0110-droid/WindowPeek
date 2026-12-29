import AppKit
import Testing
@testable import WindowPeek

@Test @MainActor func scrollCapturePanelStaysOnTheSelectedDisplay() {
    // 左侧显示器原点为负，贴右边时工具条要移到左侧，不能越过显示器边界。
    let screen = CGRect(x: -1280, y: 200, width: 1280, height: 720)
    for left in [true, false] {
        let rect = CGRect(x: left ? -1280 : -824, y: 200, width: 824, height: 720)
        let frame = SnipLongUI.controlsFrame(around: rect, in: screen)
        #expect(screen.contains(frame))
        #expect(!rect.intersects(frame))
        #expect(left ? frame.minX > rect.maxX : frame.maxX < rect.minX)
    }
}

@Test @MainActor func scrollCapturePanelAvoidsDocumentAndFallsBackToCorners() {
    let screen = CGRect(x: 0, y: 0, width: 1024, height: 768)
    for y in [0, 170] {
        let rect = CGRect(x: 0, y: y, width: 1024, height: 598)
        let frame = SnipLongUI.controlsFrame(around: rect, in: screen)
        #expect(screen.contains(frame))
        #expect(!rect.intersects(frame))
    }
    let frame = SnipLongUI.controlsFrame(around: screen, in: screen)
    #expect(screen.contains(frame))
    #expect(!frame.contains(CGPoint(x: screen.midX, y: screen.midY)))
    #expect(frame.height < 160)
}
