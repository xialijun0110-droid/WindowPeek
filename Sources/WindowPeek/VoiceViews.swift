import AppKit
import SwiftUI

private let recordingRed = Color.panel(0xC62635,0xFF9BA0)
private let waveRed = Color.panel(0xD73246,0xFF6D78)
private let flagInk = Color.panel(0x965500,0xFFCA73)

struct VoiceSettings: View {
    @ObservedObject var studio = VoiceStudio.shared
    var body: some View {
        SettingsSection("录音与转写",grouped:true) {
            HStack {
                Label("录音转文字",systemImage:"waveform")
                Spacer()
                Button("打开录音窗口",action:studio.show)
            }.toolLine(46)
            Divider()
            VoicePickers(studio:studio).toolLine(54)
            Divider()
            HStack { Text("录音设备");Spacer();VoiceDevicePicker(studio:studio) }.toolLine(45)
            Divider()
            HStack {
                Text("录音和转写保存在本机")
                Spacer()
                Button("显示文件夹") { NSWorkspace.shared.open(VoiceNote.folder) }
                    .disabled(!FileManager.default.fileExists(atPath:VoiceNote.folder.path))
            }.toolLine(46)
        }
        Text("本地识别使用 macOS 26 及以上系统的语音模型。首次使用可能需要下载语言资源。录制系统声音时，授权后只接收音频。")
            .foregroundStyle(Color.settingsSecondary).fixedSize(horizontal:false,vertical:true)
    }
}

private struct VoiceDevicePicker:View {
    @ObservedObject var studio:VoiceStudio
    @PanelState private var inputs = [VoiceInput.automatic]
    var body:some View {
        Menu {
            ForEach(inputs) { input in
                Button { studio.chooseInput(input) } label: {
                    if input.id == studio.device.id { Label(input.name,systemImage:"checkmark") }
                    else { Text(input.name) }
                }
            }
        } label: {
            let label = inputs.first { $0.id == studio.device.id }?.name ?? studio.device.name
            Label(label.replacingOccurrences(of:"系统默认 · ",with:""),systemImage:"mic").lineLimit(1).truncationMode(.middle)
        }.menuStyle(.borderlessButton).frame(maxWidth:205,alignment:.leading)
            .disabled(studio.switching || studio.busy)
            .accessibilityLabel("录音输入设备").help(inputs.first { $0.id == studio.device.id }?.name ?? studio.device.name)
            .task {
                while !Task.isCancelled {
                    let list = await Task.detached(priority:.utility) { VoiceInput.available() }.value
                    if list != inputs { inputs = list }
                    do { try await Task.sleep(for:.seconds(5)) } catch { return }
                }
            }
    }
}

private struct VoicePickers: View {
    @ObservedObject var studio: VoiceStudio
    var body: some View {
        HStack {
            Picker("识别语言",selection:$studio.language) {
                ForEach(["中文优先","英语","日语","粤语","韩语"],id:\.self) { Text($0) }
            }.frame(maxWidth:215)
            Spacer(minLength:12)
            Picker("本地模型",selection:$studio.model) {
                Text("标准 · Apple").tag("标准 · Apple")
                Text("听写 · Apple").tag("听写 · Apple")
            }.frame(maxWidth:249)
        }.disabled(studio.busy || studio.live)
    }
}

