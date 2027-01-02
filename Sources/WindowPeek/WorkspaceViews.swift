import SwiftUI
import Carbon

private extension SpaceWindow {
    // 常用应用沿用原型的图标色，其余按包名稳定分配，切换和重新排列不会换色。
    var zone: LinearGradient {
        let palette: [(UInt32,UInt32,UInt32,UInt32)] = [
            (0xffead7,0x513d33,0xffdabc,0x674534), (0xffe1e8,0x583746,0xffd6db,0x693949),
            (0xe1f1ff,0x304d68,0xc9e4ff,0x284263), (0xd8f5fb,0x294d58,0xb7e9f4,0x285369),
            (0xe5f5e4,0x374e40,0xc9e9d5,0x314d41), (0xffeae7,0x603f3c,0xffd8d3,0x603437),
            (0xe9e6f7,0x494362,0xd9d5f4,0x423d5c), (0xe4e9ef,0x555962,0xced6e3,0x494e5c)
        ]
        let known = ["openidea":0,"apifox":1,"dbx":2,"钉钉":2,"dingtalk":2,"webstorm":3,"google chrome":4,
                     "wpsoffice":5,"wps office":5,"chatgpt":6,"terminal":7,"终端":7]
        let key = bundle.isEmpty ? name : bundle
        let index = known[name.lowercased()] ?? key.utf8.reduce(0) { ($0*31 + Int($1)) % palette.count }
        let c = palette[index]
        return LinearGradient(colors:[.panel(c.0,c.1),.panel(c.2,c.3)],startPoint:.top,endPoint:.bottom)
    }

    var caption: String {
        name + " · " + (title.isEmpty || title == name ? "窗口 \(String(window))" : title)
    }
}

@MainActor private struct WorkspaceIcon: View {
    let item: SpaceWindow
    let size: CGFloat
    private static let cache = NSCache<NSString, NSImage>()
    private var image: NSImage? {
        let key = item.bundle as NSString
        if let image = Self.cache.object(forKey:key) { return image }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:item.bundle) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile:url.path)
        Self.cache.setObject(icon,forKey:key)
        return icon
    }
    var body: some View {
        Group {
            if let image { Image(nsImage:image).resizable() }
            else { Image(systemName:"macwindow").resizable().scaledToFit().padding(3) }
        }.frame(width:size,height:size).accessibilityHidden(true)
    }
}

struct LayoutMap: View {
    let space: SavedSpace
    var editing = false
    var remove: ((UUID) -> Void)?
    var highlighted: UUID?
    var hover: ((UUID?) -> Void)?
    var focus: ((UUID) -> Void)?
    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin:.zero,size:proxy.size)
            ZStack(alignment:.topLeading) {
                ForEach(Array(space.windows.enumerated().reversed()),id:\.element.id) { index,item in
                    let area = item.frame(in:bounds)
                    if !area.isEmpty {
                        tile(item,index,area.size)
                            .frame(width:max(1,area.width-5),height:max(1,area.height-5)).clipped()
                            .position(x:area.midX,y:area.midY)
                            .zIndex(highlighted == item.id ? 1 : 0)
                            .help(item.caption)
                    }
                }
            }
        }.clipped()
    }

    private func tile(_ item: SpaceWindow, _ index:Int, _ size: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: editing ? 11 : 7)
        let active = highlighted == item.id
        let icon = max(1,min(editing ? 54.0 : 42.0,size.width*0.52,size.height*0.48))
        let dense = size.height < 82 || size.width < 80
        return ZStack {
            shape.fill(item.zone)
            VStack(spacing:3) {
                WorkspaceIcon(item:item,size:icon)
                if !dense {
                    Text(item.name).font(.system(size:editing ? 13 : 11,weight:.semibold)).lineLimit(1)
                }
            }
            if editing {
                if size.width > 120 && size.height > 91 {
                    let height = item.rect.height > 0.999 ? "" : " · 高 \(Int((item.rect.height*100).rounded()))%"
                    Text("宽 \(Int((item.rect.width*100).rounded()))%" + height)
                        .foregroundStyle(.secondary).font(.caption).lineLimit(1)
                        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).padding(9)
                } else if size.width > 54 && size.height > 29 {
                    Text(String(index+1)).font(.caption.bold()).foregroundStyle(.secondary)
                        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).padding(5)
                }
                if let remove, size.width > 72 && size.height > 36 {
                    Menu {
                        Text(item.caption)
                        if let focus { Button("切换后聚焦此窗口") { focus(item.id) } }
                        Button("移出此窗口") { remove(item.id) }
                    } label: { Image(systemName:"ellipsis.circle").frame(width:20,height:20) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel(item.caption + "，更多操作")
                        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing).padding(5)
                }
            }
        }
        .overlay(shape.strokeBorder(active ? Color.accentColor : Color.primary.opacity(0.09),lineWidth:active ? 2 : 0.7).allowsHitTesting(false))
        .contentShape(shape).onHover { inside in hover?(inside ? item.id : nil) }
    }
}

