import SwiftUI

// 与 SwiftUI 一致，布局坐标从左上起算。选区右侧足够时保持原位，只在边缘及窄屏作避让。
struct ReviewLayout {
    let preview: CGRect
    let panel: CGRect

    init(size: CGSize, anchor: CGRect?, redacting: Bool) {
        let margin: CGFloat = size.width >= 970 ? 28 : 14
        let width = min(redacting ? 326 : 502, max(280,size.width * 0.55))
        let height = min(size.height-28,redacting ? 494 : 446)
        let top: CGFloat = redacting ? 66 : 43
        let available = CGSize(width:max(1,size.width-width-margin*2-20),height:max(1,size.height-top-72))
        let source = anchor ?? CGRect(origin:.zero,size:available)
        let scale = min(1,available.width/max(1,source.width),available.height/max(1,source.height))
        let w = source.width*scale, h = source.height*scale
        let x = min(max(margin,source.minX),margin+available.width-w)
        let y = min(max(top,source.minY),top+available.height-h)
        preview = CGRect(x:x,y:y,width:w,height:h)
        let panelY = anchor == nil ? (size.height-height)/2 : min(max(14,y),size.height-height-14)
        panel = CGRect(x:max(x+w+20,min(size.width-width-margin,margin+380)),y:panelY,width:width,height:height)
    }
}

struct SnipReviewView: View {
    @StateObject var model: ReviewModel
    let back: () -> Void
    let apply: ([ScreenMask],Bool) -> Void
    var anchor: CGRect?
    var reselect: (() -> Void)?
    var recognize: (() -> Void)?
    @PanelState private var expanded: String?
    @PanelState private var editing: IndexPath?
    @FocusState private var cellFocus: IndexPath?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @PanelState private var box: CGRect?
    @PanelState private var adding = false
    @Environment(\.colorScheme) private var scheme
    private var redacting: Bool { model.mode == .redact }