struct VoiceWindow: View {
    @ObservedObject var studio:VoiceStudio
    @PanelState private var shown = true
    @PanelState private var query = ""
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        HStack(spacing:0) {
            if shown { sidebar;Divider() }
            VStack(spacing:0) {
                if !studio.issue.isEmpty {
                    HStack {
                        Text(studio.issue).lineLimit(2).help(studio.issue)
                        Spacer()
                        Button("知道了") { studio.issue = "" }
                    }.font(.callout).padding(.horizontal,18).padding(.vertical,7).background(Color.orange.opacity(0.13))
                        .padding(.top,shown ? 0 : 36)
                }
                if studio.busy {
                    Spacer()
                    ProgressView(studio.status)
                    if !studio.live { Button("取消",action:studio.cancel).padding(.top,16) }
                    Spacer()
                } else if studio.live {
                    VoiceLive(studio:studio,collapsed:!shown)
                } else if let note = studio.note {
                    VoiceResult(studio:studio,clock:studio.clock,note:note,collapsed:!shown).id(note.id)
                } else {
                    VoiceHome(studio:studio,collapsed:!shown)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
                .overlay(alignment:.topLeading) {
                    if !shown { toggle.padding(.leading,80).padding(.top,8) }
                }
        }.background(Color.toolCard).animation(still ? nil : .easeOut(duration:0.16),value:shown)
        .onDisappear { if studio.playing { studio.playPause() } }
    }
    var toggle:some View { FridayToolButton("sidebar.left","显示或隐藏侧栏") { shown.toggle() } }
    var sidebar: some View {
        let notes = studio.notes.filter { n in query.isEmpty || n.title.localizedStandardContains(query) || n.lines.contains { $0.text.localizedStandardContains(query) } }
        let calendar = Calendar.current
        return VStack(alignment:.leading,spacing:10) {
            HStack { Spacer();toggle }.frame(height:42)
            HStack {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:32,height:32)
                Text("录音转文字").font(.system(size:16,weight:.semibold))
            }.padding(.leading,4).padding(.bottom,9)
            Button("新建录音",systemImage:"plus") { studio.select(nil) }.foregroundStyle(Color.toolLink)
                .buttonStyle(ActionPill(tint:studio.note == nil ? .toolActive : nil,width:190,height:33)).disabled(studio.live || studio.busy)
            ToolSearch(title:"搜索记录",query:$query)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:3) {
                    if notes.isEmpty { Text(query.isEmpty ? "还没有录音" : "未找到记录").foregroundStyle(Color.settingsSecondary).font(.callout).padding(12) }
                    ForEach(Array(notes.enumerated()),id:\.element.id) { index,n in
                        if index == 0 || !calendar.isDate(n.date,inSameDayAs:notes[index-1].date) {
                            Text(calendar.isDateInToday(n.date) ? "今天" : calendar.isDateInYesterday(n.date) ? "昨天" : n.date.formatted(date:.abbreviated,time:.omitted))
                                .font(.caption.weight(.semibold)).foregroundStyle(Color.settingsSecondary).padding(.vertical,7).padding(.leading,6)
                        }
                        noteRow(n)
                    }
                }
            }
            Divider()
            HStack {
                Button("转写设置",systemImage:"gearshape") { studio.settings?() }.buttonStyle(.plain)
                Spacer()
                Menu {
                    Button("导入文件…",action:studio.choose).disabled(studio.busy || studio.live)
                    Button("在访达中显示") { NSWorkspace.shared.open(VoiceNote.folder) }.disabled(studio.notes.isEmpty)
                } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }.padding(.bottom,15)
        }.padding(.horizontal,14).frame(width:218).background(Color.panel(0xEFF0F2,0x262629))
    }
    func noteRow(_ item:VoiceNote) -> some View {
        let selected = studio.note?.id == item.id, active = studio.live && selected
        return Button { studio.select(item) } label: {
            HStack {
                Image(systemName:active ? "record.circle" : "waveform").foregroundStyle(active ? recordingRed : selected ? Color.toolLink : Color.settingsSecondary)
                VStack(alignment:.leading,spacing:5) {
                    Text(item.title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    HStack {
                        Text(active ? (studio.paused ? "已暂停" : "正在录音") : item.origin).foregroundStyle(active ? recordingRed : Color.settingsSecondary)
                        Spacer()
                        if active { MeterText(meter:studio.meter) } else { Text(VoiceNote.stamp(item.duration)).monospacedDigit() }
                    }.font(.callout)
                }
            }.padding(9).frame(height:55).background(selected ? Color.toolSelection : .clear,in:RoundedRectangle(cornerRadius:9)).contentShape(Rectangle())
        }.buttonStyle(.plain).contextMenu {
            Button("在访达显示") { NSWorkspace.shared.activateFileViewerSelecting([item.audio]) }
            Button("移到废纸篓") { studio.remove(item) }.disabled(studio.live || studio.busy)
        }
    }
}

