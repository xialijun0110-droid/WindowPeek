import SwiftUI

// 分类只负责导航，快捷键、菜单和设置搜索仍然共用原来的页面标识。
enum SettingsCategory: String, CaseIterable {
    case desktop = "桌面与窗口"
    case capture = "截图与录音"
    case files = "文件与剪贴板"
    case development = "开发与 AI"
    case system = "系统与应用"

    var pages: [SettingsPage] {
        switch self {
        case .desktop: [.windows, .spaces, .excluded]
        case .capture: [.snipping, .voice]
        case .files: [.history, .transfer, .wheel]
        case .development: [.development, .island]
        case .system: [.memory, .thermal, .uninstall]
        }
    }

    var color: Color {
        switch self {
        case .desktop: .blue
        case .capture: .teal
        case .files: .orange
        case .development: .indigo
        case .system: .green
        }
    }

    var symbol: String {
        switch self {
        case .desktop: "macwindow"
        case .capture: "waveform"
        case .files: "folder"
        case .development: "chevron.left.forwardslash.chevron.right"
        case .system: "cpu"
        }
    }
}

extension SettingsPage {
    var category: SettingsCategory? {
        SettingsCategory.allCases.first { $0.pages.contains(self) }
    }

    // 子页沿用原工具的颜色，搜索结果和顶部选项共享同一个标识。
    var color: Color {
        switch self {
        case .general, .about: .gray
        case .shortcuts, .spaces, .development, .island: .indigo
        case .windows, .wheel: .blue
        case .snipping: .teal
        case .history: .purple
        case .transfer, .excluded: .orange
        case .voice, .uninstall: .red
        case .thermal: .cyan
        case .memory: .green
        }
    }

    private var keywords: String {
        switch self {
        case .general: "屏幕录制 辅助功能 权限 登录 启动 更新"
        case .shortcuts: "组合键 热键"
        case .windows: "窗口总览 预览 缩略图 切换"
        case .spaces: "一键工作区 布局"
        case .snipping: "悬浮贴图 OCR 长截图 标注 打码"
        case .voice: "语音 麦克风 转写 系统声音"
        case .history: "剪贴板历史 复制 粘贴"
        case .transfer: "拖动 触发位置 临时文件"
        case .wheel: "压缩 PDF 轮盘操作 水印 触发键"
        case .thermal: "散热 风速 温控"
        case .memory: "CPU 内存 进程 网络 网速 端口"
        case .development: "本地开发服务 Docker 服务组 启动项"
        case .island: "Claude Code Codex 智能体 悬停"
        case .uninstall: "移除 清理残留"
        case .excluded: "忽略应用 排除列表"
        case .about: "版本 更新"
        }
    }

    static func matches(_ text: String) -> [SettingsPage] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let items = allCases.filter { page in
            let value = [page.title, page.category?.rawValue ?? "", page.keywords].joined(separator: " ")
            return words.allSatisfy { value.localizedStandardContains($0) }
        }
        let term = words.joined(separator: " ")
        return items.sorted { $0.title.localizedStandardContains(term) && !$1.title.localizedStandardContains(term) }
    }
}

enum SettingsPreparation {
    // 先准备构建较慢和邻近的页面，指针主动指向的目标可以插到最前面。
    static let priority: [SettingsPage] = [.windows, .memory, .transfer, .shortcuts, .snipping]

    static func next(after page: SettingsPage, hint: SettingsPage?, cached: Set<SettingsPage>) -> SettingsPage? {
        if let hint, hint != page, !cached.contains(hint) { return hint }
        let nearby = page.category?.pages ?? []
        return (priority + nearby + SettingsPage.allCases).first { $0 != page && !cached.contains($0) }
    }
}

