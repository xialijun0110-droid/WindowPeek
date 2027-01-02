import AppKit
import SwiftUI
import Combine

struct ServiceGroups: View {
    @ObservedObject var model: DevCenter
    @ObservedObject private var workspaces = WorkspaceStore.shared
    @PanelState private var draft = DevGroup(name:"新服务组")
    @PanelState private var original: DevGroup?
    @Environment(\.accessibilityReduceMotion) private var still
    @PanelState private var insertion:String?
    @FocusState private var editingName:Bool
    private var operation:String {
        if active { return model.stopCandidates(draft).isEmpty ? "解除关联…" : "停止服务组…" }
        return !draft.members.isEmpty && draft.members.allSatisfy({ model.find($0)?.running == true }) ? "复用已运行服务…" : "启动服务组…"
    }
    func move(_ j:Int,_ i:Int) {
        guard !active,j != i,draft.members.indices.contains(i),draft.members.indices.contains(j) else { return }
        withAnimation(still ? nil : .smooth(duration:0.16)) {
            draft.members.insert(draft.members.remove(at:j),at:i)
        }
    }
    func focus(_ target:DevCenter.GroupFocus) {
        guard !dirty || toolConfirm("放弃未保存的更改？","当前服务组的修改还没有保存。","放弃") else { return }
        pick(model.groups.first { $0.id == target.group })
        if let id = target.service { draft.members = [id] }
    }
    var active: Bool { model.leases[draft.id] != nil }
    var dirty: Bool { draft != (original ?? DevGroup(id:draft.id,name:"新服务组")) }
    func pick(_ item: DevGroup?) {
        original = item; draft = item ?? DevGroup(name:"新服务组")
    }
    func change(_ item: DevGroup?) {
        if !dirty || toolConfirm("放弃未保存的更改？","当前服务组的修改还没有保存。","放弃") { pick(item) }
    }
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text("服务组").font(.headline)
                    Spacer()
                    FridayToolButton("plus","新建服务组") { change(nil) }
                }.padding(.horizontal,6).padding(.top,38)
                ScrollView {
                    ForEach(model.groups) { g in
                        let n = g.members.filter { model.find($0)?.ready == true }.count
                        Button { change(g) } label: {
                            HStack {
                                Image(systemName:"square.stack.3d.up").foregroundStyle(Color.toolLink)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(g.name).font(.headline).lineLimit(1)
                                    Text("\(n) / \(g.members.count) 已就绪").font(.callout).foregroundStyle(Color.settingsSecondary)
                                }
                                Spacer()
                                Image(systemName:n == g.members.count ? "checkmark.circle" : "play.circle").foregroundStyle(n == g.members.count ? Color.toolStatus : Color.toolLink)
                            }.padding(12).background(g.id == draft.id ? Color.toolSelection : .clear,in:RoundedRectangle(cornerRadius:10))
                        }.buttonStyle(.plain)
                    }
                }
                HStack {
                    Button("新建服务组",systemImage:"plus") { change(nil) }.buttonStyle(.link)
                    Spacer()
                    if original != nil {
                        FridayToolButton("minus.circle","删除服务组") {
                            if toolConfirm("删除服务组？","不会删除或停止服务。","删除") {
                                model.groups.removeAll { $0.id == draft.id }; pick(model.groups.first)
                            }
                        }.disabled(active)
                    }
                }.padding(8)
            }.padding(.horizontal,12).padding(.bottom,10).frame(width:215).background(Color.panel(0xF0F0F2,0x252526))
            Divider()
            VStack(alignment:.leading,spacing:13) {
                HStack {
                    HStack {
                        TextField("服务组名称",text:$draft.name).font(.title2.bold()).textFieldStyle(.plain).focused($editingName)
                        if !active { FridayToolButton("pencil","编辑服务组名称") { editingName = true } }
                    }.disabled(active)
                    if model.working { ProgressView().controlSize(.small) }
                    Button(operation,systemImage:active ? "stop" : "play") {
                        model.changeGroup(draft,stop:active)
                    }.buttonStyle(ActionPill(ink:active ? .panel(0xBE2336,0xFF878D) : .toolLink))
                        .disabled(draft.members.isEmpty || dirty || original == nil)
                }
                if draft.members.isEmpty {
                    Text("添加服务，按顺序启动").foregroundStyle(Color.settingsSecondary)
                } else {
                    HStack {
                        Text("●  \(draft.members.filter { model.find($0)?.ready == true }.count) 项服务已就绪").foregroundStyle(Color.toolStatus)
                        if active { Label("组已启用，解除关联或停止后可编辑",systemImage:"lock").font(.callout).foregroundStyle(Color.settingsSecondary) }
                    }
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        HStack {
                            Text("启动顺序").font(.headline)
                            Spacer()
                            Menu("添加服务") {
                                ForEach(model.rows.filter { !draft.members.contains($0.id) && ($0.config != nil || !$0.docker.isEmpty) }) { item in
                                    Button(item.name) { draft.members.append(item.id) }
                                }
                                Divider()
                                Button("添加本地服务…",action:model.add)
                            }.menuStyle(.borderlessButton).fixedSize().foregroundStyle(Color.toolLink)
                        }
                        VStack(spacing:0) {
                            if draft.members.isEmpty { Text("从“添加服务”选择本机启动项或 Docker 容器。").padding(26).foregroundStyle(Color.settingsSecondary) }
                            ForEach(Array(draft.members.enumerated()),id:\.element) { i,id in
                                HStack(spacing:10) {
                                    Text("\(i+1)").foregroundStyle(.secondary)
                                    if let row = model.find(id) {
                                        DevLogo(item:row,size:32)
                                        VStack(alignment:.leading,spacing:4) {
                                            Text(row.name).font(.headline).lineLimit(1)
                                            Text(row.source + (row.port == 0 ? "" : "  ·  \(row.port)")).foregroundStyle(Color.settingsSecondary)
                                        }
                                        Spacer()
                                        Text(row.ready ? "● 已就绪" : row.label).foregroundStyle(row.ready ? Color.toolStatus : Color.settingsSecondary)
                                    } else {
                                        Text("服务未连接 · \(id.prefix(15))").lineLimit(1); Spacer()
                                    }
                                    FridayToolButton("minus.circle","移出服务组") { draft.members.removeAll { $0 == id } }
                                    Image(systemName:"line.3.horizontal").frame(width:24,height:32).contentShape(Rectangle()).draggable(id)
                                }.toolLine(61).contentShape(Rectangle())
                                .overlay(alignment:.top) { if insertion == id { Capsule().fill(Color.toolLink).frame(height:2) } }
                                .focusable()
                                .onMoveCommand { dir in
                                    if dir == .up || dir == .down { move(i,i+(dir == .up ? -1 : 1)) }
                                }
                                .contextMenu {
                                    Button("上移") { move(i,i-1) }.disabled(i == 0)
                                    Button("下移") { move(i,i+1) }.disabled(i+1 == draft.members.count)
                                }
                                .accessibilityAction(named:"上移") { move(i,i-1) }
                                .accessibilityAction(named:"下移") { move(i,i+1) }
                                .dropDestination(for:String.self) { values,_ in
                                    guard !active,let value = values.first,let j = draft.members.firstIndex(of:value) else { return false }
                                    move(j,i)
                                    return true
                                } isTargeted: { inside in
                                    if inside { insertion = id } else if insertion == id { insertion = nil }
                                }
                                if i+1 < draft.members.count { Divider() }
                            }
                        }.frame(maxWidth:.infinity).padding(.horizontal,14).fridayGroup()
                        Text("启动设置").font(.headline).padding(.top,4)
                        VStack(spacing:0) {
                            HStack {
                                Label("上一项就绪后再启动下一项",systemImage:"checkmark.circle")
                                Spacer()
                                Toggle("等待就绪",isOn:$draft.wait).toggleStyle(.switch).labelsHidden()
                            }.toolLine(48)
                            Divider()
                            HStack {
                                Label("启动失败时",systemImage:"exclamationmark.triangle")
                                Spacer()
                                Picker("启动失败时",selection:$draft.onFailure) {
                                    ForEach(["暂停并询问","停止后续","继续下一项"],id:\.self) { Text($0) }
                                }.labelsHidden().frame(width:165)
                            }.toolLine(48)
                            Divider()
                            HStack {
                                Label("关联工作区",systemImage:"rectangle.3.group")
                                Spacer()
                                Picker("关联工作区",selection:$draft.space) {
                                    Text("不切换").tag(UUID?.none)
                                    ForEach(workspaces.list) { Text($0.name).tag(Optional($0.id)) }
                                }.labelsHidden().frame(width:165)
                            }.toolLine(48)
                        }.padding(.horizontal,15).fridayGroup()
                        Label("停止时仅处理本组启动且未被其他组使用的服务。",systemImage:"info.circle")
                            .foregroundStyle(Color.settingsSecondary).font(.callout)
                    }.padding(.bottom,5).disabled(active)
                }
                Divider()
                HStack {
                    Text(model.message).lineLimit(2).font(.callout)
                    Spacer()
                    Button("取消") { pick(original) }.buttonStyle(ActionPill())
                    Button("保存更改") {
                        if let i = model.groups.firstIndex(where:{ $0.id == draft.id }) { model.groups[i] = draft }
                        else { model.groups.append(draft) }
                        original = draft
                    }.buttonStyle(ActionPill(tint:.toolActive)).disabled(active || draft.members.isEmpty || draft.name.trimmingCharacters(in:.whitespaces).isEmpty)
                }
            }.padding(22).background(Color.toolCard)
        }.disabled(model.working).onAppear { if original == nil && !dirty { pick(model.groups.first) } }
        .onReceive(model.$focusGroup.compactMap { $0 }) { target in
            Task { @MainActor in model.focusGroup = nil;focus(target) }
        }.task { await model.watch() }
    }
}