private struct VoiceHome: View {
    @ObservedObject var studio:VoiceStudio
    let collapsed:Bool
    @PanelState private var target = false
    @PanelState private var hover:Bool?
    @PanelState private var availability = "正在检查本地模型…"
    @Environment(\.accessibilityReduceMotion) private var still
    @PanelState private var includeMic = false
    @PanelState private var configure = false
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Text("新建转写").font(.system(size:15,weight:.semibold)).padding(.leading,collapsed ? 96 : 0);Spacer()
                Button("导入文件",systemImage:"folder",action:studio.choose).buttonStyle(.link)
            }.padding(.horizontal,26).frame(height:55)
            Divider()
            GeometryReader { geo in
            let compact = geo.size.height < 575
            ScrollView {
                VStack(spacing:compact ? 10 : 15) {
                    Image(systemName:"waveform").font(.system(size:40,weight:.medium)).foregroundStyle(waveRed)
                        .frame(width:compact ? 72 : 85,height:compact ? 72 : 85).background(Color.panel(0xFDE9EB,0x492F36),in:Circle()).padding(.top,compact ? 20 : 38)
                    Text("开始录音或导入文件").font(.system(size:22,weight:.semibold))
                    Text("录下现场对话、电脑声音，或从现有的音视频中提取文字。").foregroundStyle(Color.settingsSecondary)
                    HStack(spacing:14) {
                        option(true)
                        option(false).popover(isPresented:$configure) {
                            VStack(alignment:.leading,spacing:16) {
                                Text("录制系统声音").font(.headline)
                                Toggle("同时录入麦克风",isOn:$includeMic)
                                Button("开始录音") {
                                    configure = false;studio.start(mic:includeMic,system:true)
                                }.buttonStyle(ActionPill(tint:.toolActive))
                            }.padding(20)
                        }
                    }.padding(.top,compact ? 8 : 15)
                    VStack(spacing:9) {
                        Image(systemName:"doc.badge.arrow.up").font(.title2).foregroundStyle(Color.toolLink)
                        Text(target ? "松开以导入音视频" : "将音频或视频拖到这里")
                        Button("选择文件…",action:studio.choose).buttonStyle(ActionPill(tint:.toolActive,height:29))
                    }.frame(maxWidth:.infinity).frame(height:compact ? 114 : 127)
                        .background(target ? Color.toolSelection : Color.panel(0xF5F9FE,0x2B3541),in:RoundedRectangle(cornerRadius:14))
                        .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(Color.toolLink.opacity(target ? 1 : 0.48),style:StrokeStyle(lineWidth:target ? 2 : 1,dash:target ? [] : [5])))
                        .animation(still ? nil : .easeOut(duration:0.12),value:target)
                        .dropDestination(for:URL.self) { urls,_ in
                            guard urls.count == 1,let first = urls.first,first.isFileURL else { studio.issue = "请一次拖入一个本机音视频文件。";return false }
                            studio.load(first);return true
                        } isTargeted: { target = $0 }
                    VoicePickers(studio:studio).padding(.horizontal,14).padding(.top,10)
                    HStack {
                        VoiceDevicePicker(studio:studio)
                        Spacer()
                        Label(availability,systemImage:"cpu").lineLimit(2)
                    }.padding(.horizontal,14).font(.callout).foregroundStyle(Color.settingsSecondary)
                    .task(id:studio.language+studio.model) {
                        guard #available(macOS 26,*) else { availability = "本地转写需要 macOS 26";return }
                        let locale = Locale(identifier:VoiceStudio.languages[studio.language] ?? "zh-CN")
                        availability = "正在检查本地模型…"
                        let message = await AppleTranscription.availability(locale:locale,dictation:studio.model == "听写 · Apple")
                        if !Task.isCancelled { availability = message }
                    }
                    Label("录音和转写均在本机完成，音频不会上传。",systemImage:"lock.shield").foregroundStyle(Color.settingsSecondary).font(.callout).padding(.bottom,12)
                }.frame(maxWidth:556).padding(.horizontal,20).frame(maxWidth:.infinity)
            }.scrollBounceBehavior(.basedOnSize)
            }
        }
    }
    func option(_ mic:Bool) -> some View {
        Button { if mic { studio.start(mic:true,system:false) } else { configure = true } } label: {
            HStack(spacing:12) {
                Image(systemName:mic ? "mic.fill" : "speaker.wave.2.fill").font(.title2)
                    .foregroundStyle(mic ? recordingRed : Color.toolLink).frame(width:44,height:44).toolBox()
                VStack(alignment:.leading,spacing:7) {
                    Text(mic ? "麦克风录音" : "系统声音").font(.system(size:14.5,weight:.semibold))
                    Text(mic ? "录制身边的人声" : "可同时录入麦克风").font(.callout).foregroundStyle(Color.settingsSecondary)
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(Color.settingsSecondary)
            }.padding(.horizontal,16).frame(height:88).fridayGroup()
        }.buttonStyle(SettingsPressStyle())
            .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(Color.toolLink.opacity(hover == mic ? 0.48 : 0),lineWidth:1.2).allowsHitTesting(false))
            .background(Color.toolSelection.opacity(hover == mic ? 0.3 : 0),in:RoundedRectangle(cornerRadius:13))
            .onHover { inside in if inside { hover = mic } else if hover == mic { hover = nil } }
            .animation(still ? nil : .easeOut(duration:0.12),value:hover)
    }
}

