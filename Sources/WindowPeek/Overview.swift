import AppKit
import Carbon

// 仅调整总览内发给文本框的事件，不更改系统按键状态，也不跳过输入法。
struct WindowSearchInput {
    enum ReleaseAction { case stay, dismiss, confirm }
    var held: NSEvent.ModifierFlags = []
    var locked = false

    func released(_ flags: NSEvent.ModifierFlags) -> Bool {
        !held.isEmpty && !flags.isSuperset(of: held)
    }

    mutating func finishHold(mode: SwitchMode) -> ReleaseAction {
        defer { held = [] }
        guard !locked, !held.isEmpty else { return .stay }
        switch mode {
        case .browse: return .stay
        case .holdToBrowse: return .dismiss
        case .holdToSwitch: return .confirm
        }
    }

    func editorEvent(_ event: NSEvent) -> NSEvent {
        guard event.type == .keyDown, !held.isEmpty, event.modifierFlags.isSuperset(of: held),
              let plain = event.charactersIgnoringModifiers else { return event }
        // 保留 Shift / 大小写状态，但不要让 ⌥W 变成 ∑，或让 ⌥E 启用重音组合。
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(held)
        guard flags.intersection([.command, .control, .option]).isEmpty else { return event }
        return NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: flags,
                               timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                               characters: plain, charactersIgnoringModifiers: plain, isARepeat: event.isARepeat,
                               keyCode: event.keyCode) ?? event
    }
}

// 只平滑没有相位和像素精度的普通滚轮。触控板的惯性滚动仍交给 AppKit。
struct WheelMotion {
    private(set) var target: CGFloat?
    private var position: CGFloat = 0
    private var lastTick: CFTimeInterval = 0
    private var quietUntil: CFTimeInterval = 0

    mutating func noteScroll(now: CFTimeInterval) { quietUntil = now + 0.10 }
    func busy(now: CFTimeInterval) -> Bool { target != nil || now < quietUntil }

    mutating func push(_ distance: CGFloat, from origin: CGFloat, limit: CGFloat, now: CFTimeInterval) {
        guard distance != 0, limit > 0 else { return }
        // 反向时立即丢弃之前未走完的距离，避免滚轮反向后画面还向前滑。
        let previous = target ?? origin
        let start = (previous - origin) * distance < 0 ? origin : previous
        if target == nil || start == origin {
            lastTick = now
            position = origin
        }
        target = min(limit, max(0, start + distance))
    }

    mutating func tick(from origin: CGFloat, now: CFTimeInterval) -> CGFloat {
        guard let target else { return origin }
        let elapsed = max(0, now - lastTick)
        lastTick = now
        // 保留小数位置，避免高刷新率下被 NSClipView 逐帧取整后无法到达终点。
        let remaining = (target - position) * exp(-elapsed / 0.032)
        if abs(remaining) < 0.75 {
            self.target = nil
            return target
        }
        position = target - remaining
        return position
    }
}

private final class Canvas: NSView {
    override var isFlipped: Bool { true }
}

private final class FrostedPanel: NSView {
    private let opacity: CGFloat
    private let blur: Bool
    override var isFlipped: Bool { true }

    init(opacity: Double, blur: Bool) {
        self.opacity = opacity
        self.blur = blur
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 26
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
        if blur {
            let effect = NSVisualEffectView(frame: bounds)
            effect.material = .underWindowBackground
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.autoresizingMask = [.width, .height]
            addSubview(effect)
        }
        let tint = NSView(frame: bounds)
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        addSubview(tint)
        updateTint()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
    }

    private func updateTint() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let base = NSColor(white: dark ? 0.10 : 0.94, alpha: opacity)
        subviews.last?.layer?.backgroundColor = base.cgColor
    }
}

