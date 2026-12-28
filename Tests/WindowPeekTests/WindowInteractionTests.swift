import AppKit
import Carbon
import Testing
@testable import WindowPeek

struct WindowInteractionTests {
    @Test func holdEndsOnceAndDoesNotInterruptSearch() {
        var input = WindowSearchInput(held: .option)
        #expect(!input.released([.option, .shift]))
        #expect(input.released([]))
        #expect(input.finishHold(mode: .holdToBrowse) == .dismiss)
        #expect(input.finishHold(mode: .holdToBrowse) == .stay)
        input.held = [.control, .option]
        #expect(input.released(.control))
        #expect(input.finishHold(mode: .holdToSwitch) == .confirm)
        for mode in [SwitchMode.browse, .holdToBrowse, .holdToSwitch] {
            input = WindowSearchInput(held: .option, locked: true)
            #expect(input.finishHold(mode: mode) == .stay)
            #expect(input.held.isEmpty)
            #expect(input.locked)
        }
    }

    @Test @MainActor func typingWithAnOptionShortcutPreservesKeyAndInputMethod() throws {
        let input = WindowSearchInput(held: .option)
        for (key, special, text, shifted) in [(kVK_ANSI_W, "∑", "w", false),
                                             (kVK_ANSI_E, "", "e", false),
                                             (kVK_ANSI_A, "Å", "A", true),
                                             (kVK_ANSI_3, "£", "3", false)] {
            let flags: NSEvent.ModifierFlags = shifted ? [.option, .shift] : .option
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 1, windowNumber: 0, context: nil, characters: special,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(key)))
            let edited = input.editorEvent(event)
            #expect(edited.keyCode == event.keyCode)
            #expect(edited.characters == text)
            #expect(!edited.modifierFlags.contains(.option))
            #expect(edited.modifierFlags.contains(.shift) == shifted)
            #expect(WindowSearchInput().editorEvent(event) === event)
        }
    }

    @Test func onlyOneMatchingWindowQualifiesEvenWhenOtherWindowsAreHidden() {
        let entry = WindowEntry(id: 20, pid: 12, appName: "样例", title: "草稿", frame: .zero, onScreen: true)
        func row(_ id: CGWindowID, pid: pid_t = 12, layer: Int = 0) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
             kCGWindowLayer as String: layer, kCGWindowIsOnscreen as String: id == 20]
        }
        #expect(WindowFocus.onlyStandardLayerWindow(entry, in: [row(20)]))
        #expect(WindowFocus.onlyStandardLayerWindow(entry, in: [row(20), row(22, layer: 24)]))
        #expect(!WindowFocus.onlyStandardLayerWindow(entry, in: [row(20), row(21)]))
        #expect(!WindowFocus.onlyStandardLayerWindow(entry, in: [row(21)]))
        #expect(!WindowFocus.onlyStandardLayerWindow(entry, in: [row(20, pid: 13)]))
        #expect(!WindowFocus.onlyStandardLayerWindow(entry, in: [row(20, layer: 24)]))
        #expect(!WindowFocus.onlyStandardLayerWindow(entry, in: [row(20), [:]]))
        #expect(!WindowFocus.onlyStandardLayerWindow(entry, in: []))
    }
}