private struct MeterText: View {
    @ObservedObject var meter:AudioMeter
    var long = false
    var body:some View { Text(VoiceNote.stamp(meter.time,long:long)).monospacedDigit() }
}

private struct VoiceWave: View {
    var peaks:[Float]
    var duration:Double
    var marks:[Double]
    var progress:Double = 1
    var live = true
    var times = [Double]()
    var body: some View {
        Canvas { context,size in
            let count = max(1,Int(size.width/(live ? 4 : 3)))
            let stride = size.width/CGFloat(count)
            let small = size.width < 55
            let levels = live && !small ? AudioMeter.bars(peaks:peaks,times:times,now:duration,count:count) : peaks
            for i in 0..<count {
                let idx = live && !small ? i : min(levels.count-1,Int(Double(i)/Double(count)*Double(levels.count)))
                let value = levels.indices.contains(idx) ? min(1,sqrt(CGFloat(levels[idx]))*1.45) : 0
                let height = max(2,size.height*value)
                let bar = CGRect(x:CGFloat(i)*stride,y:(size.height-height)/2,width:stride*0.64,height:height)
                let color:Color = live ? waveRed : CGFloat(i)/CGFloat(count) <= progress ? .toolLink : .secondary.opacity(0.42)
                context.fill(Path(roundedRect:bar,cornerRadius:1.2),with:.color(color))
            }
            guard !small else { return }
            let x = size.width*min(1,max(0,progress))
            context.fill(Path(CGRect(x:x-1,y:0,width:1.4,height:size.height)),with:.color(live ? waveRed : .toolLink))
            for mark in marks {
                let p = live ? 1-(duration-mark)/AudioMeter.span : mark/max(0.01,duration)
                if p < 0 || p > 1 { continue }
                context.fill(Path(CGRect(x:p*size.width,y:0,width:1,height:size.height)),with:.color(flagInk))
                context.draw(Text(Image(systemName:"flag.fill")).font(.caption2).foregroundColor(flagInk),at:CGPoint(x:min(size.width-5,p*size.width+4),y:5))
            }
        }
    }
}

private struct LiveWave: View {
    @ObservedObject var meter: AudioMeter
    let marks:[Double]
    var scale = false
    var paused = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        VStack(spacing:9) {
            VoiceWave(peaks:meter.peaks,duration:meter.time,marks:marks,times:meter.times)
                .scaleEffect(x:1,y:paused ? 0.45 : 1)
                .opacity(paused ? 0.7 : 1)
                .animation(still ? nil : .easeOut(duration:0.2),value:paused)
                .accessibilityLabel("最近 12 秒波形")
            if scale {
                GeometryReader { geo in
                    ForEach(0..<7,id:\.self) { n in
                        let s = meter.time-Double((6-n)*2)
                        Text(s < 0 ? " " : VoiceNote.stamp(s)).font(.caption).monospacedDigit().foregroundStyle(Color.settingsSecondary)
                            .fixedSize().position(x:geo.size.width*CGFloat(n)/6,y:7)
                    }
                }.frame(height:14)
            }
        }
    }
}

private struct FlagCount: View {
    let count:Int
    @Environment(\.accessibilityReduceMotion) private var still
    var body:some View {
        Label {
            Text("\(count) 个重点").monospacedDigit().contentTransition(.numericText())
        } icon: {
            Image(systemName:"flag.fill").symbolEffect(.bounce,options:.nonRepeating,value:still ? 0 : count)
        }.foregroundStyle(flagInk).animation(still ? nil : .smooth(duration:0.18),value:count)
    }
}

private struct MiniWave:View {
    @ObservedObject var meter:AudioMeter
    let paused:Bool
    @Environment(\.accessibilityReduceMotion) private var still
    var body:some View {
        let levels = Array(meter.peaks.suffix(8))
        HStack(spacing:1.5) {
            ForEach(0..<8,id:\.self) { i in
                let index = i + levels.count - 8
                let value = (index >= 0 && !paused) ? sqrt(CGFloat(levels[index])) : 0
                Capsule().fill(waveRed).frame(width:2.5,height:min(20,max(2,28*value)))
                    .animation(still ? nil : .linear(duration:paused ? 0.18 : 0.075),value:value)
            }
        }.frame(width:32,height:20)
    }
}