struct DevLog: Identifiable,Equatable {
    let id: Int
    let time: String
    let level: String
    let text: String
    // 对整行认证头采用保守遮盖，避免多个 Cookie、带空格的授权方案只隐藏第一段。
    static func masked(_ text:String) -> String {
        text.replacingOccurrences(of:#"(?im)\b((?:proxy-)?authorization|(?:set-)?cookie)["' \t]*[:=][^\r\n]*"#,with:"$1=••••",options:.regularExpression)
            .replacingOccurrences(of:#"(?i)(authorization|bearer|password|passwd|api[-_]?key|token|cookie|secret)["' \t]*[:= \t]+(?:(?:bearer|basic)\s+)?(?:"(?:\\.|[^"\\])*"|'[^']*'|[^\s,;]+)"#,with:"$1=••••",options:.regularExpression)
            .replacingOccurrences(of:#"(://[^/: ]+:)[^@/ \r\n]+@"#,with:"$1••••@",options:.regularExpression)
    }
    func redacted() -> Self { Self(id:id,time:time,level:level,text:Self.masked(text)) }
}

// 按时间戳或文件偏移续读。限制后台读取量，并保留已有行号，翻阅历史时不重建整张表。
actor DevLogTail {
    private var records = [(date:Date?,row:DevLog)]()
    private var cursor:String?
    var lines:[DevLog] { records.map(\.row) }
    private var offset:UInt64 = 0
    private var inode:UInt64?
    private var pending = Data()
    private var sequence = 0
    private let date:ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        return format
    }()
    private let clock:DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "HH:mm:ss.SSS"
        return format
    }()
    func read(_ item:DevService,minutes:Int,mask:Bool) throws -> [DevLog] {
        try Task.checkCancellation()
        if !item.docker.isEmpty {
            var args = ["logs","--timestamps","--tail","1000"]
            if let cursor { args += ["--since",cursor] }
            else if minutes > 0 { args += ["--since","\(minutes)m"] }
            let raw = try DevReader.docker(args+[item.docker])
            append(raw,mask:mask,timestamps:true)
            if minutes > 0 {
                let cutoff = Date().addingTimeInterval(-Double(minutes*60))
                records.removeAll { ($0.date ?? .distantFuture) < cutoff }
                if records.isEmpty { cursor = nil }
            }
        } else if let file = item.config?.log {
            guard FileManager.default.fileExists(atPath:file.path) else { return [] }
            try readFile(file,mask:mask)
        } else { throw ToolProblem("外部进程的标准输出不可读取，请在启动它的终端或 IDE 中查看。") }
        return lines
    }
    func readFile(_ file:URL,mask:Bool) throws {
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        let number = (try FileManager.default.attributesOfItem(atPath:file.path)[.systemFileNumber] as? NSNumber)?.uint64Value
        if end < offset || number != inode || end-offset > 1048576 {
            inode = number;records.removeAll();pending.removeAll()
            offset = end > 1048576 ? end-1048576 : 0
        }
        guard end > offset else { return }
        try handle.seek(toOffset:offset)
        let data = try handle.read(upToCount:1048576) ?? Data()
        if pending.contains(where:{ $0 != 32 && $0 != 13 }) && !records.isEmpty { records.removeLast() }
        pending.append(data);offset += UInt64(data.count)
        append(String(decoding:pending,as:UTF8.self),mask:mask,timestamps:false)
        if let last = pending.lastIndex(of:10) { pending.removeSubrange(...last) }
        if pending.count >= 1048576 { pending.removeAll() }
    }
    func append(_ raw:String,mask:Bool,timestamps:Bool) {
        let previous = cursor
        for part in raw.split(separator:"\n").suffix(1000) {
            let parts = part.split(separator:" ",maxSplits:1)
            guard let first = parts.first,!first.isEmpty else { continue }
            let token = String(first)
            let stamp = date.date(from:token)
            if timestamps,stamp != nil {
                if let previous,token <= previous { continue }
                cursor = max(cursor ?? "",token)
            }
            let text = stamp != nil && parts.count > 1 ? String(parts[1]) : String(part)
            let upper = text.uppercased()
            let level = upper.contains("ERROR") || upper.contains("FATAL") ? "ERROR" : upper.contains("WARN") ? "WARN" : "INFO"
            sequence += 1
            records.append((stamp,DevLog(id:sequence,time:stamp.map(clock.string(from:)) ?? "—",level:level,text:mask ? DevLog.masked(text) : text)))
        }
        if records.count > 1000 { records.removeFirst(records.count-1000) }
    }
}

struct ServiceLogs: View {
    let item: DevService
    @PanelState private var rows = [DevLog]()
    @PanelState private var query = ""
    @PanelState private var filter = "全部"
    @PanelState private var minutes = 15
    @PanelState private var mask = true
    @PanelState private var follow = true
    @PanelState private var paused = false
    @PanelState private var error = ""
    @PanelState private var reading = true
    @PanelState private var retry = 0
    var matches: [DevLog] {
        rows.filter { (filter == "全部" || filter == $0.level) && (query.isEmpty || $0.text.localizedStandardContains(query)) }
    }
    var body: some View {
        let lines = matches
        VStack(spacing:12) {
            HStack(spacing:14) {
                DevLogo(item:item,size:25)
                Text(item.name+" 日志").font(.headline).lineLimit(1)
                Text(String(item.docker.prefix(12))).foregroundStyle(.secondary)
                Spacer()
                Button(paused ? "继续" : "暂停",systemImage:paused ? "play.circle" : "pause.circle") { paused.toggle() }
                Button("复制",systemImage:"doc.on.doc") { toolCopy(content(lines)) }.disabled(lines.isEmpty)
                Button("导出",systemImage:"square.and.arrow.up") { export(lines) }.disabled(lines.isEmpty)
            }.buttonStyle(.link).padding(.leading,78).frame(height:46)
            Divider()
            HStack(spacing:12) {
                ToolSearch(title:"搜索日志内容",query:$query)
                ToolTabs(items:["全部","INFO","WARN","ERROR"],selected:$filter,label:"日志级别").frame(width:280)
                if !item.docker.isEmpty {
                    Picker("时段",selection:$minutes) {
                        Text("最近 15 分钟").tag(15); Text("最近 1 小时").tag(60); Text("最近 1000 行").tag(0)
                    }.labelsHidden().frame(width:148)
                }
            }
            VStack(spacing:0) {
                HStack {
                    Text("时间").frame(width:115,alignment:.leading);Text("级别").frame(width:54);Text("消息");Spacer()
                }.font(.callout).foregroundStyle(Color.settingsSecondary).padding(.leading,52).frame(height:37)
                Divider()
                ScrollViewReader { proxy in
                    GeometryReader { geo in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:0) {
                            ForEach(lines) { row in
                                let color: Color = row.level == "ERROR" ? .panel(0xAF152A,0xFF9298) : row.level == "WARN" ? .panel(0x965500,0xffca73) : .toolLink
                                HStack(alignment:.top,spacing:8) {
                                    Text("\(row.id)").frame(width:32,alignment:.trailing).lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(.secondary)
                                    Text(row.time).frame(width:115,alignment:.leading)
                                    Text(row.level).fontWeight(.semibold).foregroundStyle(color).frame(width:54)
                                    Text(row.text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                                    Spacer(minLength:0)
                                }.font(.system(size:12,design:.monospaced)).padding(.horizontal,12).padding(.vertical,5).frame(minHeight:26)
                                .background(row.level == "INFO" ? Color.clear : color.opacity(0.12))
                            }
                        }.background(ToolScrollObserver { bottom in if !bottom && follow { follow = false } })
                    }
                    .frame(height:max(26,floor(geo.size.height/26)*26))
                    .frame(maxHeight:.infinity,alignment:.center)
                    .overlay {
                        if lines.isEmpty {
                            if !error.isEmpty {
                                VStack { Text(error).foregroundStyle(.secondary);Button("重试") { retry += 1;paused = false } }
                            } else if reading && !paused { ProgressView("正在读取日志…") }
                            else if rows.isEmpty {
                                Text(paused ? "已暂停接收日志" : (minutes == 0 || item.docker.isEmpty ? "暂无日志，等待新记录" : "该时段暂无日志，可切换时段查看")).foregroundStyle(.secondary)
                            } else { Text("没有符合筛选条件的日志").foregroundStyle(.secondary) }
                        }
                    }.onChange(of:lines.last) { _,last in if follow,let last { proxy.scrollTo(last.id,anchor:.bottom) } }
                    .onChange(of:follow) { _,on in if on,let last = lines.last { proxy.scrollTo(last.id,anchor:.bottom) } }
                    }
                }
            }.toolBox()
            HStack {
                Text(!error.isEmpty ? "读取失败" : paused ? "已暂停" : reading ? "正在读取…" : "● 实时接收").foregroundStyle(error.isEmpty ? Color.toolStatus : Color.red).lineLimit(1)
                Text("\(lines.count) 条记录")
                Label("\(lines.filter { $0.level == "WARN" }.count) 条警告",systemImage:"exclamationmark.triangle").foregroundStyle(Color.panel(0x945100,0xFFCA73))
                Spacer()
                Toggle("隐藏敏感信息",isOn:$mask).toggleStyle(.checkbox).disabled(paused && mask).help(paused && mask ? "已隐藏的内容需要恢复读取后才能重新获取" : "隐藏常见敏感字段，分享前请再次核对")
                Toggle("自动滚动",isOn:$follow).toggleStyle(.switch)
            }.font(.callout)
        }.padding(.horizontal,16).padding(.bottom,12).background(Color.toolSurface)
        .onChange(of:minutes) { _,_ in rows = []; paused = false }
        .onChange(of:mask) { _,hide in
            if hide { rows = rows.map { $0.redacted() } }
        }
        .task(id:"\(mask)-\(paused)-\(minutes)-\(retry)") {
            let n = minutes, hide = mask
            let tail = DevLogTail()
            reading = !paused
            error = ""
            while !paused && !Task.isCancelled {
                do {
                    let updated = try await tail.read(item,minutes:n,mask:hide)
                    guard !Task.isCancelled else { break }
                    reading = false
                    if rows != updated { rows = updated }
                    error = ""
                } catch let issue { if !Task.isCancelled { reading = false;error = issue.localizedDescription };break }
                do { try await Task.sleep(for:.seconds(2)) } catch { break }
            }
        }
    }
    func content(_ data:[DevLog]) -> String {
        data.map { "\($0.time) \($0.level) \(mask ? DevLog.masked($0.text) : $0.text)" }.joined(separator:"\n")
    }
    func export(_ lines:[DevLog]) {
        let p = NSSavePanel();p.nameFieldStringValue = item.name+".log"
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try content(lines).write(to:url,atomically:true,encoding:.utf8) }
        catch let issue { error = issue.localizedDescription }
    }
}
