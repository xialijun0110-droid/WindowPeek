import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct VoiceNote: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var date = Date()
    var duration = 0.0
    var language = "中文优先"
    var origin = "录音"
    var lines = [TranscriptLine]()
    var marks = [Double]()
    static var folder:URL { URL.applicationSupportDirectory.appending(path:(Bundle.main.bundleIdentifier ?? "WindowPeek")+"/Recordings") }
    var audio:URL { Self.folder.appendingPathComponent(id.uuidString+".caf") }
    var json:URL { Self.folder.appendingPathComponent(id.uuidString+".json") }
    func save() throws {
        try FileManager.default.createDirectory(at:Self.folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(self).write(to:json,options:.atomic)
    }
    static func all() throws -> [Self] {
        guard FileManager.default.fileExists(atPath:folder.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
        var notes = [Self]()
        for url in urls where url.pathExtension == "caf" {
            guard let id = UUID(uuidString:url.deletingPathExtension().lastPathComponent) else { continue }
            var note = (try? JSONDecoder().decode(Self.self,from:Data(contentsOf:url.deletingPathExtension().appendingPathExtension("json")))) ?? Self(id:id,title:"恢复的录音")
            guard note.id == id else { continue }
            if let f = try? AVAudioFile(forReading:url),f.processingFormat.sampleRate > 0 {
                note.duration = Double(f.length)/f.processingFormat.sampleRate
            }
            if note.duration > 0 { notes.append(note) }
        }
        return notes.sorted { $0.date > $1.date }
    }
    static func stamp(_ time:Double,long:Bool = false) -> String {
        let s = time.isFinite ? Int(max(time,0)) : 0
        let text = String(format:"%02d:%02d",(s/60)%60,s%60)
        return long || s >= 3600 ? String(format:"%02d:",s/3600)+text : text
    }
    // 以实际识别区间为准，静音处的标记仍保留时间，但不借用上一句的文字。
    static func current(_ time:Double,in rows:[TranscriptLine]) -> TranscriptLine? {
        var low = 0, high = rows.count
        while low < high {
            let mid = (low+high)/2
            if rows[mid].time <= time { low = mid+1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let line = rows[low-1]
        return time < max(line.time+0.001,line.end) ? line : nil
    }
    func current(_ time:Double) -> TranscriptLine? { Self.current(time,in:lines) }
    func marked(_ line:TranscriptLine) -> Bool {
        marks.contains { $0 >= line.time && $0 < max(line.time+0.001,line.end) && current($0)?.id == line.id }
    }
    var markedIDs:Set<UUID> { Set(marks.compactMap { current($0)?.id }) }
    var highlights:[TranscriptLine] {
        marks.map { t in
            let match = current(t)
            return TranscriptLine(time:t,end:match?.end ?? (t+0.3),text:match?.text ?? "时间标记（无转写）",speaker:match?.speaker ?? "")
        }
    }
    var summary:[TranscriptLine] {
        if !marks.isEmpty {
            let ids = markedIDs
            return lines.filter { ids.contains($0.id) }
        }
        let keys = ["确认","决定","结论","重点","方案","计划","目标","agreed","decided"]
        let result = lines.filter { row in keys.contains(where:{ row.text.localizedCaseInsensitiveContains($0) }) }
        return Array((result.isEmpty ? lines : result).prefix(8))
    }
    var todos:[TranscriptLine] {
        let keys = ["需要","负责","记得","待办","跟进","完成","明天","下周","安排","todo","will ","follow up"]
        return lines.filter { row in keys.contains(where:{ row.text.localizedCaseInsensitiveContains($0) }) }
    }
    func export(_ rows:[TranscriptLine],_ ext:String) -> String {
        func srt(_ t:Double) -> String {
            let value = Int(max(0,t)*1000)
            return Self.stamp(Double(value/1000),long:true) + String(format:",%03d",value%1000)
        }
        if ext == "srt" {
            return rows.enumerated().map { i,r in "\(i+1)\n\(srt(r.time)) --> \(srt(max(r.time+0.3,r.end)))\n\(r.text)\n" }.joined(separator:"\n")
        }
        return (ext == "md" ? "# \(title)\n\n" : "") + rows.map { r in
            let speaker = r.speaker.isEmpty ? "" : "\(r.speaker)  "
            return "[\(Self.stamp(r.time))] \(speaker)\(r.text)"
        }.joined(separator:ext == "md" ? "\n\n" : "\n")
    }
}

@MainActor final class AudioMeter: ObservableObject {
    @Published var time = 0.0
    static let span:Double = 12
    private(set) var peaks = [Float]()
    private(set) var times = [Double]()
    func reset() { times.removeAll();peaks.removeAll();time = 0 }
    func add(_ value:Float,at t:Double) {
        times.append(t);peaks.append(value)
        while let first = times.first,t-first >= Self.span {
            times.removeFirst();peaks.removeFirst()
        }
        time = t
    }
    // 窄窗口合并同一时间格内的峰值，宽窗口补齐间隔。波形和标记共用 12 秒刻度。
    static func bars(peaks:[Float],times:[Double],now:Double,count:Int) -> [Float] {
        guard count > 0 else { return [] }
        var result = [Float](repeating:0,count:count)
        var prior = -1
        for (value,t) in zip(peaks,times) where t > now-span && t <= now {
            let index = min(count-1,max(0,Int(ceil((1-(now-t)/span)*Double(count)))-1))
            if prior >= 0 && index > prior+1 {
                for i in (prior+1)..<index { result[i] = result[prior]+(value-result[prior])*Float(i-prior)/Float(index-prior) }
            }
            result[index] = max(result[index],value)
            prior = index
        }
        return result
    }
}

// 将播放时钟与录音列表分开，进度更新无需刷新侧栏和其他窗口。
@MainActor final class PlaybackClock: ObservableObject {
    @Published var position = 0.0
}

@MainActor final class VoiceStudio: ObservableObject {
    static let shared = VoiceStudio()
    static let languages = ["中文优先":"zh-CN","英语":"en-US","日语":"ja-JP","粤语":"zh-HK","韩语":"ko-KR"]
    @Published var language = UserDefaults.standard.string(forKey:"audio.language") ?? "中文优先" {
        didSet { UserDefaults.standard.set(language,forKey:"audio.language") }
    }
    @Published var model = UserDefaults.standard.string(forKey:"audio.model") ?? "标准 · Apple" {
        didSet { UserDefaults.standard.set(model,forKey:"audio.model") }
    }
    @Published var notes = [VoiceNote]()
    @Published var note:VoiceNote?
    @Published var live = false
    @Published var paused = false
    @Published var status = ""
    @Published var issue = ""
    @Published var partial:TranscriptLine?
    @Published var system = false
    @Published var switching = false
    @Published var device = VoiceInput.automatic
    @Published var mic = false
    @Published var peaks = [Float]()
    @Published var playing = false
    let clock = PlaybackClock()
    var position:Double {
        get { clock.position }
        set { clock.position = newValue }
    }
    @Published var speed:Float = 1
    @Published var muted = false
    var settings:(() -> Void)?
    let meter = AudioMeter()
    private var recorder:VoiceCapture?
    private var player:AVAudioPlayer?
    private var ticker:Task<Void,Never>?
    private var work:Task<Void,Never>?
    private var latest:Task<Void,Never>?
    private var loaded = false
    private var quit = false
    private var collecting = false
    private var oldLines = [TranscriptLine]()
    var busy:Bool { !status.isEmpty }
    var source:String { mic ? (system ? "麦克风 + 系统声音" : "麦克风") : "系统声音" }
    func show() {
        if !loaded {
            loaded = true
            Task {
                do {
                    let items = try await Task.detached { try VoiceNote.all() }.value
                    let ids = Set(notes.map(\.id))
                    notes += items.filter { !ids.contains($0.id) }
                } catch { issue = error.localizedDescription }
            }
        }
        ToolWindows.shared.show("voice",title:"录音转文字",size:CGSize(width:920,height:650),minimum:CGSize(width:812,height:590)) { VoiceWindow(studio:self) }
    }
    func select(_ item: VoiceNote?) {
        guard !busy,!live else { return }
        stopPlayer()
        issue = "";note = item;peaks = [];partial = nil
        if let item { waveform(item) }
    }
    private func waveform(_ item:VoiceNote) {
        latest?.cancel()
        latest = Task {
            do {
                let data = try await Task.detached(priority:.utility) { try VoiceAudio.peaks(item.audio) }.value
                if !Task.isCancelled,note?.id == item.id { peaks = data }
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
    private func persist() {
        guard var n = note else { return }
        if live { n.duration = meter.time }
        if let i = notes.firstIndex(where:{ $0.id == n.id }) { notes[i] = n }
        else { notes.insert(n,at:0) }
        do { try n.save() } catch { issue = "未能保存记录 · "+error.localizedDescription }
    }
    func rename() {
        guard let note else { return }
        let name = NSTextField(string:note.title)
        name.frame = NSRect(x:0,y:0,width:300,height:25)
        let prompt = NSAlert(); prompt.messageText = "录音名称";prompt.accessoryView = name
        prompt.addButton(withTitle:"保存");prompt.addButton(withTitle:"取消")
        if prompt.runModal() == .alertFirstButtonReturn, !name.stringValue.trimmingCharacters(in:.whitespaces).isEmpty {
            self.note?.title = name.stringValue;persist()
        }
    }
    func edit(_ line:TranscriptLine) {
        guard let index = note?.lines.firstIndex(where:{ $0.id == line.id }) else { return }
        let speaker = NSTextField(string:line.speaker), text = NSTextField(wrappingLabelWithString:line.text)
        speaker.placeholderString = "发言人（可选）"
        text.isEditable = true;text.isSelectable = true;text.isBordered = true;text.drawsBackground = true
        let view = NSView(frame:NSRect(x:0,y:0,width:372,height:148))
        speaker.frame = NSRect(x:0,y:120,width:372,height:25);text.frame = NSRect(x:0,y:0,width:372,height:110)
        view.addSubview(speaker);view.addSubview(text)
        let alert = NSAlert();alert.messageText = "编辑转写 · "+VoiceNote.stamp(line.time);alert.accessoryView = view
        alert.addButton(withTitle:"保存");alert.addButton(withTitle:"取消")
        if alert.runModal() == .alertFirstButtonReturn,!text.stringValue.isEmpty {
            note?.lines[index].speaker = speaker.stringValue;note?.lines[index].text = text.stringValue;persist()
        }
    }
    func remove(_ n:VoiceNote) {
        guard !live,!busy,toolConfirm("移到废纸篓？","移走「\(n.title)」的本地录音与转写，不操作原始导入文件。","移走") else { return }
        do {
            if n.id == note?.id { select(nil) }
            for url in [n.audio,n.json] where FileManager.default.fileExists(atPath:url.path) {
                try FileManager.default.trashItem(at:url,resultingItemURL:nil)
            }
            notes.removeAll { $0.id == n.id }
        } catch { issue = error.localizedDescription }
    }

    private func recognizer() async throws -> LocalTranscription {
        guard let id = note?.id else { throw ToolProblem("未选中录音。") }
        let locale = Locale(identifier:Self.languages[language] ?? "zh-CN")
        guard #available(macOS 26,*) else { throw ToolProblem("本地转写需要 macOS 26 或以上版本。仍可录音和回听。") }
        return try await AppleTranscription.open(locale:locale,dictation:model == "听写 · Apple") { [weak self] row,final in
            Task { @MainActor in
                guard let self,self.note?.id == id,self.collecting else { return }
                if final {
                    self.partial = nil
                    if let last = self.note?.lines.last,last.time == row.time { self.note?.lines.removeLast() }
                    self.note?.lines.append(row)
                    if self.live,self.note?.lines.count.isMultiple(of:8) == true { self.persist() }
                } else { self.partial = row }
            }
        }
    }
    func start(mic:Bool,system:Bool) {
        guard !live,!busy,mic || system else { return }
        stopPlayer()
        let entry = VoiceNote(title:"录音 "+Date().formatted(date:.numeric,time:.shortened),language:language)
        self.mic = mic;self.system = system
        issue = "";status = "正在准备本地语音识别…";note = entry
        meter.reset();partial = nil;peaks = []
        let capture = VoiceCapture()
        capture.meter = { [weak self] t,peak in
            Task { @MainActor in
                guard let self,self.note?.id == entry.id else { return }
                self.meter.add(peak,at:t)
            }
        }
        capture.issue = { [weak self] message,fatal in
            Task { @MainActor in
                guard let self,self.note?.id == entry.id else { return }
                self.issue = message
                if fatal { self.stop() }
            }
        }
        work = Task {
            var speech:LocalTranscription?
            do { speech = try await recognizer() }
            catch { issue = error.localizedDescription }
            do {
                try Task.checkCancellation()
                status = "正在连接录音设备…"
                try entry.save()
                collecting = true
                try await capture.begin(entry.audio,microphone:mic,desktop:system,recognizer:speech,device:device)
                recorder = capture; paused = false; live = true
                TaskIsland.shared.recordingChanged(true)
                persist()
            } catch {
                collecting = false; speech?.cancel()
                _ = try? await capture.stop()
                issue = error.localizedDescription;note = nil
                if (try? AVAudioFile(forReading:entry.audio).length) ?? 0 == 0 {
                    try? FileManager.default.removeItem(at:entry.audio)
                    try? FileManager.default.removeItem(at:entry.json)
                }
            }
            status = ""
        }
    }
    func chooseInput(_ input:VoiceInput) {
        guard !busy,!switching else { return }
        guard live,let recorder else { device = input;return }
        guard mic,input.id != device.id else { return }
        switching = true
        Task {
            defer { switching = false }
            do {
                try await Task.detached(priority:.userInitiated) { try recorder.selectInput(input) }.value
                device = input
            } catch { issue = error.localizedDescription }
        }
    }
    func switchSystem(_ on:Bool) {
        guard mic,live,!switching,let recorder else { return }
        switching = true
        Task {
            do { try await recorder.toggleSystem(on);system = on }
            catch { issue = error.localizedDescription }
            switching = false
        }
    }
    func pause() { guard live,!busy else { return }; paused.toggle(); recorder?.pause(paused) }
    func flag(_ t:Double? = nil) {
        let time = t ?? meter.time
        if let i = note?.marks.firstIndex(where:{ abs($0-time) < 0.35 }) { note?.marks.remove(at:i) }
        else { note?.marks.append(time);note?.marks.sort() }
        persist()
    }
    func toggle(_ row: TranscriptLine) {
        guard var item = note else { return }
        if item.marked(row) {
            let remaining = item.marks.filter { item.current($0)?.id != row.id }
            item.marks = remaining
            note = item
            persist()
        } else { flag(row.time) }
    }
    func stop() {
        guard live,!busy,!switching,let recorder else { return }
        status = "正在保存录音…"
        TaskIsland.shared.recordingChanged(false)
        show()
        work = Task {
            do {
                let speech = try await recorder.stop()
                status = "正在完成转写…"
                try await speech?.finish()
            } catch { issue = error.localizedDescription }
            await Task.yield()
            collecting = false
            if let partial,partial.time > (note?.lines.last?.time ?? -1) { note?.lines.append(partial) }
            self.partial = nil;self.recorder = nil
            note?.duration = meter.time
            live = false;paused = false;status = ""
            persist()
            if let note { waveform(note) }
            if quit { NSApp.reply(toApplicationShouldTerminate:true) }
        }
    }
    func prepareQuit() -> NSApplication.TerminateReply {
        if live,!busy,!switching {
            guard toolConfirm("录音还在进行","退出之前会先保存录音与转写。","结束并退出") else { return .terminateCancel }
            quit = true;stop();return .terminateLater
        }
        if busy || switching { show();NSSound.beep();return .terminateCancel }
        return .terminateNow
    }
    func choose() {
        guard !live,!busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio,.movie,.audiovisualContent]
        if panel.runModal() == .OK,let url = panel.url { load(url) }
    }
    func load(_ url:URL) {
        show()
        guard url.isFileURL,!live,!busy else { return }
        select(nil)
        var item = VoiceNote(title:url.deletingPathExtension().lastPathComponent,language:language,origin:"导入")
        status = "正在导入音轨…"
        work = Task {
            do {
                try item.save()
                item.duration = try await VoiceAudio.importFile(url,to:item.audio)
                note = item;persist();waveform(item)
                await analyze()
            } catch {
                try? FileManager.default.removeItem(at:item.audio);try? FileManager.default.removeItem(at:item.json)
                issue = error.localizedDescription
            }
            status = ""
        }
    }
    func retry() {
        guard !busy,!live,let note else { return }
        guard note.lines.isEmpty || toolConfirm("重新转写？","成功后会用新结果替换当前文字和发言人编辑，保留原始录音及标记。","重新转写") else { return }
        stopPlayer()
        work = Task { await analyze() }
    }
    private func analyze() async {
        guard let url = note?.audio else { return }
        status = "正在准备本地语音识别…";issue = ""
        var speech:LocalTranscription?
        oldLines = note?.lines ?? []
        do {
            let engine = try await recognizer()
            speech = engine
            collecting = true;note?.lines = [];partial = nil
            try await VoiceAudio.transcribe(url,using:engine) { [weak self] fraction in
                Task { @MainActor in
                    if let self,self.collecting {
                        self.status = fraction == 1 ? "正在整理转写…" : "正在转写 · \(Int(fraction*100))%"
                    }
                }
            }
            await Task.yield()
            guard note?.lines.isEmpty == false else { throw ToolProblem("没有识别到语音。可检查语言后重新转写。") }
            note?.language = language
        } catch {
            speech?.cancel()
            if !oldLines.isEmpty { note?.lines = oldLines }
            issue = error is CancellationError ? "已取消转写" : error.localizedDescription
        }
        collecting = false;oldLines = [];partial = nil;status = "";persist()
    }
    func cancel() { if !live { work?.cancel() } }

    func stopPlayer() { ticker?.cancel();player?.stop();player = nil;playing = false;position = 0 }
    private func preparePlayer() -> AVAudioPlayer? {
        guard let item = note,!live else { return nil }
        if player == nil {
            do {
                player = try AVAudioPlayer(contentsOf:item.audio);player?.enableRate = true
                player?.rate = speed;player?.volume = muted ? 0 : 1
            } catch { issue = error.localizedDescription }
        }
        return player
    }
    func seek(_ t:Double,play:Bool = false) {
        guard let p = preparePlayer() else { return }
        p.currentTime = max(0,min(t,p.duration));position = p.currentTime
        if play && !playing { playPause() }
    }
    func playPause() {
        guard let p = preparePlayer() else { return }
        if p.isPlaying { p.pause();playing = false;ticker?.cancel();return }
        if position >= p.duration-0.01 { p.currentTime = 0 }
        guard p.play() else { issue = "无法播放录音";return }
        playing = true
        ticker?.cancel()
        ticker = Task {
            while !Task.isCancelled && p.isPlaying {
                position = p.currentTime
                do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            }
            if !Task.isCancelled { playing = false;position = p.duration }
        }
    }
    func volume() { muted.toggle();player?.volume = muted ? 0 : 1 }
    func rate(_ value:Float) { speed = value;player?.rate = value }
    func save(_ rows:[TranscriptLine],ext:String) {
        guard let n = note else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = n.title.replacingOccurrences(of:"/",with:"-")+"."+ext
        guard panel.runModal() == .OK,let url = panel.url else { return }
        do {
            if ext == "caf" { try Data(contentsOf:n.audio,options:.mappedIfSafe).write(to:url,options:.atomic) }
            else { try n.export(rows,ext).write(to:url,atomically:true,encoding:.utf8) }
        } catch { issue = error.localizedDescription }
    }
}