final class Overview: NSPanel, NSTextFieldDelegate {
    override var canBecomeKey: Bool { true }
    private let preferences: Preferences
    private let previews: PreviewLoader
    private let space: NSRect
    private let container: NSView
    private let canvas = Canvas()
    private let scroll = NSScrollView()
    private let selection = NSView()
    private let search = NSTextField()
    private let searchBox = NSView()
    private let hint = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "")
    private let workspaces = NSButton()
    private let gear = NSButton()
    private var grid: Grid?
    private var all: [WindowEntry] = []
    private var cards: [WindowCard] = []
    private var cardsByID: [CGWindowID: WindowCard] = [:]
    private var icons: [pid_t: NSImage] = [:]
    private var memoryByPID: [pid_t: String] = [:]
    private var shots: [CGWindowID: NSImage] = [:]
    private var current = 0
    private var step = 0
    private var task: Task<Void, Never>?
    private var releaseTimer: Timer?
    private var input = WindowSearchInput()
    private let switchMode: SwitchMode
    private var lastMove: CFTimeInterval = 0
    private var wheel = WheelMotion()
    private var wheelLink: CADisplayLink?
    private var ready = false
    private var pendingReturn = false
    private var finished = false
    private var renderError = false
    private var canCapture = false
    private var triggerLabel: String
    private let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var onDismiss: ((WindowEntry?, Bool) -> Void)?
    var onSettings: (() -> Void)?

    init(preferences: Preferences, screen: NSScreen, triggerLabel: String, previews: PreviewLoader) {
        self.preferences = preferences
        switchMode = preferences.switchMode
        self.previews = previews
        self.triggerLabel = triggerLabel
        space = screen.visibleFrame
        container = FrostedPanel(opacity: preferences.opacity, blur: preferences.blur)
        super.init(contentRect: CGRect(x: 0, y: 0, width: 550, height: 260),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        isMovable = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        contentView = container
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = canvas
        container.addSubview(scroll)
        selection.wantsLayer = true
        selection.layer?.cornerRadius = 17
        selection.layer?.cornerCurve = .continuous
        selection.layer?.borderWidth = 1
        selection.layer?.shadowOpacity = 0.10
        selection.layer?.shadowOffset = CGSize(width: 0, height: -2)
        selection.layer?.shadowRadius = 8
        canvas.addSubview(selection)

        searchBox.wantsLayer = true
        searchBox.layer?.cornerRadius = 17
        container.addSubview(searchBox)
        let glass = NSImageView(frame: CGRect(x: 15, y: 8, width: 17, height: 18))
        glass.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        glass.contentTintColor = .labelColor
        searchBox.addSubview(glass)
        search.delegate = self
        search.placeholderString = "搜索应用、窗口…"
        search.focusRingType = .none
        search.isBezeled = false
        search.drawsBackground = false
        search.font = .systemFont(ofSize: 14)
        search.usesSingleLineMode = true
        search.cell?.isScrollable = true
        searchBox.addSubview(search)
        for label in [hint, countLabel, empty] {
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = .secondaryLabelColor
            container.addSubview(label)
        }
        hint.alignment = .right
        empty.alignment = .center
        empty.font = .systemFont(ofSize: 15)
        gear.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "设置")
        gear.isBordered = false
        gear.imagePosition = .imageOnly
        gear.target = self
        gear.action = #selector(openSettings)
        gear.toolTip = "\(AppBrand.name)设置"
        container.addSubview(gear)
        workspaces.image = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "工作区")
        workspaces.isBordered = false
        workspaces.imagePosition = .imageOnly
        workspaces.target = self
        workspaces.action = #selector(openWorkspaces)
        workspaces.toolTip = "切换工作区"
        container.addSubview(workspaces)
    }

    func present(reverse: Bool, fromShortcut: Bool) {
        let started = CACurrentMediaTime()
        step = reverse ? -1 : (fromShortcut && switchMode == .holdToSwitch ? 1 : 0)
        if fromShortcut {
            let modifiers = preferences.shortcut.holdModifiers
            input.held = modifiers
            // 正常由 flagsChanged 处理松键，面板还没成为键盘窗口时由轮询兜底。
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
                guard !NSEvent.modifierFlags.isSuperset(of: modifiers) else { return }
                timer.invalidate()
                MainActor.assumeIsolated { self?.handleRelease() }
            }
            releaseTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        task = Task(priority: .userInitiated) { [weak self, preferences] in
            do {
                let items = try await WindowList.read(offscreen: preferences.includeOffscreen,
                                                      excluded: Set(preferences.excluded))
                guard let self, !Task.isCancelled else { return }
                if self.input.released(NSEvent.modifierFlags) {
                    self.handleRelease()
                    guard !self.finished else { return }
                }
                let capture = !self.pendingReturn && CGPreflightScreenCaptureAccess()
                if !self.pendingReturn {
                    self.shots = self.previews.initialImages(items, allowed: capture)
                }
                self.display(items, capture: capture)
                guard capture, !items.isEmpty, !self.finished, let grid = self.grid else { return }
                let elapsed = Int((CACurrentMediaTime() - started) * 1_000)
                PreviewLoader.log.info("Initial previews \(self.shots.count, privacy: .public)/\(items.count, privacy: .public) in \(elapsed, privacy: .public) ms")
                let order = grid.previewOrder(selected: self.current, visible: self.canvas.visibleRect)
                let pixels = Int(ceil(grid.cell.width * self.backingScaleFactor))
                let refresh = self.previews.refreshOrder(order.map { items[$0] })
                try await WindowList.thumbnails(refresh, width: pixels) { [weak self] entry, image in
                    guard let self, !self.finished, !Task.isCancelled else { return }
                    // 在抓图队列的交付点让出主线程，滚动期间不换图也不继续排入更多截图。
                    while self.wheel.busy(now: CACurrentMediaTime()) {
                        do { try await Task.sleep(nanoseconds: 32_000_000) }
                        catch { return }
                        guard !self.finished, !Task.isCancelled else { return }
                    }
                    let preview = NSImage(cgImage: image, size: .zero)
                    self.previews.remember(preview, bitmap: image, for: entry)
                    self.setPreview(entry.id, preview)
                }
            } catch {
                guard let self, !Task.isCancelled, !self.finished else { return }
                if !self.ready {
                    self.renderError = true
                    self.display([], capture: false)
                } else {
                    self.hint.stringValue = "预览不可用"
                    self.hint.toolTip = error.localizedDescription
                }
            }
        }
    }

    func setPreview(_ id: CGWindowID, _ image: NSImage) {
        shots[id] = image
        cardsByID[id]?.preview = image
    }

    func display(_ items: [WindowEntry], capture: Bool, icons: [pid_t: NSImage] = [:]) {
        guard !finished else { return }
        // 快速点按时，窗口列表返回前可能已经松手。直接确认目标，避免构建整张网格再销毁。
        if pendingReturn, !items.isEmpty {
            dismiss(items[Grid.wrapped(step, count: items.count)])
            return
        }
        all = items
        self.icons = icons
        // 总览只读本次打开时已有的快照。一个应用只格式化一次，搜索重排时继续复用。
        memoryByPID.removeAll(keepingCapacity: true)
        let monitor = MemoryMonitor.shared
        if monitor.showInOverview {
            for pid in Set(items.map(\.pid)) {
                if let bytes = monitor.bytes(for: pid) { memoryByPID[pid] = MemoryFormat.bytes(bytes) }
            }
        }
        canCapture = capture
        ready = true
        render()
        if input.released(NSEvent.modifierFlags) {
            handleRelease()
            if finished { return }
        }
        alphaValue = animated ? 0.35 : 1
        makeKeyAndOrderFront(nil)
        makeFirstResponder(search)
        if animated {
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.09
                $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 1
            }
        }
    }

    private func render() {
        stopWheel()
        let entries = search.stringValue.isEmpty ? all : all.filter { $0.matches(search.stringValue) }
        let layout = Grid(count: entries.count, screen: space.size,
                          preferredWidth: preferences.thumbnailWidth, fixedColumns: preferences.columns)
        grid = layout
        let width = layout.viewport.width
        let height = layout.viewport.height + 68
        let rect = NSRect(x: floor(space.midX - width/2), y: floor(space.midY - height/2), width: width, height: height)
        setFrame(rect, display: false)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        selection.layer?.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.20 : 0.65).cgColor
        selection.layer?.borderColor = NSColor.white.withAlphaComponent(dark ? 0.28 : 0.72).cgColor
        searchBox.layer?.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.16 : 0.76).cgColor
        let searchWidth = min(358, width - 238)
        searchBox.frame = CGRect(x: floor((width - searchWidth)/2), y: 14, width: searchWidth, height: 34)
        search.frame = CGRect(x: 39, y: 7, width: searchWidth - 52, height: 20)
        countLabel.frame = CGRect(x: 22, y: 22, width: 94, height: 19)
        countLabel.stringValue = "\(entries.count) 个窗口"
        workspaces.frame = CGRect(x: width - 77, y: 18, width: 26, height: 26)
        gear.frame = CGRect(x: width - 43, y: 18, width: 26, height: 26)
        hint.frame = CGRect(x: searchBox.frame.maxX + 4, y: 22, width: max(0, width - searchBox.frame.maxX - 87), height: 19)
        updateHint()
        scroll.frame = NSRect(origin: CGPoint(x: 0, y: 54), size: layout.viewport)
        canvas.frame = NSRect(origin: .zero, size: layout.canvas)
        scroll.contentView.scroll(to: .zero)
        empty.frame = CGRect(x: 0, y: 54 + layout.viewport.height / 2 - 13, width: width, height: 26)
        empty.isHidden = !entries.isEmpty
        empty.stringValue = renderError ? "无法读取窗口，请稍后再试" : (all.isEmpty ? "没有可展示的窗口" : "没有匹配的窗口")
        selection.isHidden = entries.isEmpty
        cards.forEach { $0.removeFromSuperview() }
        cardsByID.removeAll(keepingCapacity: true)
        cards = entries.enumerated().map { i, entry in
            if icons[entry.pid] == nil { icons[entry.pid] = NSRunningApplication(processIdentifier: entry.pid)?.icon }
            let number = switchMode == .holdToBrowse || input.locked ? nil : i + 1
            let card = WindowCard(entry: entry, number: number, icon: icons[entry.pid],
                                  frame: layout.frame(i), memoryByPID: memoryByPID)
            cardsByID[entry.id] = card
            card.preview = shots[entry.id]
            card.onHover = { [weak self] in
                guard let self, !self.wheel.busy(now: CACurrentMediaTime()) else { return false }
                self.select(i, reveal: false)
                return true
            }
            card.onPick = { [weak self] close in self?.dismiss(entry, close: close) }
            card.onOpenMenu = { [weak self] in
                // 打开菜单后即使松开触发键，也不能误切换到其他窗口。
                self?.stopWheel()
                self?.lockSearch()
            }
            card.onShowMemory = { [weak self] in self?.showMemory(for: entry.pid) }
            canvas.addSubview(card)
            return card
        }
        select(layout.move(from: 0, horizontal: step), animate: false)
        step = 0
        invalidateShadow()
    }

    private func select(_ index: Int, animate: Bool = true, reveal: Bool = true) {
        guard let grid, cards.indices.contains(index), !cards[index].selected else { return }
        let now = CACurrentMediaTime()
        let elapsed = now - lastMove
        lastMove = animate ? now : 0
        // 连按时缩短过渡，同一帧内的多次输入直接落在最后一项。
        let duration = animate && animated && elapsed > 1.0 / 60 ? min(0.095, elapsed * 0.75) : 0
        if cards.indices.contains(current) { cards[current].setSelected(false, duration: duration) }
        current = index
        cards[current].setSelected(true, duration: duration)

        let frame = grid.frame(current).insetBy(dx: 1, dy: 0)
        let old = selection.frame
        let layer = selection.layer
        let origin = layer?.presentation()?.position ?? layer?.position
        layer?.removeAnimation(forKey: "slide")
        selection.frame = frame
        // 选中位置立即生效。仅短距离移动做插值，换行和首尾循环不横扫整个网格。
        if duration > 0, let layer, let origin,
           abs(old.midX - frame.midX) <= grid.cell.width,
           abs(old.midY - frame.midY) <= grid.cell.height {
            let slide = CABasicAnimation(keyPath: "position")
            slide.fromValue = NSValue(point: origin)
            slide.duration = duration
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.72, 0.32, 1)
            layer.add(slide, forKey: "slide")
        }
        // 只有键盘导航需要自动露出卡片，鼠标悬停在半露出的卡片上时不挪动视口。
        if reveal && !canvas.visibleRect.contains(frame) { canvas.scrollToVisible(frame) }
    }

    func move(_ direction: Int, vertical: Bool = false) {
        stopWheel()
        guard let grid else { step += direction; return }
        select(grid.move(from: current, horizontal: vertical ? 0 : direction, vertical: vertical ? direction : 0))
    }

    private func updateHint() {
        let action = input.locked ? "Esc 退出" :
            (switchMode == .holdToBrowse && !input.held.isEmpty ? "松开收起" : triggerLabel)
        hint.stringValue = canCapture ? action : "需录屏权限"
        hint.toolTip = canCapture ? "输入或点击搜索框可保持总览，回车确认，Esc 退出" : "点击齿轮，开启屏幕录制权限"
    }

    private func lockSearch() {
        guard !input.locked else { return }
        input.locked = true
        releaseTimer?.invalidate()
        releaseTimer = nil
        updateHint()
    }

    func controlTextDidChange(_ obj: Notification) {
        lockSearch()
        render()
    }

    // 标记文字可能还没有写入文本框，先保护正在组字的搜索，再消耗这次松键。
    private func handleRelease() {
        guard !finished else { return }
        if (firstResponder as? NSTextView)?.hasMarkedText() == true { lockSearch() }
        switch input.finishHold(mode: switchMode) {
        case .dismiss: dismiss()
        case .confirm: confirm()
        case .stay: break
        }
    }

    private func confirm() {
        if !ready { pendingReturn = true; return }
        guard cards.indices.contains(current) else { return }
        // 浏览时滚轮不会改动选中项。若它早已滑出视野，先露出它，避免直接跳进看不到的窗口。
        if switchMode == .holdToBrowse, !canvas.visibleRect.intersects(cards[current].frame) {
            stopWheel()
            canvas.scrollToVisible(cards[current].frame)
            return
        }
        dismiss(cards[current].entry)
    }

    @objc private func openWorkspaces() {
        dismiss()
        WorkspaceStore.shared.show()
    }

    @objc private func openSettings() {
        dismiss()
        onSettings?()
    }

    private func showMemory(for pid: pid_t) {
        guard !finished else { return }
        dismiss()
        // 让右键菜单先结束跟踪，避免新打开的临时面板被同一次点击收起。
        DispatchQueue.main.async { MemoryMonitor.shared.show(pid: pid) }
    }

    override func resignKey() {
        super.resignKey()
        if !finished { dismiss() }
    }

    func dismiss(_ entry: WindowEntry? = nil, close: Bool = false) {
        guard !finished else { return }
        finished = true
        stopWheel()
        task?.cancel()
        task = nil
        releaseTimer?.invalidate()
        releaseTimer = nil
        orderOut(nil)
        onDismiss?(entry, close)
        shots.removeAll()
        cards.forEach { $0.preview = nil }
    }

    func noteScroll() { wheel.noteScroll(now: CACurrentMediaTime()) }

    private func stopWheel() {
        wheelLink?.invalidate()
        wheelLink = nil
        wheel = WheelMotion()
    }

    private func handleWheel(_ event: NSEvent) -> Bool {
        let clip = scroll.contentView
        let limit = canvas.frame.height - clip.bounds.height
        guard limit > 0, scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) else {
            return false
        }
        if !animated || event.hasPreciseScrollingDeltas || !event.phase.isEmpty || !event.momentumPhase.isEmpty ||
            event.scrollingDeltaY == 0 || !event.modifierFlags.intersection([.control, .command]).isEmpty {
            if wheelLink != nil { stopWheel() }
            noteScroll()
            return false
        }
        noteScroll()
        wheel.push(-event.scrollingDeltaY * scroll.verticalLineScroll, from: clip.bounds.minY,
                   limit: limit, now: CACurrentMediaTime())
        if wheelLink == nil {
            let link = scroll.displayLink(target: self, selector: #selector(scrollFrame(_:)))
            wheelLink = link
            link.add(to: .main, forMode: .common)
        }
        return true
    }

    @objc private func scrollFrame(_ link: CADisplayLink) {
        let clip = scroll.contentView
        let y = wheel.tick(from: clip.bounds.minY, now: CACurrentMediaTime())
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
        if wheel.target == nil {
            link.invalidate()
            wheelLink = nil
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, handleWheel(event) { return }
        if event.type == .leftMouseDown {
            if wheelLink != nil { stopWheel() }
            if searchBox.bounds.contains(searchBox.convert(event.locationInWindow, from: nil)) {
                lockSearch()
                if search.currentEditor() == nil { makeFirstResponder(search) }
            }
        }
        if event.type == .flagsChanged, input.released(event.modifierFlags) {
            handleRelease()
            if input.locked { super.sendEvent(event) }
            return
        }
        guard event.type == .keyDown else { super.sendEvent(event); return }
        // 组字和输入法候选由系统处理，避免数字选词或回车时误切窗口。
        if (firstResponder as? NSTextView)?.hasMarkedText() == true {
            lockSearch()
            super.sendEvent(input.editorEvent(event))
            return
        }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = Int(event.keyCode)
        switch key {
        case kVK_Escape: dismiss()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if !event.isARepeat { confirm() }
        case kVK_Tab: move(flags.contains(.shift) ? -1 : 1)
        case kVK_UpArrow, kVK_DownArrow: move(key == kVK_UpArrow ? -1 : 1, vertical: true)
        case kVK_LeftArrow, kVK_RightArrow: move(key == kVK_LeftArrow ? -1 : 1)
        default:
            let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                          kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
            if !input.held.isEmpty, event.keyCode == preferences.shortcut.keyCode, flags.subtracting(.shift) == input.held {
                // 全局快捷键已由 Carbon 处理，不能再把触发键本身插入搜索框。
                return
            }
            // 自由浏览时，只有直接按数字才跳转。按住启动修饰键输入数字仍可搜索。
            let numberFlags = switchMode == .browse ? flags : flags.subtracting(input.held)
            if !input.locked, switchMode != .holdToBrowse, !event.isARepeat, numberFlags.isEmpty,
               search.stringValue.isEmpty,
               let i = digits.firstIndex(of: key), cards.indices.contains(i) {
                dismiss(cards[i].entry)
            } else if flags.subtracting(input.held) == .command, key == kVK_ANSI_I {
                if !event.isARepeat, cards.indices.contains(current) { showMemory(for: cards[current].entry.pid) }
            } else if flags == .command, key == kVK_ANSI_Comma {
                openSettings()
            } else {
                let textEvent = input.editorEvent(event)
                if textEvent.modifierFlags.intersection([.command, .control, .function]).isEmpty,
                   let text = textEvent.characters, text.rangeOfCharacter(from: .controlCharacters.inverted) != nil {
                    lockSearch()
                }
                super.sendEvent(textEvent)
            }
        }
    }
}
