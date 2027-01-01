import AppKit
import Carbon
import SwiftUI
import ImageIO

@MainActor
private final class ShelfSelection: ObservableObject {
    let previews = ShelfMediaCache()
    @Published var query = "" { didSet { if selected != nil { selected = nil } } }
    @Published var filter = ClipFilter.all { didSet { if selected != nil { selected = nil } } }
    @Published var selected: UUID?
    @Published var focusSearch = true

    func results(_ history: ClipHistory) -> [ClipEntry] {
        if filter == .all && query.isEmpty { return history.entries }
        return history.entries.filter { $0.matches(filter, query: query) }
    }

    func current(_ list: [ClipEntry]) -> ClipEntry? {
        guard let selected else { return list.first }
        return list.first { $0.id == selected } ?? list.first
    }

    func step(_ offset: Int, in list: [ClipEntry]) {
        guard !list.isEmpty else { return }
        let current = selected.flatMap { id in list.firstIndex { $0.id == id } } ?? 0
        let next = min(list.count - 1, max(0, current + offset))
        if current != next { selected = list[next].id }
    }
}

private enum ShelfAction { case paste, copy, pin, favorite, remove, transfer }

final class ClipShelf: NSPanel {
    var onDismiss: (() -> Void)?
    var onSettings: (() -> Void)?
    var onNotice: ((String) -> Void)?
    var onPin: ((NSImage, String?) -> Void)?
    override var canBecomeKey: Bool { true }
    private let selection = ShelfSelection()
    private let history: ClipHistory
    private let target: NSRunningApplication?
    private let reservedNumbers: Set<Int>
    private var finished = false
    private var vertical: CGFloat = 0

    init(screen: NSScreen, history: ClipHistory, target: NSRunningApplication?, reserved: [Shortcut] = []) {
        reservedNumbers = ClipPolicy.reservedNumbers(reserved)
        self.history = history
        self.target = target
        let area = screen.visibleFrame
        let size = NSSize(width: area.width - 28, height: min(366, area.height - 24))
        let rect = NSRect(x: area.minX + 14, y: area.minY + 12, width: size.width, height: size.height)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "剪贴板历史"
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        level = .popUpMenu
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.material = .popover
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 24
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.masksToBounds = true
        let host = NSHostingView(rootView: ShelfView(
            history: history, selection: selection, reservedNumbers: reservedNumbers,
            action: { [weak self] in self?.perform($0, on: $1) },
            settings: { [weak self] in self?.dismiss(); self?.onSettings?() },
            close: { [weak self] in self?.dismiss() }))
        host.sizingOptions = []
        host.frame = backdrop.bounds
        host.autoresizingMask = [.width, .height]
        backdrop.addSubview(host)
        contentView = backdrop
        setFrame(rect, display: false)
    }