// 预览中的前置只改变绘制层级。保留原始布局，直到用户明确选择自动排列。
private struct WorkspaceInspector<Content: View>: View {
    let space: SavedSpace
    let remove: ((UUID) -> Void)?
    @ViewBuilder let content: (UUID?, @escaping (UUID?) -> Void) -> Content
    @PanelState private var hovered: UUID?
    @PanelState private var selected: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        let covered = space.coveredWindows
        let current = hovered ?? selected
        HStack(spacing:10) {
            content(current, { hovered = $0 }).frame(maxWidth:.infinity,maxHeight:.infinity)
            if !covered.isEmpty || space.windows.count > 4 {
                Divider()
                VStack(alignment:.leading,spacing:4) {
                    Text(covered.isEmpty ? "\(space.windows.count) 个窗口" : "\(space.windows.count) 个窗口 · \(covered.count) 个被遮挡")
                        .font(.callout.weight(.medium)).lineLimit(1)
                    ScrollView {
                        LazyVStack(spacing:2) {
                            ForEach(Array(space.windows.enumerated()),id:\.element.id) { i,item in
                                HStack(spacing:4) {
                                    Button { selected = item.id } label: {
                                        HStack(spacing:5) {
                                            Text(String(i+1)).font(.caption).monospacedDigit().frame(width:17)
                                            WorkspaceIcon(item:item,size:20)
                                            Text(item.caption).font(.callout).lineLimit(1).truncationMode(.middle)
                                            Spacer(minLength:0)
                                        }.frame(height:28).contentShape(Rectangle())
                                    }.help(item.caption)
                                    if let remove {
                                        Button { remove(item.id) } label: { Image(systemName:"minus.circle").frame(width:20,height:24) }.help("移出" + item.caption)
                                    }
                                }.buttonStyle(.plain).background(current == item.id ? Color.toolSelection : .clear,in:RoundedRectangle(cornerRadius:6))
                                    .onHover { inside in
                                        if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
                                    }
                            }
                        }
                    }
                }.frame(width:196)
            }
        }.animation(reduce ? nil : .easeOut(duration:0.12),value:current)
    }
}

@MainActor final class WorkspacePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    private weak var store: WorkspaceStore?
    init(store: WorkspaceStore) {
        self.store = store
        let bounds = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let width = min(max(500,bounds.width-50),max(720,CGFloat(min(4,store.list.count))*258+26))
        super.init(contentRect:CGRect(x:bounds.midX-width/2,y:bounds.midY-192,width:width,height:384),
                   styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        isOpaque = false; hasShadow = true; backgroundColor = .clear
        isReleasedWhenClosed = false; level = .floating; collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        contentView = NSHostingView(rootView:WorkspaceChooser(store:store))
    }
    override func resignKey() { super.resignKey(); if isVisible { store?.dismiss() } }
    override func cancelOperation(_ sender: Any?) { store?.dismiss() }
}

