import AppKit
import SwiftUI

@MainActor final class ToolWindows {
    static let shared = ToolWindows()
    private var windows = [String:NSWindow]()

    func close(_ id: String) { windows[id]?.close() }
    func hide(_ id: String) { windows[id]?.orderOut(nil) }
    func show<V: View>(_ id: String, title: String, size: CGSize, minimum: CGSize? = nil,
                       panel: Bool = false, replace: Bool = false, @ViewBuilder view: () -> V) {
        if replace { close(id) }
        let window: NSWindow
        if let existing = windows[id] { window = existing }
        else {
            var style: NSWindow.StyleMask = panel ? [.borderless] : [.titled,.closable,.miniaturizable,.fullSizeContentView]
            if minimum != nil { style.insert(.resizable) }
            let area = NSScreen.main?.visibleFrame.size ?? size
            let fitted = CGSize(width:min(size.width,area.width),height:min(size.height,area.height))
            window = ToolWindow(contentRect:CGRect(origin:.zero,size:fitted),styleMask:style,backing:.buffered,defer:false)
            window.title = title
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isMovableByWindowBackground = panel
            let host = NSHostingView(rootView:view())
            host.sizingOptions = []
            host.safeAreaRegions = []
            window.contentView = host
            window.contentMinSize = minimum ?? fitted
            window.center()
            windows[id] = window
            let token = NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:window,queue:.main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    if self?.windows[id] === window { self?.windows[id] = nil }
                }
            }
            (window as? ToolWindow)?.token = token
        }
        NSApp.activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
    private final class ToolWindow: NSWindow {
        var token: NSObjectProtocol?
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if styleMask.contains(.closable), attachedSheet == nil,
               event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
               event.charactersIgnoringModifiers == "w" {
                performClose(nil)
                return true
            }
            return super.performKeyEquivalent(with:event)
        }
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }
}

extension View {
    func toolBox(_ color: Color = .toolCard, radius: CGFloat = 13) -> some View {
        let shape = RoundedRectangle(cornerRadius:radius,style:.continuous)
        return background(color,in:shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08),lineWidth:0.8).allowsHitTesting(false))
    }
    func toolLine(_ height: CGFloat = 40) -> some View {
        frame(maxWidth:.infinity, minHeight:height, alignment:.leading)
    }
}

struct ActionPill: ButtonStyle {
    var tint: Color? = nil
    var width: CGFloat? = nil
    var height: CGFloat = 31
    var secondaryFill: Color? = nil
    var ink: Color? = nil
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:13, weight:.medium))
            .lineLimit(1).padding(.horizontal,12).frame(width:width,height:height)
            .foregroundStyle(ink ?? (tint == nil ? Color.primary : Color.white))
            .toolBox(tint ?? secondaryFill ?? .panel(0xFFFFFF,0x464649),radius:8)
            .opacity(configuration.isPressed ? 0.72 : enabled ? 1 : 0.48)
    }
}

struct ToolSearch: View {
    let title: String
    @Binding var query: String
    var body: some View {
        HStack(spacing:6) {
            Image(systemName:"magnifyingglass").foregroundStyle(Color.settingsSecondary)
            TextField(title,text:$query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("清除搜索")
            }
        }.padding(.horizontal,10).frame(height:30).background(Color.toolField,in:RoundedRectangle(cornerRadius:8))
    }
}

struct ToolTabs: View {
    let items: [String]
    @Binding var selected: String
    var height: CGFloat = 29
    var label = "筛选"
    var symbol: ((String) -> String?)?
    var body: some View {
        GeometryReader { geo in
            SettingsSegments(label:label,items:items,selection:$selected,
                width:max(20,(geo.size.width-4)/CGFloat(items.count)),height:height-4,neutral:true,symbol:symbol) { $0 }
        }.frame(height:height)
    }
}

@MainActor func toolConfirm(_ title: String, _ text: String, _ action: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    alert.addButton(withTitle:"取消")
    alert.addButton(withTitle:action)
    NSApp.activate()
    return alert.runModal() == .alertSecondButtonReturn
}

@MainActor func toolCopy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text,forType:.string)
}

// 只响应用户滚动，避免将 scrollTo 引发的布局变化当成用户在读历史内容。
struct ToolScrollObserver: NSViewRepresentable {
    let onScroll: (Bool) -> Void
    final class Anchor:NSView {
        var report: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil,let scroll = enclosingScrollView else { return }
            NotificationCenter.default.addObserver(self,selector:#selector(changed(_:)),name:NSScrollView.didLiveScrollNotification,object:scroll)
        }
        @objc private func changed(_ event:Notification) {
            guard let scroll = event.object as? NSScrollView,let doc = scroll.documentView else { return }
            let visible = scroll.documentVisibleRect
            report?(doc.isFlipped ? doc.bounds.maxY-visible.maxY < 8 : visible.minY-doc.bounds.minY < 8)
        }
    }
    func makeNSView(context:Context) -> Anchor { Anchor() }
    func updateNSView(_ view:Anchor,context:Context) { view.report = onScroll }
}
