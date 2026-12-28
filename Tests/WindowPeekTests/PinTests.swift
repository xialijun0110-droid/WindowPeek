import AppKit
import Testing
@testable import WindowPeek

struct PinTests {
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