struct WorkspaceChooser: View {
    @ObservedObject var store: WorkspaceStore
    @PanelState private var query = ""
    @PanelState private var index = 0
    @PanelState private var hoveredCard: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @FocusState private var focused: Bool
    private var filtered: [SavedSpace] {
        store.list.filter { space in
            query.isEmpty || space.name.localizedStandardContains(query) || space.windows.contains { $0.name.localizedStandardContains(query) }
        }
    }
    private func select() {
        if filtered.indices.contains(index) { store.apply(filtered[index]) }
    }
    var body: some View {
        VStack(spacing:12) {
            ZStack {
                HStack {
                    HStack(spacing:0) {
                        Button("窗口",systemImage:"macwindow") { store.dismiss(); store.windows?() }.frame(width:86)
                        Label("工作区",systemImage:"rectangle.3.group").frame(width:86,height:28)
                            .background(Color.panel(0xFFFFFF,0x606063),in:RoundedRectangle(cornerRadius:8))
                    }.buttonStyle(.plain).padding(3).background(Color.toolField,in:RoundedRectangle(cornerRadius:10))
                    Spacer()
                    Text("\(filtered.count) 个工作区").foregroundStyle(.secondary)
                    Button { store.dismiss(); store.settings?() } label: { Image(systemName:"gearshape") }.buttonStyle(.plain).help("工作区设置")
                }
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索工作区…",text:$query).textFieldStyle(.plain).focused($focused).onSubmit(select)
                }.padding(.horizontal,10).frame(maxWidth:310,minHeight:34).background(Color.panel(0xFAFAFB,0x404043),in:Capsule())
            }
            if filtered.isEmpty {
                VStack(spacing:14) {
                    Image(systemName:"rectangle.3.group").font(.system(size:40)).foregroundStyle(.secondary)
                    Text(query.isEmpty ? "保存常用窗口的位置和大小，下次一键恢复" : "未找到工作区")
                    if query.isEmpty { Button("保存当前布局") { store.edit() }.buttonStyle(.borderedProminent) }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack(spacing:8) {
                            ForEach(Array(filtered.enumerated()),id:\.element.id) { i,space in
                                card(space,i).id(i)
                            }
                        }
                    }.onChange(of:index) { _,i in
                        withAnimation(reduce ? nil : .easeOut(duration:0.17)) { proxy.scrollTo(i) }
                    }
                }.frame(maxHeight:.infinity)
            }
            Divider()
            HStack(spacing:16) {
                Button("保存当前布局",systemImage:"plus.circle") { store.edit() }.foregroundStyle(.blue)
                Button("管理工作区",systemImage:"slider.horizontal.3") { store.dismiss(); store.settings?() }
                Spacer()
                Text("← →  选择     Esc  退出").font(.callout).foregroundStyle(.secondary)
                Button("切换工作区",systemImage:"return",action:select).controlSize(.large)
                    .buttonStyle(.borderedProminent).disabled(filtered.isEmpty)
            }.buttonStyle(.plain)
        }
        .padding(.horizontal,20).padding(.vertical,16)
        .background(Color.panel(0xEFEFF1,0x282829),in:RoundedRectangle(cornerRadius:24))
        .overlay(RoundedRectangle(cornerRadius:24).stroke(Color.primary.opacity(0.18)))
        .focusable().focusEffectDisabled().onAppear { focused = true }
        .onChange(of:query) { _,_ in index = 0 }
        .onKeyPress(.escape) { store.dismiss(); return .handled }
        .onKeyPress(.return) { select(); return .handled }
        .onKeyPress(.leftArrow) { index = max(index-1,0); return .handled }
        .onKeyPress(.rightArrow) { index = max(0,min(index+1,filtered.count-1)); return .handled }
        .onKeyPress(characters:.decimalDigits) { press in
            guard query.isEmpty,let n = Int(press.characters), filtered.indices.contains(n-1) else { return .ignored }
            store.apply(filtered[n-1]); return .handled
        }
    }
    private func card(_ space:SavedSpace,_ i:Int) -> some View {
        VStack(spacing:8) {
            LayoutMap(space:space).frame(height:154)
                .overlay(alignment:.bottomLeading) {
                    if i < 9 {
                        Text("\(i+1)").fontWeight(.bold).frame(width:23,height:23).foregroundStyle(.white)
                            .background(i == index ? Color.accentColor : .black.opacity(0.7),in:RoundedRectangle(cornerRadius:6)).padding(5)
                    }
                }
            Text(space.name).font(.headline).lineLimit(1)
            Text("\(space.windows.count) 个窗口 · " + (SpaceDisplay.current.first { $0.id == space.display }?.name ?? "主显示器"))
                .foregroundStyle(.secondary).font(.callout).lineLimit(1)
        }.padding(8).frame(width:245,height:231)
            .background(index == i ? Color.panel(0xFAFAFB,0x414144) : Color.primary.opacity(hoveredCard == space.id ? 0.07 : 0.02),in:RoundedRectangle(cornerRadius:18))
            .onHover { inside in
                if inside { hoveredCard = space.id } else if hoveredCard == space.id { hoveredCard = nil }
            }
            .accessibilityAddTraits(i == index ? .isSelected : [])
            .contentShape(Rectangle()).onTapGesture(count:2) { store.apply(space) }.onTapGesture { index = i }
            .animation(reduce ? nil : .easeOut(duration:0.14),value:index)
    }
}

