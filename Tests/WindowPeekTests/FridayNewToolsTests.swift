import Testing
import AppKit
import PDFKit
import AVFoundation
@testable import WindowPeek

struct FridayNewToolsTests {
    private func sandbox() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        return dir
    }

    @Test func wheelHitsAndFallback() {
        #expect(WheelPreferences.sector(x:0,y:0) == nil)
        #expect(WheelPreferences.sector(x:0,y:196) == nil)
        for i in 0..<8 {
            let t = Double(i)*Double.pi/4
            #expect(WheelPreferences.sector(x:130*sin(t),y:-130*cos(t)) == i)
        }
        var prefs = WheelPreferences()
        prefs.order["图片"] = [.merge,.merge]
        #expect(prefs.items(.image) == WheelKind.image.items)
        #expect(WheelKind.kind(of:[URL(fileURLWithPath:"/tmp/1.pdf")]) == .pdf)
        #expect(WheelKind.kind(of:[URL(fileURLWithPath:"/tmp/1.png"),URL(fileURLWithPath:"/tmp/2.jpg")]) == .image)
        #expect(WheelKind.kind(of:[URL(fileURLWithPath:"/tmp/1.pdf"),URL(fileURLWithPath:"/tmp/2.jpg")]) == .document)
    }

    @Test func wheelFolderAndExtensionlessDetails() async throws {
        let base = try sandbox()
        defer { try? FileManager.default.removeItem(at:base) }
        let dir = base.appendingPathComponent("项目",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        let plain = base.appendingPathComponent("README")
        try Data("file".utf8).write(to:plain)
        let folder = await WheelInfo.fetch([dir])
        #expect(folder.dialDetail == "文件夹")
        let mixed = await WheelInfo.fetch([dir,plain])
        #expect(mixed.dialDetail == "文件和文件夹")
        let file = await WheelInfo.fetch([plain])
        #expect(file.dialDetail?.hasPrefix("文件 · ") == true)
        #expect(file.bytes == 4)
        #expect(WheelInfo().dialDetail == nil)
    }

    @Test func imagesRoundTripAndNeverOverwrite() async throws {
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("测试.png")
        let c = try #require(CGContext(data:nil,width:220,height:180,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(red:1,green:0.2,blue:0.1,alpha:0.6));c.fill(CGRect(x:0,y:0,width:200,height:165))
        let source = try #require(c.makeImage())
        var job = WheelWork(job:.shrink,files:[url])
        let bytes = try job.encoded(source,as:"PNG")
        try bytes.write(to:url)
        for format in ["JPEG","PNG","WebP"] {
            job.format = format
            let first = try await job.run()
            let second = try await job.run()
            #expect(first != second)
            let read = try #require(CGImageSourceCreateWithURL(first[0] as CFURL,nil))
            let decoded = try #require(CGImageSourceCreateImageAtIndex(read,0,nil))
            #expect(decoded.width == 220)
            #expect(decoded.height == 180)
            if format == "WebP" { #expect(decoded.alphaInfo != .none) }
        }
        job.job = .resize;job.width = 110;job.format = "PNG"
        let changed = try await job.run()
        #expect(try job.transform(changed[0]).width == 110)
        #expect(try Data(contentsOf:url) == bytes)
    }

    @Test func pdfOperationsAndRanges() async throws {
        #expect(try WheelWork.pageNumbers("2,1-3，5",count:5) == [1,0,2,4])
        for invalid in ["0","1-5","3-2","1,,3","",":"] {
            #expect(throws:ToolProblem.self) { try WheelWork.pageNumbers(invalid,count:4) }
        }
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at:dir) }
        let files = ["a.pdf","b.pdf"].map { dir.appendingPathComponent($0) }
        for (i,file) in files.enumerated() {
            var rect = CGRect(x:0,y:0,width:320+i,height:240)
            let ctx = try #require(CGContext(file as CFURL,mediaBox:&rect,nil))
            for _ in 0...i {
                ctx.beginPDFPage(nil);ctx.fill(rect);ctx.endPDFPage()
            }
            ctx.closePDF()
        }
        let merged = try await WheelWork(job:.merge,files:files.reversed()).run()
        let pdf = try #require(PDFDocument(url:merged[0]))
        #expect(pdf.pageCount == 3)
        #expect(pdf.page(at:0)?.bounds(for:.mediaBox).width == 321)
        let extracted = try await WheelWork(job:.extract,files:merged,input:"1,3").run()
        #expect(PDFDocument(url:extracted[0])?.pageCount == 2)
        let split = try await WheelWork(job:.split,files:merged).run()
        #expect(split.count == 3)
        let reduced = try await WheelWork(job:.reduce,files:merged).run()
        #expect(PDFDocument(url:reduced[0])?.pageCount == 3)
        let png = try await WheelWork(job:.raster,files:merged).run()
        #expect(png.count == 3)
    }

    @Test func groupStopsOnlyOwnedUnsharedServices() {
        let group = DevGroup(name:"后端",members:["db","cache","api","external"])
        let owned:Set<String> = ["db","cache","api"]
        #expect(DevGroup.stopOrder(group,owned:owned,other:[["cache"]]) == ["api","db"])
        #expect(DevGroup.stopOrder(group,owned:[],other:[]).isEmpty)
        let identifier = String(repeating:"b",count:64)
        let items = DevReader.containers("\(identifier)\tredis-cache\tredis:7.2\trunning\t127.0.0.1:6379->6379/tcp\tUp 3 hours\ninvalid")
        #expect(items.count == 1)
        #expect(items.first?.port == 6379)
        #expect(items.first?.ready == true)
        let log = DevLog.masked("Authorization: Bearer TOKENVAL  password=PASSVAL api_key=KEYVAL redis://user:PASSVAL@localhost")
        #expect(!log.contains("VAL"))
    }

    @Test func audioImportAndPeakExtraction() async throws {
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at:dir) }
        let source = dir.appendingPathComponent("voice.caf")
        let copy = dir.appendingPathComponent("copy.caf")
        do {
            let file = try VoiceAudio.makeFile(source)
            let samples = try #require(AVAudioPCMBuffer(pcmFormat:VoiceAudio.format,frameCapacity:16000))
            samples.frameLength = 16000
            for i in 0..<16000 { samples.floatChannelData?[0][i] = i > 8000 ? 0.25 : 0 }
            let clone = try #require(samples.copy() as? AVAudioPCMBuffer)
            #expect(clone.frameLength == 16000)
            try file.write(from:clone)
        }
        let duration = try await VoiceAudio.importFile(source,to:copy)
        #expect(abs(duration-1) < 0.01)
        #expect(try AVAudioFile(forReading:copy).length == 16000)
        let peaks = try VoiceAudio.peaks(copy)
        #expect(peaks.count == 360)
        #expect(peaks[0] == 0)
        #expect(peaks[300] >= 0.24)
    }

    @Test func timelineAndRecordingGeometry() throws {
        let a = TranscriptLine(time:0,end:4,text:"开会")
        let b = TranscriptLine(time:4,end:10,text:"下周安排评审")
        let note = VoiceNote(title:"评审",lines:[a,b],marks:[5.5])
        #expect(note.current(4)?.id == b.id)
        #expect(note.summary == [b])
        #expect(note.todos == [b])
        #expect(note.export([b],"srt").contains("00:00:04,000 --> 00:00:10,000"))
        #expect(VoiceNote.stamp(3661) == "01:01:01")
        let rect = CGRect(x:0,y:0,width:1440,height:900)
        let g = IslandGeometry(frame:rect,safeTop:0,left:nil,right:nil)
        #expect(g.rect(expanded:true,available:rect.size,count:1,recording:true).height == g.height+300)
        #expect(g.rect(expanded:true,available:rect.size,count:0,recording:true).height == g.height+224)
    }
}