    func present() {
        makeKeyAndOrderFront(nil)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let animation = CABasicAnimation(keyPath: "transform.translation.y")
            animation.fromValue = -14
            animation.toValue = 0
            animation.duration = 0.16
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            contentView?.layer?.add(animation, forKey: "slide")
        }
    }

    override func resignKey() {
        super.resignKey()
        dismiss()
    }

    func dismiss() {
        guard !finished else { return }
        finished = true
        orderOut(nil)
        onDismiss?()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            vertical += event.scrollingDeltaY
            if !event.hasPreciseScrollingDeltas || abs(vertical) > 36 {
                selection.step(vertical < 0 ? 1 : -1, in: selection.results(history))
                vertical = 0
            }
            return
        }
        if event.type == .keyDown, !finished, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            let list = selection.results(history)
            let current = selection.current(list)
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            switch Int(event.keyCode) {
            case kVK_Escape:
                dismiss()
                return
            case kVK_Return, kVK_ANSI_KeypadEnter:
                if let current { perform(.paste, on: current) }
                return
            case kVK_UpArrow, kVK_DownArrow:
                selection.step(event.keyCode == kVK_UpArrow ? -1 : 1, in: list)
                return
            case kVK_LeftArrow, kVK_RightArrow:
                if selection.query.isEmpty || !selection.focusSearch {
                    selection.step(event.keyCode == kVK_LeftArrow ? -1 : 1, in: list)
                    return
                }
            case kVK_ANSI_F where flags == .command:
                selection.focusSearch = true
                return
            case kVK_ANSI_C where flags == .command:
                if (firstResponder as? NSTextView)?.selectedRange().length ?? 0 == 0, let current {
                    perform(.copy, on: current)
                    return
                }
            case kVK_ANSI_P where flags == .command:
                if let current { perform(.pin, on: current) }
                return
            case kVK_Delete where flags == .command && selection.query.isEmpty:
                if let current { perform(.remove, on: current) }
                return
            default:
                if flags == .command, let key = Shortcut(keyCode: event.keyCode, modifiers: flags),
                   let char = key.menuKey, let n = Int(char), !reservedNumbers.contains(n),
                   (1...9).contains(n), n <= list.count {
                    perform(.paste, on: list[n - 1])
                    return
                }
            }
        }
        super.sendEvent(event)
    }

    private func perform(_ action: ShelfAction, on entry: ClipEntry) {
        guard !finished, history.entries.contains(where: { $0.id == entry.id }) else { return }
        switch action {
        case .favorite: history.favorite(entry.id)
        case .remove: history.remove(entry.id)
        case .transfer:
            switch entry.content {
            case .files(let files): dismiss(); TransferStation.shared.add(files)
            case .image(let data):
                guard let bitmap = PinBoard.readImage(data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    onNotice?("无法读取图片"); return
                }
                dismiss(); TransferStation.shared.add(image: bitmap)
            case .text: break
            }
        case .pin:
            let image: NSImage?
            var text: String?
            switch entry.content {
            case .files: onNotice?("文件引用不能贴在屏幕上"); return
            case .image(let data): image = PinBoard.readImage(data)
            case .text(let string, _, _): image = PinBoard.note(string); text = string
            }
            guard let image else { onNotice?("无法贴图，请检查图片或缩短文字"); return }
            dismiss()
            onPin?(image, text)
        case .copy, .paste:
            guard history.restore(entry) else { onNotice?("写入剪贴板失败，请重试"); return }
            let revision = NSPasteboard.general.changeCount
            dismiss()
            guard action == .paste else { onNotice?("已复制"); return }
            // 非激活面板收起后只向原应用发送粘贴。目标、权限或剪贴板变动时绝不向其他应用投递。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [target, onNotice] in
                guard NSPasteboard.general.changeCount == revision else {
                    onNotice?("剪贴板已改变，未自动粘贴")
                    return
                }
                guard let target, !target.isTerminated, target != .current,
                      NSWorkspace.shared.frontmostApplication == target, AXIsProcessTrusted(),
                      !IsSecureEventInputEnabled(),
                      let source = CGEventSource(stateID: .privateState),
                      let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
                else { onNotice?("已复制，请回到目标应用按 ⌘V 粘贴"); return }
                for event in [down, up] {
                    event.flags = .maskCommand
                    event.postToPid(target.processIdentifier)
                }
            }
        }
    }
}

private struct ShelfView: View {
    @ObservedObject var history: ClipHistory
    @ObservedObject var selection: ShelfSelection
    let reservedNumbers: Set<Int>
    let action: (ShelfAction, ClipEntry) -> Void
    let settings: () -> Void
    let close: () -> Void
    @FocusState private var focus: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let list = selection.results(history)
        let chosen = selection.current(list)?.id
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    Label("剪贴板", systemImage: "doc.on.clipboard").font(.headline).fixedSize()
                    Spacer(minLength: 2)
                    search.frame(width: 202)
                    filters.fixedSize()
                    Spacer(minLength: 2)
                    controls
                }
                VStack(spacing: 8) { HStack { search; controls }; filters }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider().opacity(0.65)
            if let warning = history.error ?? history.accessWarning {
                Button(action: settings) {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.callout)
                }.buttonStyle(.plain).padding(.top, 6)
            }
            // 工具栏不参与结果切换。即使为空，也给结果区分配全部剩余高度。
            ZStack(alignment: .topLeading) {
                results(list, chosen: chosen)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .id(selection.filter)
                    .transition(.asymmetric(
                        insertion: .modifier(active: ShelfArrival(opacity: 0.76), identity: ShelfArrival(opacity: 1)),
                        removal: .identity
                    ))
            }
            .clipped()
            .animation(still ? nil : .easeOut(duration: 0.13), value: selection.filter)
        }
        .onAppear { DispatchQueue.main.async { focus = true } }
        .onChange(of: focus) { _, value in selection.focusSearch = value }
        .onChange(of: selection.focusSearch) { _, value in focus = value }
    }

    @ViewBuilder
    private func results(_ list: [ClipEntry], chosen: UUID?) -> some View {
        if !history.loaded && history.error == nil {
            ProgressView("正在读取本机历史…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if list.isEmpty {
            let empty = history.entries.isEmpty
            let detail = empty ? (history.paused ? "继续记录后，复制的内容会显示在这里。" : "复制文字、图片或文件后，回到这里查看。")
                : "试试其他关键词或分类。"
            ContentUnavailableView(empty ? "暂无剪贴板历史" : "没有匹配的记录",
                                   systemImage: empty ? "doc.on.clipboard" : "magnifyingglass",
                                   description: Text(detail))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                let columns = max(1, Int((geo.size.width - 14) / 258))
                let width = min(342, floor((geo.size.width - 14) / CGFloat(columns)) - 12)
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, entry in
                                ClipCard(entry: entry, index: reservedNumbers.contains(i + 1) ? nil : i,
                                         selected: entry.id == chosen, cache: selection.previews,
                                         choose: {
                                             if entry.id != chosen { selection.selected = entry.id }
                                             focus = false
                                         },
                                         action: { action($0, entry) })
                                    .frame(width: width, height: max(110, geo.size.height - 26))
                                    .id(entry.id)
                            }
                        }.padding(.vertical, 13)
                    }
                    .padding(.horizontal, 13)
                    .onChange(of: chosen) { _, id in
                        guard let id else { return }
                        withAnimation(still ? nil : .easeOut(duration: 0.12)) { reader.scrollTo(id) }
                    }
                }
                // 分类和搜索改变时从首项开始，避免短列表继承长列表的横向偏移。
                .id(selection.query)
            }
        }
    }

    private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索内容或应用", text: $selection.query).textFieldStyle(.plain).focused($focus)
            if !selection.query.isEmpty {
                Button { selection.query = ""; focus = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(.quaternary, in: Capsule())
        .overlay(Capsule().strokeBorder(focus ? Color.accentColor.opacity(0.65) : .clear))
    }

    private var filters: some View {
        ShelfFilters(filter: selection.filter) { option in
            if selection.filter != option { selection.filter = option }
            focus = true
        }
    }

    private var controls: some View {
        HStack(spacing: 7) {
            Button { history.setPaused(!history.paused) } label: {
                if history.paused { Label("已暂停", systemImage: "play.fill").font(.callout) }
                else { Image(systemName: "pause").frame(width: 27, height: 27) }
            }.help(history.paused ? "继续记录" : "暂停记录").disabled(!history.loaded)
            Button(action: settings) { Image(systemName: "gearshape").frame(width: 27, height: 27) }.help("剪贴板设置")
            Button(action: close) { Image(systemName: "xmark").frame(width: 27, height: 27) }.help("关闭面板 Esc")
        }.buttonStyle(.plain).fixedSize()
    }
}