    var body: some View {
        GeometryReader { geo in
            let layout = ReviewLayout(size:geo.size,anchor:anchor,redacting:redacting)
            let rect = layout.preview, side = layout.panel
            ZStack(alignment:.topLeading) {
                if anchor == nil { Color.black.opacity(0.45).background(.thickMaterial) }
                if anchor != nil {
                    Image(decorative:model.image,scale:1).resizable().frame(width:rect.width,height:rect.height)
                        .overlay { regions }
                        .overlay { handles }
                        .position(x:rect.midX,y:rect.midY)
                    Text(redacting ? "\(String(model.image.width)) × \(String(model.image.height)) px" : "识别表格")
                        .font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal,9).frame(height:25).background(.black.opacity(0.8),in:RoundedRectangle(cornerRadius:6))
                        .offset(x:rect.minX,y:redacting && rect.width < 565 ? max(1,rect.minY-92) : rect.minY-37)
                        .allowsHitTesting(false)
                } else {
                    ScrollView {
                        Image(decorative:model.image,scale:1).resizable().aspectRatio(contentMode:.fit)
                            .overlay { regions }.border(.blue,width:1.5)
                    }.frame(width:rect.width,height:rect.height).position(x:rect.midX,y:rect.midY)
                }
                if !redacting || anchor == nil {
                    let width = min(400,side.minX-26)
                    HStack(spacing:8) {
                        Button("返回选区",systemImage:"chevron.left",action:back)
                        if let recognize {
                            Divider().frame(height:18)
                            Button("重新框选",systemImage:"viewfinder") { reselect?() }
                                .disabled(reselect == nil).help(reselect == nil ? "已有标注，请先返回选区撤销标注" : "重新框选截图区域")
                            Divider().frame(height:18)
                            Button("识别文字",systemImage:"text.viewfinder",action:recognize).foregroundStyle(Color.toolLink)
                        }
                    }.buttonStyle(SettingsPressStyle()).labelStyle(.titleAndIcon)
                        .font(.system(size:width < 350 ? 11 : 13,weight:.medium))
                        .frame(width:recognize == nil ? min(width,148) : width,height:44)
                        .background(Color.toolCard,in:RoundedRectangle(cornerRadius:15))
                        .shadow(color:.black.opacity(0.16),radius:6,y:2)
                        .position(x:recognize == nil ? rect.midX : max(width/2+10,rect.maxX-width/2),y:rect.maxY+36)
                }
                sidebar.frame(width:side.width,height:side.height)
                    .background { RoundedRectangle(cornerRadius:18).fill(Color.toolCard)
                        .shadow(color:.black.opacity(0.18),radius:12,y:4) }
                    .overlay(RoundedRectangle(cornerRadius:18).stroke(Color.primary.opacity(0.14)).allowsHitTesting(false))
                    .position(x:side.midX,y:side.midY)
            }.frame(width:geo.size.width,height:geo.size.height,alignment:.topLeading)
        }
        .task(id:model.retry) { await model.run() }
        .onDisappear { model.cancelEffects() }
    }

    private var handles: some View {
        GeometryReader { geo in
            Rectangle().stroke(.blue,lineWidth:1.5)
            ForEach(0..<9,id:\.self) { i in
                if i != 4 {
                    Circle().fill(.white).frame(width:6,height:6).overlay(Circle().stroke(.blue))
                        .position(x:CGFloat(i%3)*geo.size.width/2,y:CGFloat(i/3)*geo.size.height/2)
                }
            }
        }.allowsHitTesting(false)
    }

    private var sidebar: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Image(systemName:redacting ? "shield.lefthalf.filled" : "tablecells").foregroundStyle(Color.toolLink)
                Text(redacting ? "智能打码" : "表格校对").font(.system(size:15,weight:.semibold))
                Spacer()
                if model.busy || model.preparing { ProgressView().controlSize(.small) }
                Text(redacting ? "已选 \(model.selected.count) 处" : "\(model.cells.count) 行 × \(model.cells.first?.count ?? 0) 列")
                    .font(.callout).foregroundStyle(.secondary)
                Button(action:back) { Image(systemName:"xmark").frame(width:20,height:22) }.buttonStyle(.plain).help("返回选区")
            }.padding(.horizontal,18).frame(height:50)
            Divider()
            if model.busy || model.failed {
                VStack(spacing:12) {
                    if model.busy { Text("正在本机识别…").font(.headline) }
                    if !model.status.isEmpty { Text(model.status).foregroundStyle(.secondary) }
                    HStack {
                        Button(model.busy ? "取消识别" : "返回选区",action:back)
                        if model.failed { Button("重试") { model.retry += 1 }.buttonStyle(.borderedProminent) }
                    }
                    if redacting && (model.failed || !model.status.isEmpty) {
                        Button("跳过识别，手动补选") { model.manualOnly() }
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if redacting { maskControls } else { tableControls }
        }
    }
    private var regions:some View {
        GeometryReader { geo in
            let scale = CGAffineTransform(scaleX:geo.size.width,y:geo.size.height)
            ZStack(alignment:.topLeading) {
                Color.clear.contentShape(Rectangle())
                if redacting {
                    ForEach(model.masks) { mask in
                        let rect = mask.rect.applying(scale)
                        maskRegion(mask,rect:rect)
                    }
                    if let box {
                        Rectangle().fill(.blue.opacity(0.25)).border(.blue).frame(width:box.width,height:box.height).position(x:box.midX,y:box.midY)
                    }
                    if model.manual {
                        Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:2)
                            .onChanged { box = SnipGeometry.rect(from:$0.startLocation,to:$0.location).intersection(CGRect(origin:.zero,size:geo.size)) }
                            .onEnded { _ in
                                defer { box = nil }
                                guard let box,!box.isEmpty else { return }
                                let item = ScreenMask(category:"手动补选",rect:box.applying(scale.inverted()))
                                model.masks.append(item)
                                model.focusedMask = item.id
                                model.textures()
                            })
                    }
                } else if let highlight = model.highlight {
                    let rect = highlight.applying(scale).insetBy(dx:-3,dy:-3)
                    Rectangle().fill(.blue.opacity(0.26)).border(.blue).frame(width:rect.width,height:rect.height)
                        .position(x:rect.midX,y:rect.midY)
                }
            }
        }
    }

    private func maskRegion(_ mask: ScreenMask, rect: CGRect) -> some View {
        let active = model.focusedMask == mask.id
        return ZStack {
            if mask.enabled {
                if let pixels = mask.pixels { Image(decorative:pixels,scale:1).resizable() }
                else { Rectangle().fill(model.white ? Color.white : Color.panel(0x292B31,0x0E1014)) }
                RoundedRectangle(cornerRadius:2).strokeBorder(Color.gray.opacity(0.5),lineWidth:0.6)
            } else { Color.clear }
        }.frame(width:rect.width,height:rect.height)
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius:4).stroke(.blue,lineWidth:1.5).padding(-2)
                        .overlay(alignment:.topTrailing) {
                            Image(systemName:mask.enabled ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(.white,Color.toolActive).background(Color.toolActive,in:Circle())
                                .overlay(Circle().stroke(.white)).offset(x:7,y:-7)
                        }.allowsHitTesting(false)
                }
            }.contentShape(Rectangle()).onTapGesture {
                if let i = model.masks.firstIndex(where:{ $0.id == mask.id }) {
                    model.focusedMask = mask.id
                    model.masks[i].enabled.toggle()
                }
            }.position(x:rect.midX,y:rect.midY)
    }

    private func symbol(_ category:String) -> String {
        switch category {
        case "姓名": "person"
        case "手机号码": "phone"
        case "电子邮箱": "envelope"
        case "身份证号": "person.text.rectangle"
        case "手动补选": "rectangle.dashed"
        default: "text.magnifyingglass"
        }
    }

    private var maskControls: some View {
        VStack(spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:13) {
                    HStack {
                        Text("识别结果").foregroundStyle(.secondary)
                        Spacer()
                        Button("全选") { for i in model.masks.indices { model.masks[i].enabled = true } }.buttonStyle(.link)
                    }
                    VStack(spacing:0) {
                        ForEach(ReviewEngine.categories + ["关键词","手动补选"],id:\.self) { kind in
                            let indices = model.masks.indices.filter { model.masks[$0].category == kind }
                            if !indices.isEmpty || ReviewEngine.categories.prefix(3).contains(kind) {
                                category(kind,indices)
                                Divider()
                            }
                        }
                    }.padding(.horizontal,12).background(Color.toolGroup,in:RoundedRectangle(cornerRadius:12))
                        .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(Color.primary.opacity(0.1)).allowsHitTesting(false))
                    if adding {
                        HStack {
                            TextField("输入要遮挡的词",text:$model.keyword).onSubmit(model.addKeyword)
                            Button("添加",action:model.addKeyword).disabled(model.busy)
                        }
                    } else { Button("添加关键词",systemImage:"plus.circle") { adding = true }.buttonStyle(.link) }
                    Text("遮挡方式").foregroundStyle(.secondary)
                    SettingsSegments(label:"遮挡方式",items:MaskStyle.allCases,selection:$model.style,width:90,height:28,title:{$0.rawValue})
                        .onChange(of:model.style) { _,_ in model.textures() }
                    HStack {
                        Button(model.manual ? "完成补选" : "手动补选",systemImage:"rectangle.dashed") { model.manual.toggle() }.buttonStyle(.link)
                        Spacer()
                        if model.style == .solid {
                            Button { model.white.toggle() } label: {
                                Circle().fill(model.white ? .white : .black).frame(width:15,height:15).overlay(Circle().stroke(.gray))
                            }.buttonStyle(.plain).help("切换黑白遮挡色")
                        }
                    }
                    Label(model.status.isEmpty ? (model.manual ? "在左侧图片上拖动，框选遗漏位置。" : "请检查选区，确认没有遗漏。") : model.status,systemImage:"eye")
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
                        .padding(9).frame(maxWidth:.infinity,alignment:.leading).background(Color.toolGroup,in:RoundedRectangle(cornerRadius:9))
                }.padding(16)
            }
            Divider()
            HStack {
                Button("取消",action:back).buttonStyle(.plain)
                Spacer()
                Button("应用打码",systemImage:"checkmark") {
                    let batch = model.selected.map { var item = $0; item.darkInk = scheme == .dark; return item }
                    apply(batch,model.white)
                }.buttonStyle(.borderedProminent).disabled(model.selected.isEmpty || model.busy || model.preparing)
            }.padding(.horizontal,18).frame(height:56).controlSize(.large)
        }
    }
    private func category(_ kind:String,_ indices:[Int]) -> some View {
        let open = expanded == kind
        let count = indices.filter { model.masks[$0].enabled }.count
        return VStack(spacing:0) {
            HStack {
                Toggle(kind,isOn:Binding(get:{ count == indices.count && count > 0 },
                    set:{ value in
                        for i in model.masks.indices where model.masks[i].category == kind { model.masks[i].enabled = value }
                        model.focusedMask = model.masks.first { $0.category == kind }?.id
                    })).labelsHidden().toggleStyle(.checkbox)
                Button {
                    withAnimation(reduce ? nil : .easeOut(duration:0.14)) { expanded = open ? nil : kind }
                } label: {
                    HStack {
                        Image(systemName:symbol(kind)).foregroundStyle(count > 0 ? Color.toolLink : .secondary).frame(width:20)
                        Text(kind)
                        Spacer()
                        Text(count > 0 && count != indices.count ? "\(count)/\(indices.count) 处" : "\(indices.count) 处").foregroundStyle(.secondary)
                        Image(systemName:"chevron.right").font(.caption).rotationEffect(.degrees(open ? 90 : 0))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.frame(height:44).disabled(indices.isEmpty)
            if open {
                ForEach(Array(indices.enumerated()),id:\.element) { offset,i in
                    let item = model.masks[i]
                    HStack {
                        Toggle("遮挡",isOn:$model.masks[i].enabled).labelsHidden()
                        Button("定位到第 \(offset + 1) 处") { model.focusedMask = item.id }
                            .buttonStyle(.link)
                        Spacer()
                    }.padding(.leading,24).frame(height:28)
                        .background(model.focusedMask == item.id ? Color.toolSelection : .clear,in:RoundedRectangle(cornerRadius:6))
                }
            }
        }
    }

    private var tableControls:some View {
        VStack(spacing:12) {
            HStack(spacing:12) {
                SettingsSegments(label:"校对方式",items:[ReviewMode.table,.text],selection:$model.mode,width:78,title:{ $0 == .table ? "表格" : "纯文本" })
                Spacer()
                if model.mode == .table {
                    Button { model.update(model.cells + [Array(repeating:ReviewCell(value:""),count:max(1,model.cells.first?.count ?? 0))]) } label: {
                        Image(systemName:"rectangle.split.1x2")
                    }.help("新增一行")
                    Button { model.update(model.cells.map { $0 + [ReviewCell(value:"")] }) } label: {
                        Image(systemName:"rectangle.split.2x1")
                    }.help("新增一列").disabled(model.cells.isEmpty)
                    Button { model.restore(false) } label: { Image(systemName:"arrow.uturn.backward") }.disabled(model.undo.isEmpty)
                    Button { model.restore(true) } label: { Image(systemName:"arrow.uturn.forward") }.disabled(model.redo.isEmpty)
                    Menu {
                        Button("删除选中行") { delete(row:true) }
                        Button("删除选中列") { delete(row:false) }.disabled((model.cells.first?.count ?? 0) < 2)
                    } label: { Image(systemName:"ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(model.active == nil)
                }
            }.buttonStyle(.plain).disabled(model.busy)
            if model.mode == .text { TextEditor(text:$model.text).font(.body).padding(6) }
            else if model.cells.isEmpty { Text(model.busy ? "正在本机识别…" : "未找到表格").frame(maxHeight:.infinity) }
            else { grid }
            Label(model.status.isEmpty ? "双击单元格可修改识别结果" : model.status,systemImage:"square.and.pencil")
                .foregroundStyle(.secondary).font(.callout).frame(maxWidth:.infinity,alignment:.leading)
            Divider()
            HStack {
                if model.mode == .table {
                    Button("导出 CSV",systemImage:"square.and.arrow.down",action:model.export)
                    Spacer()
                    Button("复制 Markdown") { model.copy(ReviewEngine.encoded(model.cells,.markdown)) }
                    Button("复制为表格",systemImage:"doc.on.doc") { model.copy(ReviewEngine.encoded(model.cells,.tsv)) }.buttonStyle(.borderedProminent)
                } else {
                    Spacer()
                    Button("复制文字") { model.copy(model.text) }.buttonStyle(.borderedProminent)
                }
            }.controlSize(.regular).fixedSize(horizontal:false,vertical:true)
                .disabled(model.busy || (model.mode == .table ? model.cells.isEmpty : model.text.isEmpty))
        }.padding(16)
    }
    private func delete(row: Bool) {
        guard let key = model.active, model.cells.indices.contains(key[0]),
              model.cells[key[0]].indices.contains(key[1]) else { return }
        var next = model.cells
        if row { next.remove(at:key[0]) }
        else if next[key[0]].count > 1 { for i in next.indices { next[i].remove(at:key[1]) } }
        editing = nil; model.active = nil
        model.update(next)
    }

    private var grid:some View {
        let cols = model.cells.first?.count ?? 0
        let weights = (0..<cols).map { c in
            let width = model.cells.prefix(28).map { row in
                row[c].value.unicodeScalars.prefix(20).reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
            }.max() ?? 0
            return CGFloat(min(18,max(4,width)))
        }
        let total = max(1,weights.reduce(0,+))
        return GeometryReader { geo in
            let extra = max(0,geo.size.width-32-CGFloat(cols)*65)
            let widths = weights.map { floor(64+extra*$0/total) }
            ScrollView([.horizontal,.vertical]) {
                LazyVStack(spacing:1) {
                    HStack(spacing:1) {
                        Color.toolGroup.frame(width:30,height:28)
                        ForEach(0..<cols,id:\.self) { col in
                            Text(col < 26 ? String(UnicodeScalar(65+col)!) : String(col+1))
                                .frame(width:widths[col],height:28)
                                .foregroundStyle(model.active?[1] == col ? Color.toolLink : .secondary)
                                .background(Color.toolGroup)
                        }
                    }.font(.callout.weight(.semibold))
                    ForEach(model.cells.indices,id:\.self) { r in
                        HStack(spacing:1) {
                            Text("\(r+1)").frame(width:30,height:34).font(.callout.weight(.medium))
                                .foregroundStyle(model.active?[0] == r ? Color.toolLink : .secondary).background(Color.toolGroup)
                            ForEach(model.cells[r].indices,id:\.self) { c in cell(r,c,widths[c]) }
                        }
                    }
                }.background(Color.primary.opacity(0.1))
            }
            .background(Color.toolCard)
            .clipShape(RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(Color.primary.opacity(0.12)).allowsHitTesting(false))
            .onChange(of:model.active) { _,value in if value != editing { editing = nil } }
            .onChange(of:cellFocus) { _,value in if value == nil { editing = nil } }
        }
    }
    private func cell(_ row:Int,_ col:Int,_ width:CGFloat) -> some View {
        let key = IndexPath(indexes:[row,col])
        let active = model.active == key
        let linked = model.active?[0] == row || model.active?[1] == col
        let value = Binding<String>(get:{
            guard model.cells.indices.contains(row), model.cells[row].indices.contains(col) else { return "" }
            return model.cells[row][col].value
        },set:{ text in
            guard model.cells.indices.contains(row), model.cells[row].indices.contains(col) else { return }
            var next = model.cells; next[row][col].value = text; model.update(next)
        })
        return Group {
            if editing == key {
                TextField("单元格",text:value).textFieldStyle(.plain).focused($cellFocus,equals:key)
                    .onAppear { cellFocus = key }.onSubmit { editing = nil }
            } else {
                Text(value.wrappedValue).fontWeight(row == 0 ? .semibold : .regular).lineLimit(1)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
                    .contentShape(Rectangle()).onTapGesture(count:2) { model.active = key; editing = key }
                    .simultaneousGesture(TapGesture().onEnded { model.active = key })
                    .accessibilityAction { model.active = key; editing = key }
            }
        }.padding(.horizontal,7).frame(width:width,height:34)
            .background(active ? Color.toolSelection : (linked ? Color.toolGroup : Color.toolCard))
            .overlay { if active { Rectangle().strokeBorder(.blue,lineWidth:1.5).allowsHitTesting(false) } }
            .contextMenu {
                Button("编辑") { model.active = key; editing = key }
                Button("删除此行") { model.active = key; delete(row:true) }
                Button("删除此列") { model.active = key; delete(row:false) }.disabled((model.cells.first?.count ?? 0) <= 1)
            }
    }
}