private struct VoiceButtons: View {
    @ObservedObject var studio: VoiceStudio
    var mini = false
    var body: some View {
        HStack(spacing:mini ? 9 : 16) {
            Button(studio.paused ? "继续" : "暂停",systemImage:studio.paused ? "play.fill" : "pause.fill",action:studio.pause)
            Button("标记",systemImage:"flag") { studio.flag() }
            Button("结束录音",systemImage:"stop.fill",action:studio.stop)
                .buttonStyle(ActionPill(tint:.panel(0xC62635,0xBE2B3B),width:mini ? 116 : 134,height:mini ? 32 : 36))
                .disabled(studio.switching)
        }.buttonStyle(ActionPill(width:mini ? 102 : 106,height:mini ? 32 : 36,secondaryFill:mini ? nil : .toolField))
    }
}

private struct VoiceLive: View {
    @ObservedObject var studio: VoiceStudio
    let collapsed:Bool
    @PanelState private var reading = false
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Button(action:studio.rename) { HStack { Text(studio.note?.title ?? "录音").font(.headline).lineLimit(1);Image(systemName:"pencil") } }.buttonStyle(.plain).padding(.leading,collapsed ? 96 : 0)
                Spacer()
                Button("收起到灵动岛",systemImage:"rectangle.compress.vertical") { TaskIsland.shared.collapse();ToolWindows.shared.hide("voice") }.buttonStyle(.link)
            }.padding(.horizontal,26).frame(height:55)
            Divider()
            VStack(spacing:16) {
                Text(studio.paused ? "●  已暂停" : "●  正在录音").foregroundStyle(recordingRed).font(.headline)
                MeterText(meter:studio.meter,long:true).font(.system(size:43,weight:.semibold))
                LiveWave(meter:studio.meter,marks:studio.note?.marks ?? [],scale:true,paused:studio.paused).padding(.horizontal,23).padding(.vertical,15).frame(height:125).fridayGroup()
                HStack(spacing:15) {
                    if studio.mic { VoiceDevicePicker(studio:studio);Divider() }
                    Toggle(isOn:Binding(get:{studio.system},set:studio.switchSystem)) { Label("系统声音",systemImage:"speaker.wave.2") }
                        .toggleStyle(.switch).disabled(!studio.mic || studio.switching).fixedSize()
                    Spacer()
                    FlagCount(count:studio.note?.marks.count ?? 0)
                }.frame(height:29).font(.callout)
                VoiceButtons(studio:studio)
                Divider()
                HStack {
                    Text("实时转写").font(.headline);Spacer()
                    Label("仅在本机处理",systemImage:"lock.shield").font(.callout).foregroundStyle(Color.settingsSecondary)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:6) {
                            ForEach(studio.note?.lines.suffix(80) ?? []) { line in
                                let flagged = studio.note?.marked(line) == true
                                HStack(alignment:.top) {
                                    Text(VoiceNote.stamp(line.time)).font(.callout).monospacedDigit().foregroundStyle(flagged ? flagInk : Color.settingsSecondary).frame(width:61)
                                    Text(line.text);Spacer()
                                    if flagged { Image(systemName:"flag.fill").foregroundStyle(flagInk) }
                                }.padding(8).background(flagged ? Color.panel(0xfff5e4,0x473a28) : .clear,in:RoundedRectangle(cornerRadius:8))
                            }
                            Text(studio.partial?.text ?? (studio.note?.lines.isEmpty == true ? "等待语音输入…" : "")).foregroundStyle(Color.toolLink).padding(.leading,76).id("last")
                        }
                        .background(ToolScrollObserver { bottom in reading = !bottom })
                    }.onChange(of:studio.partial) { _,_ in if !reading { proxy.scrollTo("last",anchor:.bottom) } }
                    .onChange(of:studio.note?.lines.count) { _,_ in if !reading { proxy.scrollTo("last",anchor:.bottom) } }
                    .overlay(alignment:.bottomTrailing) {
                        if reading {
                            Button("回到最新",systemImage:"arrow.down") { reading = false;proxy.scrollTo("last",anchor:.bottom) }
                                .buttonStyle(ActionPill(tint:.toolActive)).padding(4)
                        }
                    }
                }
            }.padding(.horizontal,26).padding(.vertical,17)
        }
    }
}

// 只在转写或重点变化时重建派生列表，播放进度不参加计算。
struct VoiceIndex: Sendable {
    var marked = Set<UUID>()
    var highlights = [TranscriptLine]()
    var summary = [TranscriptLine]()
    var todos = [TranscriptLine]()
    var speakers = [String:Int]()
    init(_ note:VoiceNote? = nil) {
        guard let note else { return }
        marked = note.markedIDs
        highlights = note.highlights
        summary = note.summary
        todos = note.todos
        for row in note.lines where !row.speaker.isEmpty && speakers[row.speaker] == nil {
            speakers[row.speaker] = speakers.count
        }
    }
}