extension FridayNewToolsTests {
    @Test func wheelBoundaryHysteresisAndCenter() {
        for i in 0..<8 {
            func hit(_ angle:Double,previous:Int) -> Int? {
                let rad = (Double(i)*45+angle)*Double.pi/180
                return WheelPreferences.sector(x:145*sin(rad),y:-145*cos(rad),previous:previous)
            }
            for n in 0..<20 {
                #expect(hit(n.isMultiple(of:2) ? 22.75 : 22.25,previous:i) == i)
                #expect(hit(n.isMultiple(of:2) ? 22.75 : 22.25,previous:(i+1)%8) == (i+1)%8)
            }
            #expect(hit(25.1,previous:i) == (i+1)%8)
            #expect(WheelPreferences.sector(x:2,y:1,previous:i) == nil)
            #expect(WheelPreferences.sector(x:200,y:200,previous:i) == nil)
        }
    }

    @Test func previewIgnoresDestinationAndKeepsFullResolution() async throws {
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at:dir) }
        let image = dir.appendingPathComponent("sample.png")
        let c = try #require(CGContext(data:nil,width:1250,height:800,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        var work = WheelWork(job:.shrink,files:[image])
        let original = work.previewInput
        try work.encoded(try #require(c.makeImage()),as:"PNG").write(to:image)
        work.keep.toggle()
        work.destination = "下载"
        #expect(work.previewInput == original)
        work.quality = 0.76
        #expect(work.previewInput != original)
        let queue = WheelPreviewQueue()
        let quick = try await queue.render(work,quick:true)
        let accurate = try await queue.render(work,quick:false)
        #expect(quick.1.width <= 480)
        #expect(accurate.1.width == 1250)
        #expect(try FileManager.default.contentsOfDirectory(atPath:dir.path).count == 1)
    }

    @Test func dockerMappingsPreserveAddressesAndHealth() throws {
        let raw = String(repeating:"a",count:64)+"\tcache\tredis\trunning\t127.0.0.1:16379->6379/tcp, [::1]:9637->6379/tcp, 53/udp, 0.0.0.0:8100-8102->80-82/tcp\tUp 3 days (healthy)"
        let item = try #require(DevReader.containers(raw).first)
        #expect(item.port == 16379)
        #expect(item.address == "127.0.0.1:16379")
        #expect(item.statusText == "3 天 · 健康")
        #expect(item.ports.count == 6)
        #expect(item.ports[1].endpoint == "[::1]:9637")
        #expect(item.ports[2].local == nil)
        #expect(item.ports.last?.target == "82")
        #expect(item.ports.last?.local == 8102)
    }

    @Test @MainActor func maskHeadersAndLogExport() {
        let lines = ["Authorization: Basic DEMO_VALUE","Cookie: a=1; b=DEMO_VALUE","Set-Cookie: token=DEMO_VALUE; HttpOnly",
                     "Authorization: Bearer DEMO_VALUE",#"{"password":"test DEMO_VALUE"}"#,"api-key=DEMO_VALUE",
                     "redis://user:DEMO_VALUE@localhost"]
        let item = DevService(id:"sample",name:"sample",source:"test",port:0,running:false)
        for (i,line) in lines.enumerated() {
            let hidden = DevLog.masked(line)
            #expect(!hidden.contains("DEMO_VALUE"))
            let row = DevLog(id:i,time:"—",level:"INFO",text:line)
            #expect(!ServiceLogs(item:item).content([row]).contains("DEMO_VALUE"))
        }
        #expect(DevLog.masked("started in 2s") == "started in 2s")
    }

    @Test func markersInGapsAndDerivedIndex() {
        let a = TranscriptLine(time:0,end:3,text:"第一句",speaker:"甲")
        let b = TranscriptLine(time:60,end:65,text:"明天安排评审",speaker:"乙")
        let note = VoiceNote(title:"会议",duration:70,lines:[a,b],marks:[42,60,61])
        let index = VoiceIndex(note)
        #expect(note.current(3) == nil)
        #expect(note.current(42) == nil)
        #expect(note.current(60) == b)
        #expect(index.marked == [b.id])
        #expect(index.summary == [b])
        #expect(index.todos == [b])
        #expect(index.speakers.count == 2)
        #expect(index.highlights.count == 3)
        #expect(index.highlights.allSatisfy { $0.end >= $0.time })
        #expect(!note.export(index.highlights,"srt").contains("第一句"))
    }

    @Test @MainActor func liveWaveKeepsTwelveSecondsAtAllWidths() {
        let meter = AudioMeter()
        for i in 1...300 { meter.add(i == 225 ? 1 : 0,at:Double(i)*0.08) }
        for count in [87,123,150,240] {
            let bars = AudioMeter.bars(peaks:meter.peaks,times:meter.times,now:24,count:count)
            #expect(bars.count == count)
            #expect(abs((bars.firstIndex(of:1) ?? -100) - count/2) <= 1)
        }
        meter.reset()
        #expect(meter.times.isEmpty && meter.peaks.isEmpty && meter.time == 0)
    }

    @Test func islandRecordingReversalAndHeight() {
        let screen = CGRect(x:0,y:0,width:1512,height:982)
        for safe in [0,32] {
            let geometry = IslandGeometry(frame:screen,safeTop:CGFloat(safe),left:CGRect(x:0,y:950,width:660,height:32),right:CGRect(x:852,y:950,width:660,height:32))
            let small = IslandPose(size:geometry.rect(expanded:false,available:screen.size,recording:true).size,open:0)
            for count in [0,1,3,10] {
                let full = IslandPose(size:geometry.rect(expanded:true,available:screen.size,count:count,recording:true).size,open:1)
                if count >= 3 { #expect(full.size.height == geometry.height+414) }
                for (from,to) in [(small,full),(full,small)] {
                    for i in 1...99 {
                        let mid = from.towards(to,progress:Double(i)/100)
                        #expect(mid.towards(from,progress:0) == mid)
                        #expect(mid.towards(from,progress:1) == from)
                        #expect(mid.opacity(recording:true) >= mid.opacity)
                    }
                }
            }
        }
    }
}

