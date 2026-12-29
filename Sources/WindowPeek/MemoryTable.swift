import AppKit
import SwiftUI

/// 让 AppKit 处理惯性滚动和行复用，SwiftUI 只负责可见行的内容。
@MainActor
struct MemoryTable<Item: Identifiable, Row: View>: NSViewRepresentable {
    let items: [Item]
    let contextID: AnyHashable
    let sample: Date
    var selection = Set<String>()
    var protection = Set<String>()
    var threshold: UInt64 = 0
    var quit = MemoryQuitStatus()
    let row: (Int, Item) -> Row

    func makeNSView(context: Context) -> Viewport {
        Viewport(self)
    }

    func updateNSView(_ scroll: Viewport, context: Context) {
        scroll.receive(self, reduceMotion: context.environment.accessibilityReduceMotion)
    }

    final class Viewport: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
        private let table = NSTableView()
        private let column = NSTableColumn(identifier: .init("resource"))
        private var source: MemoryTable
        private var pending: MemoryTable?
        private var settle: Timer?
        private let reuseID = NSUserInterfaceItemIdentifier("memoryRow")

        init(_ source: MemoryTable) {
            self.source = source
            super.init(frame: .zero)
            drawsBackground = false
            hasVerticalScroller = true
            autohidesScrollers = true
            hasHorizontalScroller = false
            table.headerView = nil
            table.backgroundColor = .clear
            table.style = .plain
            table.intercellSpacing = .zero
            table.usesAutomaticRowHeights = false
            table.rowHeight = 47
            table.selectionHighlightStyle = .none
            table.focusRingType = .none
            table.allowsColumnReordering = false
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.dataSource = self
            table.delegate = self
            documentView = table
            NotificationCenter.default.addObserver(self, selector: #selector(beginScroll),
                name: NSScrollView.willStartLiveScrollNotification, object: self)
            NotificationCenter.default.addObserver(self, selector: #selector(endScroll),
                name: NSScrollView.didEndLiveScrollNotification, object: self)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            if contentSize.width > 0 && abs(column.width - contentSize.width) > 0.5 {
                column.width = contentSize.width
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { source.items.count }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard source.items.indices.contains(row) else { return nil }
            let view = source.row(row, source.items[row])
            if let cell = tableView.makeView(withIdentifier: reuseID, owner: nil) as? NSHostingView<Row> {
                cell.rootView = view
                return cell
            }
            let cell = NSHostingView(rootView: view)
            cell.sizingOptions = []
            cell.identifier = reuseID
            return cell
        }

        // 拖动滚动条、触控板惯性以及普通鼠标滚轮期间只保留最新一次采样，避免重新排序抢占滚动。
        private var live = false
        @objc private func beginScroll() { live = true }
        @objc private func endScroll() { live = false; commitPending() }

        override func scrollWheel(with event: NSEvent) {
            if let settle {
                settle.fireDate = Date().addingTimeInterval(0.18)
            } else {
                let timer = Timer(timeInterval: 0.18, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.settle = nil
                        self?.commitPending()
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                settle = timer
            }
            super.scrollWheel(with: event)
        }

        private func commitPending() {
            guard !live, settle == nil, let pending else { return }
            receive(pending, reduceMotion: true)
        }

        func receive(_ next: MemoryTable, reduceMotion: Bool) {
            let switching = source.contextID != next.contextID
            let controlsChanged = next.selection != source.selection || next.protection != source.protection ||
                next.threshold != source.threshold || next.quit != source.quit
            if !switching && !controlsChanged {
                guard next.sample != source.sample else { return }
                if live || settle != nil {
                    pending = next
                    return
                }
            }
            pending = nil
            let previous = source
            source = next
            let removed = !next.quit.exited.subtracting(previous.quit.exited).isEmpty
            if switching || removed {
                if !reduceMotion, window?.isVisible == true, let layer = contentView.layer {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = layer.animation(forKey: kCATransition) == nil ? 0.13 : 0.08
                    layer.add(fade, forKey: kCATransition)
                }
                if switching { contentView.scroll(to: .zero) }
            }
            let count = next.items.count
            let oldCount = previous.items.count
            // 只刷新复用的旧行。增删末尾行时保留 AppKit 复用池，短列表切回「全部」不用重新创建所有行。
            table.enumerateAvailableRowViews { view, index in
                guard next.items.indices.contains(index),
                      let cell = view.view(atColumn: 0) as? NSHostingView<Row> else { return }
                cell.rootView = next.row(index, next.items[index])
            }
            if count != oldCount {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    if count > oldCount {
                        table.insertRows(at: IndexSet(integersIn: oldCount..<count), withAnimation: [])
                    } else {
                        table.removeRows(at: IndexSet(integersIn: count..<oldCount), withAnimation: [])
                    }
                }
            }
        }
    }
}

// 与设置页一致，切页只在容器上交叉淡化。隐藏时保留滚动位置，不重排另一页的表格。
final class MemoryPageContainer: NSView {
    var list: NSHostingView<AnyView>?
    var detail: NSHostingView<AnyView>?

    func update(_ showDetail: Bool, content: AnyView, reduceMotion: Bool) {
        let previous = showDetail ? list : detail
        let current = showDetail ? detail : list
        let switching = previous?.isHidden == false
        if switching {
            window?.makeFirstResponder(nil)
            if !reduceMotion, let layer, window?.isVisible == true {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = layer.animation(forKey: kCATransition) == nil ? 0.14 : 0.08
                layer.add(fade, forKey: kCATransition)
            }
            previous?.isHidden = true
        }
        if let current {
            current.rootView = content
            current.isHidden = false
        } else {
            let host = NSHostingView(rootView: content)
            host.sizingOptions = []
            host.frame = bounds
            host.autoresizingMask = [.width, .height]
            addSubview(host)
            if showDetail { detail = host } else { list = host }
        }
    }
}

struct MemoryPages<List: View, Detail: View>: NSViewRepresentable {
    let showDetail: Bool
    @ViewBuilder let list: () -> List
    @ViewBuilder let detail: () -> Detail

    func makeNSView(context: Context) -> MemoryPageContainer {
        let view = MemoryPageContainer()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: MemoryPageContainer, context: Context) {
        view.update(showDetail, content: showDetail ? AnyView(detail()) : AnyView(list()),
                    reduceMotion: context.environment.accessibilityReduceMotion)
    }
}