struct SettingsSidebar: View {
    let page: SettingsPage
    let layout: SettingsLayout
    let pick: (SettingsPage) -> Void
    let destination: (SettingsCategory) -> SettingsPage
    let suggest: (SettingsPage) -> Void
    let hide: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Namespace private var highlight
    @PanelState private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                FridayToolButton("sidebar.left", "隐藏侧边栏", action: hide)
            }
            .padding(.trailing, 11).frame(height: layout.headerHeight)
            HStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 22, height: 22).accessibilityHidden(true)
                Text("星期五").font(.system(size: 14, weight: .semibold))
            }
            .padding(.leading, 18).frame(height: layout.scaled(26, 46))
            VStack(spacing: layout.scaled(4, 5)) {
                entry(.general)
                entry(.shortcuts)
            }.padding(.top, layout.scaled(12, 13))
            Text("工具").font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.settingsSecondary).accessibilityAddTraits(.isHeader)
                .padding(.leading, 19).padding(.top, layout.scaled(21, 34)).padding(.bottom, layout.scaled(6, 9))
            VStack(spacing: layout.scaled(6, 7)) {
                ForEach(SettingsCategory.allCases, id: \.self) { category in
                    row(category.rawValue, category.symbol, category.color, destination(category), page.category == category)
                }
            }
            Spacer(minLength: 8)
            Divider().padding(.horizontal, 16)
            entry(.about).frame(height: 53)
        }
        .background(Color.panel(0xEFF0F2, 0x252527))
        .overlay(alignment: .trailing) { Divider() }
    }

    private func entry(_ item: SettingsPage) -> some View {
        row(item == .about ? "关于星期五" : item.title, item.symbol, item.color, item, page == item)
    }

    private func row(_ title: String, _ symbol: String, _ color: Color, _ target: SettingsPage, _ selected: Bool) -> some View {
        Button { pick(target) } label: {
            HStack(spacing: 9) {
                SettingsIcon(symbol, color).environment(\.settingsIconStyle, .navigation)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: layout.scaled(29, 31))
            .background {
                ZStack {
                    if selected {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color.panel(0xB7D8FE, 0x27558B))
                            .overlay { if contrast == .increased { RoundedRectangle(cornerRadius: 7).stroke(Color.toolLink) } }
                            .matchedGeometryEffect(id: "active", in: highlight)
                    } else if hovered == title {
                        RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.055))
                    }
                }
                // 只移动选中标记，外观切换时立即同步背景和文字。
                .animation(nil, value: scheme)
                .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: selected)
            }
            .contentShape(Rectangle())
        }
        .onHover { over in
            if over {
                hovered = title
                if !selected { suggest(target) }
            } else if hovered == title { hovered = nil }
        }
        .buttonStyle(SettingsPressStyle()).padding(.horizontal, 9)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SettingsSearch: View {
    let page: SettingsPage
    let select: (SettingsPage) -> Void
    @FocusState private var focused: Bool
    @PanelState private var query = ""
    @PanelState private var index = 0

    var body: some View {
        let matches = SettingsPage.matches(query)
        HStack(spacing: 6) {
            Button { focused = true } label: {
                Image(systemName: "magnifyingglass").frame(width: 20, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel("搜索设置")
            TextField("搜索设置", text: $query)
                .textFieldStyle(.plain).focused($focused).foregroundStyle(.primary)
                .onSubmit { if matches.indices.contains(index) { choose(matches[index]) } }
                .onExitCommand { dismiss() }
                .onKeyPress(.upArrow) { move(-1, matches.count) }
                .onKeyPress(.downArrow) { move(1, matches.count) }
            if query.isEmpty {
                Text("⌘F").font(.system(size: 11.5)).accessibilityHidden(true).allowsHitTesting(false)
            } else {
                Button { query = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 20, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("清空搜索")
            }
        }
        .font(.system(size: 12.5)).foregroundStyle(Color.settingsSecondary)
        .padding(.horizontal, 8).frame(height: 27)
        .background(Color.panel(0xF0F0F2, 0x414144), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(focused ? Color.accentColor : .primary.opacity(0.07), lineWidth: focused ? 2 : 0.5) }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onChange(of: query) { index = 0 }
        .onChange(of: page) { dismiss() }
        .onChange(of: focused) { if !focused { query = "" } }
        .overlay(alignment: .topTrailing) {
            if focused && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                results(matches).offset(y: 33)
            }
        }
    }

    private func results(_ matches: [SettingsPage]) -> some View {
        VStack(spacing: 0) {
            if matches.isEmpty {
                Text("没有匹配的设置").foregroundStyle(.secondary).frame(height: 44)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(matches.indices, id: \.self) { i in
                                let item = matches[i]
                                Button { choose(item) } label: {
                                    HStack(spacing: 8) {
                                        SettingsIcon(item.symbol, item.color).environment(\.settingsIconStyle, .navigation)
                                        Text(item == .about ? "关于星期五" : item.title).lineLimit(1)
                                        Spacer()
                                        if let category = item.category {
                                            Text(category.rawValue).font(.callout).foregroundStyle(Color.settingsSecondary)
                                        }
                                        Image(systemName: "return").font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(Color.toolLink).opacity(index == i ? 1 : 0)
                                            .accessibilityHidden(true)
                                    }
                                    .padding(.horizontal, 9).frame(height: 34)
                                    .background(index == i ? Color.settingsHighlight : .clear, in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(SettingsPressStyle()).id(i)
                                .onHover { if $0 { index = i } }
                                .accessibilityAddTraits(i == index ? .isSelected : [])
                            }
                        }
                    }
                    .frame(height: CGFloat(min(8, matches.count)) * 34)
                    .onChange(of: index) { proxy.scrollTo(index) }
                    .onChange(of: query) { proxy.scrollTo(0, anchor: .top) }
                }
            }
        }
        .font(.system(size: 13)).foregroundStyle(.primary)
        .padding(5).frame(width: 312)
        .background { RoundedRectangle(cornerRadius: 11).fill(Color.toolCard)
            .shadow(color: .black.opacity(0.17), radius: 12, y: 4) }
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.13)) }
    }

    private func move(_ step: Int, _ count: Int) -> KeyPress.Result {
        guard count > 0 else { return .ignored }
        index = (index + count + step) % count
        return .handled
    }

    private func choose(_ page: SettingsPage) { dismiss(); select(page) }
    private func dismiss() { focused = false; query = "" }
}