extension FridayNewToolsTests {
    @Test func logTailUpdatesPartialLinesAndFollowsRotation() async throws {
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at:dir) }
        let log = dir.appendingPathComponent("sample.log")
        let tail = DevLogTail()
        try Data("start\nWARN partial".utf8).write(to:log)
        try await tail.readFile(log,mask:true)
        let first = await tail.lines
        #expect(first.count == 2)
        let file = try FileHandle(forWritingTo:log)
        try file.seekToEnd()
        try file.write(contentsOf:Data(" message\nERROR password=SYNTHETIC\n".utf8))
        try file.close()
        try await tail.readFile(log,mask:true)
        try await tail.readFile(log,mask:true)
        let rows = await tail.lines
        #expect(rows.count == 3)
        #expect(rows.first == first.first)
        #expect(rows[1].text == "WARN partial message")
        #expect(rows.last?.level == "ERROR")
        #expect(rows.last?.text.contains("SYNTHETIC") == false)
        try Data("new\n".utf8).write(to:log,options:.atomic)
        try await tail.readFile(log,mask:true)
        let rotated = await tail.lines
        #expect(rotated.map(\.text) == ["new"])
    }

    @Test func logTimestampCursorDoesNotDuplicateHistory() async {
        let tail = DevLogTail()
        let first = "2026-12-31T23:59:59.123456789Z example"
        let next = "2027-01-01T00:00:01.123456789Z new"
        await tail.append(first,mask:true,timestamps:true)
        await tail.append(first+"\n"+next,mask:true,timestamps:true)
        let rows = await tail.lines
        #expect(rows.map(\.text) == ["example","new"])
    }
}