private struct PlaybackWave:View {
    @ObservedObject var studio:VoiceStudio
    @ObservedObject var clock:PlaybackClock
    let note:VoiceNote
    @PanelState private var hover:CGFloat?
    @GestureState private var drag:CGFloat?
    var body:some View {
        GeometryReader { g in
            let width = max(1,g.size.width)
            let time = min(note.duration,max(0,(drag ?? hover ?? 0)/width*note.duration))
            let progress = (drag == nil ? clock.position : time)/max(0.01,note.duration)
            ZStack(alignment:.leading) {
                VoiceWave(peaks:studio.peaks,duration:note.duration,marks:note.marks,progress:progress,live:false)
                Capsule().fill(Color.toolLink).frame(width:2,height:34).offset(x:progress*(width-2))
                if let x = drag ?? hover {
                    Rectangle().fill(Color.toolLink.opacity(0.45)).frame(width:1).offset(x:x)
                    Text(VoiceNote.stamp(time)).font(.caption.monospacedDigit()).padding(.horizontal,7).padding(.vertical,4)
                        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:6))
                        .fixedSize().position(x:max(38,min(width-38,x)),y:-5)
                }
            }.contentShape(Rectangle()).onContinuousHover { state in
                if case let .active(pt) = state { hover = pt.x } else { hover = nil }
            }.gesture(DragGesture(minimumDistance:0)
                .updating($drag) { value,state,_ in state = value.location.x }
                .onEnded { value in studio.seek(note.duration*value.location.x/width) })
        }.frame(height:34).focusable()
        .onMoveCommand { dir in
            if dir == .left || dir == .right { studio.seek(studio.position+(dir == .left ? -5 : 5)) }
        }
        .accessibilityElement().accessibilityLabel("播放位置")
        .accessibilityValue(VoiceNote.stamp(studio.position)+"，共 "+VoiceNote.stamp(note.duration))
        .accessibilityAdjustableAction { direction in studio.seek(studio.position+(direction == .increment ? 5 : -5)) }
    }
}

