import AppKit
import SwiftUI

/// 「全部」保留已布局的可见行，另外四个分类共用一张按需创建的表。
/// 两张表使用同一份采样和操作状态。
struct MemoryGroupList<Row: View>: NSViewRepresentable {
    typealias Table = MemoryTable<MemoryGroup, Row>
    let all: Table
    let filtered: Table?

    func makeNSView(context: Context) -> Container { Container() }

    func updateNSView(_ view: Container, context: Context) {
        view.update(self, reduceMotion: context.environment.accessibilityReduceMotion)
    }

    final class Container: NSView {
        private var main: Table.Viewport?
        private var other: Table.Viewport?

        private func install(_ source: Table) -> Table.Viewport {
            let view = Table.Viewport(source)
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
            return view
        }

        func update(_ model: MemoryGroupList, reduceMotion: Bool) {
            if main == nil { main = install(model.all) }
            if let filtered = model.filtered {
                main?.hideForFilterChange(keepingReady: model.all)
                if other == nil { other = install(filtered) }
                other?.receive(filtered, reduceMotion: reduceMotion)
                other?.isHidden = false
            } else {
                other?.hideForFilterChange()
                main?.receive(model.all, reduceMotion: reduceMotion)
                main?.isHidden = false
            }
        }
    }
}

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
        private var wheel = WheelMotion()
        private var wheelLink: CADisplayLink?
        private var reduceMotion = false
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
        @objc private func beginScroll() {
            live = true
            stopWheel()
        }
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
            // 普通滚轮沿用窗口总览的逐帧位移，精细滚动保留系统惯性。
            let y = contentView.bounds.minY
            let limit = table.frame.height - contentView.bounds.height
            guard !reduceMotion, !live, !event.hasPreciseScrollingDeltas,
                  event.phase.isEmpty, event.momentumPhase.isEmpty, event.scrollingDeltaX == 0,
                  event.scrollingDeltaY != 0, event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty,
                  let screen = window?.screen, limit > 0, y >= 0, y <= limit else {
                stopWheel()
                super.scrollWheel(with: event)
                return
            }
            wheel.push(-event.scrollingDeltaY * verticalLineScroll, from: y, limit: limit, now: CACurrentMediaTime())
            guard let target = wheel.target, target != y else {
                stopWheel()
                return
            }
            if wheelLink == nil {
                let link = screen.displayLink(target: self, selector: #selector(scrollFrame(_:)))
                wheelLink = link
                link.add(to: .main, forMode: .common)
            }
        }

        @objc private func scrollFrame(_ link: CADisplayLink) {
            guard link === wheelLink else { return }
            if !reduceMotion, !inLiveResize, !isHiddenOrHasHiddenAncestor, NSEvent.pressedMouseButtons == 0 {
                var bounds = contentView.bounds
                bounds.origin.y = wheel.tick(from: bounds.minY, now: CACurrentMediaTime())
                contentView.scroll(to: contentView.constrainBoundsRect(bounds).origin)
                reflectScrolledClipView(contentView)
                if wheel.target != nil { return }
            }
            stopWheel()
            commitPending()
        }

        private func stopWheel() {
            wheelLink?.invalidate()
            wheelLink = nil
            wheel = WheelMotion()
        }

        private func hasControlChanges(_ next: MemoryTable) -> Bool {
            next.selection != source.selection || next.protection != source.protection ||
                next.threshold != source.threshold || next.quit != source.quit
        }

        private func resetScroll() {
            stopWheel()
            settle?.invalidate()
            settle = nil
            live = false
            pending = nil
            contentView.layer?.removeAnimation(forKey: kCATransition)
            if contentView.bounds.origin != .zero {
                contentView.scroll(to: .zero)
                reflectScrolledClipView(contentView)
            }
        }

        func hideForFilterChange(keepingReady next: MemoryTable? = nil) {
            if isHidden {
                guard let next, next.sample != source.sample || next.contextID != source.contextID ||
                        hasControlChanges(next) else { return }
            } else {
                resetScroll()
            }
            if let next {
                // 隐藏时增删进程会让 AppKit 回收首屏。先在本轮布局中更新，再隐藏，
                // 让切回「全部」直接显示最新数据，不必重新挂载可见行。
                isHidden = false
                receive(next, reduceMotion: true)
                layoutSubtreeIfNeeded()
            }
            isHidden = true
        }

        override func viewDidHide() {
            super.viewDidHide()
            stopWheel()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stopWheel() }
            super.viewWillMove(toWindow: newWindow)
        }

        private var scrolling: Bool { live || settle != nil || wheelLink != nil }

        private func commitPending() {
            guard !scrolling, let pending else { return }
            receive(pending, reduceMotion: reduceMotion)
        }

        func receive(_ next: MemoryTable, reduceMotion: Bool) {
            self.reduceMotion = reduceMotion
            let switching = source.contextID != next.contextID
            let controlsChanged = hasControlChanges(next)
            if !switching && !controlsChanged {
                // 应用切到前台会改变建议名单，采样时间此时可能还没变。
                guard next.sample != source.sample ||
                    ((next.contextID as? MemoryQuery)?.scope == .suggested &&
                     !next.items.elementsEqual(source.items, by: { $0.id == $1.id })) else { return }
                if scrolling {
                    pending = next
                    return
                }
            }
            pending = nil
            let previous = source
            source = next
            let scopeChanged = switching && (previous.contextID as? MemoryQuery)?.scope != (next.contextID as? MemoryQuery)?.scope
            let removed = !next.quit.exited.subtracting(previous.quit.exited).isEmpty
            if switching { resetScroll() }
            if (switching && !scopeChanged) || removed {
                if removed { stopWheel() }
                if !reduceMotion, !isHidden, window?.isVisible == true, let layer = contentView.layer {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = layer.animation(forKey: kCATransition) == nil ? 0.13 : 0.08
                    layer.add(fade, forKey: kCATransition)
                }
            }
            let count = next.items.count
            let oldCount = previous.items.count
            // 只刷新复用的旧行。增删末尾行时保留 AppKit 复用池，短列表切回「全部」不用重新创建所有行。
            table.enumerateAvailableRowViews { view, index in
                guard next.items.indices.contains(index),
                      let cell = view.view(atColumn: 0) as? NSHostingView<Row> else { return }
                // 同一份快照切换分类，位置没变的应用可以直接沿用原行。
                if scopeChanged, !controlsChanged, previous.sample == next.sample, previous.items.indices.contains(index),
                   previous.items[index].id == next.items[index].id { return }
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