struct WorkspaceTitle: View {
    @ObservedObject var store = WorkspaceStore.shared
    var body: some View {
        ZStack(alignment:.leading) {
            Text(store.draft == nil ? SettingsCategory.desktop.rawValue : "编辑工作区").font(.system(size:15,weight:.semibold))
                .frame(maxWidth:.infinity,alignment:store.draft == nil ? .leading : .center)
                .accessibilityAddTraits(.isHeader)
            if store.draft != nil {
                Button("工作区", systemImage:"chevron.backward") { store.stopRecording(); store.draft = nil; store.message = "" }
                    .buttonStyle(.link)
            }
        }
    }
}

struct WorkspaceSwitchButton: View {
    @ObservedObject var store = WorkspaceStore.shared
    let action: () -> Void
    var body: some View {
        if store.draft == nil { Button("切换工作区",systemImage:"rectangle.3.group",action:action) }
    }
}

extension WorkspaceStore {
    // 保存或取消后，原生控件可能再读写一次绑定。只接受当前草稿的写入，
    // 已退出的表单仍可读到自己的末次快照，不能复活或覆盖另一个工作区。
    func formBinding(for snapshot: SavedSpace) -> Binding<SavedSpace> {
        Binding(get: {
            guard let value = self.draft, value.id == snapshot.id else { return snapshot }
            return value
        }, set: { value in
            guard self.draft?.id == snapshot.id else { return }
            self.draft = value
        })
    }
}

struct WorkspaceSettings: View {
    @ObservedObject var store = WorkspaceStore.shared
    @PanelState private var deleting: SavedSpace?
    @PanelState private var preview = false
    var body: some View {
        if !store.message.isEmpty { Text(store.message).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
        if store.busy { ProgressView().controlSize(.small) }
        if let draft = store.draft {
            editor(store.formBinding(for: draft)).id(draft.id).onDisappear { store.stopRecording() }
        } else {
            SettingsSection(grouped:true) {
                HStack {
                    Image(systemName:"rectangle.3.group.fill").font(.largeTitle).foregroundStyle(.indigo)
                    VStack(alignment:.leading,spacing:4) {
                        Text("一键工作区").font(.headline)
                        Text("记住当前显示器上的窗口布局，可单独调整或移除。").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("保存当前布局") { store.edit() }.buttonStyle(.borderedProminent)
                }.frame(minHeight:68)
            }.disabled(store.busy)
            if !store.previous.isEmpty { Button("撤销上次布局调整") { store.undo() }.disabled(store.busy) }
            ForEach(store.list) { item in
                SettingsSection(grouped:true) {
                    HStack(spacing:12) {
                        LayoutMap(space:item).frame(width:132,height:84)
                        VStack(alignment:.leading,spacing:5) {
                            Text(item.name).font(.headline).lineLimit(1)
                            Text("\(item.windows.count) 个窗口  " + (item.shortcut?.label ?? "")).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("切换") { store.apply(item) }
                        Button("编辑") { store.edit(item) }
                        Button { deleting = item } label: { Image(systemName:"trash") }.help("删除工作区")
                    }.padding(.vertical,6)
                }.disabled(store.busy)
            }
            .confirmationDialog("删除此工作区？应用窗口会保持原状。",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } })) {
                Button("删除",role:.destructive) { if let deleting { store.remove(deleting.id) } }
            }
        }
    }