private struct VoiceResult: View {
    @ObservedObject var studio:VoiceStudio
    @ObservedObject var clock:PlaybackClock
    let note:VoiceNote
    @PanelState private var query = ""
    @PanelState private var section = "原文转写"
    @PanelState private var follow = true
    let collapsed:Bool
    @PanelState private var index = VoiceIndex()
    @PanelState private var matches = [TranscriptLine]()
    @PanelState private var searching = false
    private struct Search:Equatable { let rows:[TranscriptLine]; let query:String }
    private var sectionTitle:String { section == "重点标记" ? "重点标记  \(note.marks.count)" : section }
    var selected:[TranscriptLine] {
        let data:[TranscriptLine]
        switch section {
        case "原文转写": data = note.lines
        case "会议摘要": data = index.summary
        case "待办事项": data = index.todos
        default: data = index.highlights
        }
        return data
    }
    var body: some View {
        let data = selected
        let rows = query.isEmpty ? data : matches
        let active = VoiceNote.current(clock.position,in:rows)?.time
        let scope = (query.isEmpty ? section : section+" · 搜索结果")+" · "+String(rows.count)+" 段"
        VStack(spacing:12) {
            HStack(spacing:14) {
                VStack(alignment:.leading,spacing:5) {
                    Button(action:studio.rename) {
                        HStack { Text(note.title).font(.system(size:17,weight:.semibold)).lineLimit(1);Image(systemName:"pencil") }
                    }.buttonStyle(.plain)
                    Text(note.date.formatted(date:.abbreviated,time:.shortened)+"  ·  "+VoiceNote.stamp(note.duration)+"  ·  "+note.language)
                        .font(.callout).foregroundStyle(Color.settingsSecondary)
                }
                Spacer()
                Button("复制",systemImage:"doc.on.doc") { toolCopy(note.export(rows,"txt")) }.buttonStyle(.link).disabled(rows.isEmpty || searching).help("复制"+scope)
                Menu {
                    Text(scope)
                    ForEach(["txt","md","srt","caf"],id:\.self) { ext in
                        Button(ext == "caf" ? "原始录音 · CAF" : ext.uppercased()) { studio.save(rows,ext:ext) }.disabled((rows.isEmpty || searching) && ext != "caf")
                    }
                    if !query.isEmpty || section != "原文转写" {
                        Divider()
                        Menu("完整转写 · "+String(note.lines.count)+" 段") {
                            ForEach(["txt","md","srt"],id:\.self) { ext in
                                Button(ext.uppercased()) { studio.save(note.lines,ext:ext) }
                            }
                        }.disabled(note.lines.isEmpty)
                    }
                } label: {
                    Label("导出…",systemImage:"square.and.arrow.up")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .foregroundStyle(.white).environment(\.colorScheme,.dark).frame(width:96,height:31)
                    .background(Color.toolActive,in:RoundedRectangle(cornerRadius:8))
                Menu {
                    Button("重新转写…",action:studio.retry)
                    Button("标记当前位置") { studio.flag(studio.position) }
                    Toggle("跟随播放位置",isOn:$follow)
                    Button("移到废纸篓") { studio.remove(note) }
                } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }.padding(.leading,collapsed ? 96 : 0).frame(height:55).padding(.top,10)
            ToolTabs(items:["原文转写","重点标记  \(note.marks.count)","会议摘要","待办事项"],selected:Binding(get:{ sectionTitle },set:{ section = $0.hasPrefix("重点") ? "重点标记" : $0 }),height:33,label:"转写内容",symbol:{ title in
                if title.hasPrefix("重点") { return "flag" }
                return ["原文转写":"text.alignleft","会议摘要":"doc.text","待办事项":"checklist"][title]
            })
            ToolSearch(title:"搜索转写内容",query:$query)
                .task(id:note) {
                    let result = await Task.detached(priority:.userInitiated) { VoiceIndex(note) }.value
                    if !Task.isCancelled { index = result }
                }
                .task(id:Search(rows:data,query:query)) {
                    let text = query
                    guard !text.isEmpty else { matches = [];searching = false;return }
                    searching = true
                    matches = []
                    do { try await Task.sleep(for:.milliseconds(90)) } catch { return }
                    let result = await Task.detached(priority:.userInitiated) {
                        data.filter { $0.text.localizedStandardContains(text) || $0.speaker.localizedStandardContains(text) }
                    }.value
                    if !Task.isCancelled { matches = result;searching = false }
                }
            if section == "会议摘要" || section == "待办事项" {
                Text(section == "会议摘要" ? "根据重点标记和关键词摘录原文" : "根据行动关键词筛选，需人工确认")
                    .font(.callout).foregroundStyle(Color.settingsSecondary).frame(maxWidth:.infinity,alignment:.leading)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:4) {
                        ForEach(rows,id:\.time) { line in
                            resultRow(line,active:line.time == active).id(line.time)
                        }
                    }
                }.overlay {
                    if rows.isEmpty {
                        VStack(spacing:10) {
                            Text(searching ? "正在搜索…" : note.lines.isEmpty ? "暂无转写文字，可直接回听录音。" : !query.isEmpty ? "暂无匹配内容" : section == "重点标记" ? "播放时可标记重点" : "暂无"+section).foregroundStyle(Color.settingsSecondary)
                            if note.lines.isEmpty { Button("重新转写",action:studio.retry) }
                        }
                    }
                }.onChange(of:active) { _,value in if follow,studio.playing,let value { proxy.scrollTo(value,anchor:.center) } }
            }
            Divider()
            PlaybackWave(studio:studio,clock:clock,note:note)
            HStack {
                Text(VoiceNote.stamp(studio.position)).bold().monospacedDigit()
                Text("/ "+VoiceNote.stamp(note.duration)).foregroundStyle(Color.settingsSecondary)
                Spacer()
                FridayToolButton(studio.muted ? "speaker.slash" : "speaker.wave.2","静音",action:studio.volume)
                Picker("倍速",selection:Binding(get:{ studio.speed },set:studio.rate)) {
                    ForEach([Float(0.5),0.75,1,1.25,1.5,2],id:\.self) { value in Text("\(String(value))×").tag(value) }
                }.labelsHidden().frame(width:84)
            }.overlay {
                HStack(spacing:18) {
                    FridayToolButton("gobackward.10","后退 10 秒") { studio.seek(studio.position-10) }
                    Button(action:studio.playPause) {
                        Image(systemName:studio.playing ? "pause.fill" : "play.fill").foregroundStyle(.white)
                            .frame(width:37,height:37).background(Color.toolActive,in:Circle())
                    }.buttonStyle(.plain).keyboardShortcut(.space,modifiers:[]).accessibilityLabel(studio.playing ? "暂停" : "播放")
                    FridayToolButton("goforward.10","前进 10 秒") { studio.seek(studio.position+10) }
                }
            }.frame(height:40).padding(.bottom,15)
        }.padding(.horizontal,24)
    }
    func resultRow(_ line:TranscriptLine,active:Bool) -> some View {
        let marked = section.hasPrefix("重点") || index.marked.contains(line.id)
        let palette:[Color] = [.toolLink,.panel(0x6936B6,0xC5A4FF),.toolStatus,.panel(0x984700,0xFFCA73)]
        return HStack(alignment:.top,spacing:11) {
            Button { studio.seek(line.time,play:true) } label: {
                Text(VoiceNote.stamp(line.time)).font(.callout.bold()).monospacedDigit().frame(minWidth:46)
            }.buttonStyle(.link)
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:6) {
                    Image(systemName:"person.fill").foregroundStyle(palette[(index.speakers[line.speaker] ?? 0)%palette.count])
                    Text(line.speaker.isEmpty ? (section == "重点标记" && note.current(line.time) == nil ? "时间标记" : "发言人") : line.speaker)
                        .foregroundStyle(Color.settingsSecondary).lineLimit(1)
                }.font(.callout).help("可在更多操作里编辑发言人")
                Text(line.text).font(.system(size:14)).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            }
            Spacer(minLength:0)
            if marked { Image(systemName:"flag.fill").foregroundStyle(flagInk) }
            Menu {
                Button("回听片段") { studio.seek(line.time,play:true) }
                Button(marked ? "取消重点" : "标记重点") {
                    if section.hasPrefix("重点") { studio.flag(line.time);section = "原文转写" }
                    else { studio.toggle(line) }
                }
                if !section.hasPrefix("重点") { Button("编辑文字与发言人…") { studio.edit(line) } }
                Button("复制文字") { toolCopy(line.text) }
            } label: { Image(systemName:"ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.padding(.horizontal,12).padding(.vertical,9).background(active ? Color.toolSelection : .clear,in:RoundedRectangle(cornerRadius:10))
        .overlay(alignment:.leading) { if active { Capsule().fill(Color.toolActive).frame(width:3).padding(.vertical,8) } }
        .contentShape(Rectangle()).onTapGesture { studio.seek(line.time,play:true) }
    }
}