// 旧卡片立即移除，新卡片从可读亮度淡入，避免两页文字短暂重叠。
private struct ShelfArrival: ViewModifier {
    let opacity: Double
    func body(content: Content) -> some View { content.opacity(opacity) }
}

private struct ShelfFilters: View {
    let filter: ClipFilter
    let select: (ClipFilter) -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    private let width: CGFloat = 50
    private let spacing: CGFloat = 6
    private var index: Int { ClipFilter.allCases.firstIndex(of: filter) ?? 0 }

    private func title(_ item: ClipFilter) -> some View {
        Text(item.rawValue).font(.callout.weight(.medium))
            .frame(width: width, height: 28)
    }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(ClipFilter.allCases, id: \.self) { option in
                Button { select(option) } label: {
                    title(option)
                        .background(option.tint.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(filter == option ? .isSelected : [])
            }
        }
        .overlay {
            // 与风扇选择器相同，用一个滑动遮罩同步显示高亮文字和底色。
            HStack(spacing: spacing) {
                ForEach(ClipFilter.allCases, id: \.self) { title($0) }
            }
            .foregroundStyle(Color(nsColor: .alternateSelectedControlTextColor))
            .background(Color.accentColor)
            .mask(alignment: .leading) {
                Capsule().frame(width: width)
                    .offset(x: CGFloat(index) * (width + spacing))
                    .animation(still ? nil : .smooth(duration: 0.17), value: filter)
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
    }
}

private extension ClipFilter {
    var tint: Color {
        switch self {
        case .all: .pink
        case .text: .green
        case .image: .yellow
        case .files: .blue
        case .favorites: .purple
        }
    }
}

// 仅在当前面板内复用预览。分类来回切换无需重复查询应用图标和解码原图。
@MainActor
private final class ShelfMediaCache {
    let thumbnails = NSCache<NSUUID, NSImage>()
    let icons = NSCache<NSString, NSImage>()

    init() {
        thumbnails.totalCostLimit = 12 * 1024 * 1024
        thumbnails.countLimit = 24
        icons.countLimit = 32
    }
}

private final class ClipPreview: ObservableObject {
    @Published var hover = false
    @Published var thumbnail: NSImage?
    @Published var icon: NSImage?
}

private struct ClipCard: View {
    let entry: ClipEntry
    let index: Int?
    let selected: Bool
    let cache: ShelfMediaCache
    let choose: () -> Void
    let action: (ShelfAction) -> Void
    @StateObject private var media = ClipPreview()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint = entry.content.category.tint
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Group {
                    if let icon = media.icon { Image(nsImage: icon).resizable() }
                    else { Image(systemName: "app.dashed").resizable() }
                }.frame(width: 30, height: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.content.title).font(.headline)
                    HStack(spacing: 4) {
                        Text(entry.sourceName).truncationMode(.middle)
                        Text("·")
                        Text(entry.date.formatted(.relative(presentation: .named))).fixedSize()
                    }.lineLimit(1).foregroundStyle(.secondary).font(.caption)
                }
                Spacer(minLength: 2)
                Button { action(.favorite) } label: {
                    Image(systemName: entry.favorite ? "star.fill" : "star").frame(width: 26, height: 26)
                }.buttonStyle(.plain).help(entry.favorite ? "取消收藏" : "收藏")
            }
            .padding(.horizontal, 12).frame(height: 56)
            .background(tint.opacity(scheme == .light ? 0.48 : 0.30))
            preview.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped().padding(12)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { action(.paste) }
                .simultaneousGesture(TapGesture().onEnded { choose() })
                .accessibilityAction { action(.paste) }
            Divider().opacity(0.5)
            HStack(spacing: 5) {
                if let index, index < 9 {
                    Text("⌘\(index + 1)").font(.caption.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 5).padding(.vertical, 2).background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                }
                Text(detail).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if entry.content.category != .files { command("pin", "贴到屏幕", .pin) }
                command("doc.on.doc", "复制", .copy)
                command("arrow.turn.down.left", "粘贴", .paste)
            }.padding(.horizontal, 10).frame(height: 36)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.9))
        .clipShape(shape)
        .overlay(shape.strokeBorder(selected ? Color.accentColor : Color.primary.opacity(media.hover ? 0.26 : 0.09),
                                    lineWidth: selected ? 2 : 0.75).allowsHitTesting(false))
        .onHover { media.hover = $0 }
        .contextMenu {
            Button("粘贴") { action(.paste) }
            Button("复制") { action(.copy) }
            if entry.content.category != .text && TransferStation.shared.enabled {
                Button("加入文件中转站") { action(.transfer) }
            }
            if entry.content.category != .files { Button("贴到屏幕") { action(.pin) } }
            Button(entry.favorite ? "取消收藏" : "收藏") { action(.favorite) }
            Divider()
            Button("删除记录", role: .destructive) { action(.remove) }
        }
        .task(id: entry.sourceBundle) {
            guard let bundle = entry.sourceBundle, !Task.isCancelled else { media.icon = nil; return }
            if let icon = cache.icons.object(forKey: bundle as NSString) {
                media.icon = icon
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                let icon = NSWorkspace.shared.icon(forFile: url.path)
                cache.icons.setObject(icon, forKey: bundle as NSString)
                media.icon = icon
            } else { media.icon = nil }
        }
    }

    @ViewBuilder private var preview: some View {
        switch entry.content {
        case .text(let string, _, _):
            Text(String(string.prefix(700))).font(.system(size: 14)).lineSpacing(3)
                .foregroundStyle(Color(nsColor: .labelColor))
                .multilineTextAlignment(.leading).lineLimit(9).truncationMode(.tail)
        case .image(let data):
            ZStack {
                if let thumbnail = media.thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: entry.id) {
                    guard !Task.isCancelled, media.thumbnail == nil else { return }
                    let key = entry.id as NSUUID
                    if let cached = cache.thumbnails.object(forKey: key) {
                        media.thumbnail = cached
                        return
                    }
                    let value = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: 620,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceShouldCacheImmediately: true
                        ] as CFDictionary)
                    }.value
                    if let value, !Task.isCancelled {
                        let image = NSImage(cgImage: value, size: .zero)
                        cache.thumbnails.setObject(image, forKey: key, cost: value.bytesPerRow * value.height)
                        media.thumbnail = image
                    }
                }
        case .files(let urls):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(urls.prefix(4).enumerated()), id: \.offset) { _, url in
                    Label(url.lastPathComponent, systemImage: "doc.fill").lineLimit(1).truncationMode(.middle)
                }
                if urls.count > 4 { Text("另有 \(urls.count - 4) 个文件").foregroundStyle(.secondary) }
            }
        }
    }

    private var detail: String {
        switch entry.content {
        case .text(let value, _, _): "\(value.count) 个字符"
        case .image(let data): ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        case .files(let urls): "\(urls.count) 个文件"
        }
    }

    private func command(_ symbol: String, _ label: String, _ operation: ShelfAction) -> some View {
        Button { action(operation) } label: {
            Image(systemName: symbol).frame(width: 25, height: 26).contentShape(Rectangle())
                .foregroundStyle(operation == .paste ? Color.accentColor : .secondary)
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}