    private func editor(_ draft:Binding<SavedSpace>) -> some View {
        let space = draft.wrappedValue
        return VStack(alignment:.leading,spacing:14) {
            SettingsSection(grouped:true) {
                HStack(spacing:14) {
                    Text("名称")
                    TextField("工作区名称",text:draft.name).textFieldStyle(.roundedBorder)
                    Divider().frame(height:22)
                    Text("快捷键")
                    Button(store.recording ? "请按组合键…" : space.shortcut?.label ?? "录入快捷键",systemImage:"keyboard") {
                        if store.recording { store.stopRecording() } else { store.record() }
                    }.foregroundStyle(.blue)
                    if space.shortcut != nil { Button { draft.wrappedValue.shortcut = nil } label: { Image(systemName:"xmark.circle") } }
                }.frame(height:40)
            }
            HStack {
                Text("窗口布局").font(.headline)
                Text("\(space.windows.count) 个").foregroundStyle(.secondary).font(.callout)
                Menu("选择窗口") {
                    ForEach(space.windows) { item in
                        Button("移除 · " + label(item)) { remove(item.id,draft) }
                    }
                    Divider()
                    ForEach(store.available.filter { candidate in !space.windows.contains { $0.window == candidate.window && $0.pid == candidate.pid } }) { item in
                        Button("添加 · " + label(item)) { draft.wrappedValue.windows.append(item) }
                    }
                }.fixedSize()
                Button("自动排列") { draft.wrappedValue.arrange(space.split) }
                Spacer()
                Picker("显示器",selection:draft.display) {
                    ForEach(SpaceDisplay.current) { screen in Text(screen.name).tag(screen.id) }
                }.labelsHidden().fixedSize()
            }
            WorkspaceInspector(space:space,remove:{ remove($0,draft) }) { active,hover in
              GeometryReader { proxy in
                LayoutMap(space:space,editing:true,remove:{ remove($0,draft) },highlighted:active,hover:hover,focus:{ draft.wrappedValue.focus = $0 })
                if (2...4).contains(space.windows.count), abs(space.windows[0].rect.maxX-space.split) < 0.001 {
                    Capsule().fill(.secondary).frame(width:3,height:26).frame(width:15,height:95).contentShape(Rectangle())
                        .position(x:space.split*proxy.size.width,y:proxy.size.height/2)
                        .gesture(DragGesture(coordinateSpace:.named("workspaceMap")).onChanged { event in
                            draft.wrappedValue.arrange(event.location.x/proxy.size.width)
                        }).help("拖动调整左右宽度")
                    if space.windows.count == 3 {
                        Capsule().fill(.secondary).frame(width:24,height:3).frame(width:82,height:14).contentShape(Rectangle())
                            .position(x:(1+space.split)*0.5*proxy.size.width,y:space.verticalSplit*proxy.size.height)
                            .gesture(DragGesture(coordinateSpace:.named("workspaceMap")).onChanged { event in
                                var next = draft.wrappedValue
                                next.verticalSplit = min(0.8,max(0.2,event.location.y/proxy.size.height))
                                next.arrange(next.split)
                                draft.wrappedValue = next
                            }).help("拖动调整上下高度")
                    }
                }
                if space.windows.isEmpty { Text("请从「选择窗口」添加窗口").frame(maxWidth:.infinity,maxHeight:.infinity) }
              }.coordinateSpace(name:"workspaceMap")
            }.frame(height:220).padding(10)
                .background(Color.toolGroup,in:RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(Color.primary.opacity(0.1)).allowsHitTesting(false))
            SettingsSection("切换时",grouped:true) {
                HStack(spacing:12) {
                    SettingsIcon("macwindow",.blue); Text("恢复已最小化的窗口")
                    Spacer()
                    Toggle("恢复已最小化的窗口",isOn:draft.unminimize).settingsSwitch()
                }.frame(height:37)
                Divider()
                HStack(spacing:12) {
                    SettingsIcon("plus.app",.teal); Text("自动打开未运行的应用")
                    Spacer()
                    Toggle("自动打开未运行的应用",isOn:draft.openMissing).settingsSwitch()
                }.frame(height:37)
                Divider()
                HStack(spacing:12) {
                    SettingsIcon("scope",.indigo)
                    Text("切换后聚焦")
                    Spacer()
                    Picker("",selection:draft.focus) {
                        ForEach(space.windows) { item in Text(label(item)).tag(Optional(item.id)) }
                    }.labelsHidden().frame(maxWidth:240,alignment:.trailing)
                }.frame(height:37)
            }
            HStack {
                Button("预览布局",systemImage:"eye") { preview = true }
                    .popover(isPresented:$preview) {
                        WorkspaceInspector(space:space,remove:nil) { active,hover in
                            LayoutMap(space:space,highlighted:active,hover:hover)
                        }.frame(width:560,height:280).padding()
                    }
                Spacer()
                Button("取消") { store.stopRecording(); store.draft = nil; store.message = "" }
                Button("保存") { store.save(space) }.buttonStyle(.borderedProminent).disabled(space.windows.isEmpty || store.recording)
            }.controlSize(.large)
        }
    }

    private func label(_ item:SpaceWindow) -> String {
        String(item.caption.prefix(48))
    }
    private func remove(_ id:UUID,_ draft:Binding<SavedSpace>) {
        draft.wrappedValue.windows.removeAll { $0.id == id }
        if draft.wrappedValue.focus == id { draft.wrappedValue.focus = draft.wrappedValue.windows.first?.id }
    }
}