struct RecordingCap: View {
    @ObservedObject var studio: VoiceStudio
    @ObservedObject var meter: AudioMeter
    let gap: CGFloat
    var body: some View {
        HStack(spacing:0) {
            HStack(spacing:4) {
                Circle().fill(studio.paused ? .orange : .red).frame(width:7,height:7)
                MiniWave(meter:meter,paused:studio.paused)
            }.frame(width:60)
            Color.clear.frame(width:gap > 0 ? gap : 18)
            Text(VoiceNote.stamp(meter.time)).monospacedDigit().font(.system(size:12.5,weight:.semibold))
                .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.75).frame(width:60)
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.black).contentShape(Rectangle())
    }
}

struct RecordingIsland: View {
    @ObservedObject var island: TaskIsland
    @ObservedObject var studio: VoiceStudio
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:7) {
                Circle().fill(studio.paused ? .orange : .red).frame(width:8,height:8)
                Text(studio.paused ? "已暂停" : "正在录音").font(.headline)
                MeterText(meter:studio.meter).foregroundStyle(recordingRed).font(.headline)
                Spacer()
                FridayToolButton("arrow.up.left.and.arrow.down.right","打开录音窗口") { island.collapse();studio.show() }
                FridayToolButton("gearshape","转写设置") { island.collapse();studio.settings?() }
                FridayToolButton("chevron.up","收起录音",action:island.collapse)
            }.frame(height:44).padding(.leading,15).padding(.trailing,9)
            Divider()
            VStack(spacing:11) {
                HStack {
                    Text(studio.note?.title ?? "录音").font(.headline).lineLimit(1)
                    Spacer()
                    FlagCount(count:studio.note?.marks.count ?? 0)
                }
                LiveWave(meter:studio.meter,marks:studio.note?.marks ?? [],paused:studio.paused).frame(height:46)
                HStack {
                    Label(studio.source,systemImage:"mic")
                    Spacer()
                    Text(studio.paused ? "已暂停" : studio.issue.isEmpty ? "本机转写中" : "查看录音提示").foregroundStyle(Color.toolLink)
                }.font(.callout).foregroundStyle(Color.settingsSecondary)
                VoiceButtons(studio:studio,mini:true)
            }.padding(.horizontal,15).frame(height:173)
            if !island.active.isEmpty {
                Divider()
                ScrollView {
                    SessionRows(rows:island.active,open:island.open,copy:island.copyCommand).padding(6)
                }.scrollBounceBehavior(.basedOnSize).scrollIndicators(island.active.count > 3 ? .visible : .automatic)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            .background(Color.toolSurface,in:RoundedRectangle(cornerRadius:18)).padding([.bottom,.horizontal],3)
    }
}
