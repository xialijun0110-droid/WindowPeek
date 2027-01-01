import AppKit
import Testing
@testable import WindowPeek

struct FridayToolsTests {
    @Test func listeningPortsDoNotIncludeConnectionsOrDuplicates() {
        let input = "p44\ncnode\nPTCP\nn*:5173\nPTCP\nn[::1]:5173\nPUDP\nn*:5353\nPUDP\nn*:4123->127.0.0.1:333\n"
        let ports = PortReader.parse(input) { _ in 200 }
        #expect(ports.map(\.key) == ["TCP/5173","UDP/5353"])
        #expect(ports.first?.url?.absoluteString == "http://localhost:5173")
        #expect(ports.last?.url == nil)
        let fav = LocalPort.favorites(ports,names:["TCP/5173":"开发","TCP/9999":"备用"])
        #expect(fav.count == 2)
        #expect(fav.last?.online == false)
        #expect(fav.last?.url == nil)
        #expect(!PortReader.canStop(LocalPort(number:1234,transport:"TCP",address:"*",pid:getpid(),start:1,command:"node")))
    }

    @Test func transferKeepsOnlyUniqueLocalReferences() {
        let a = URL(fileURLWithPath:"/tmp/a.txt").standardizedFileURL
        let b = URL(fileURLWithPath:"/tmp/b.txt").standardizedFileURL
        #expect(TransferFiles.adding([b,a,b,URL(string:"https://example.com")!],to:[a]) == [a,b])
    }

    @Test func cleanupOnlyRemovesGeneratedImagesInStation() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Transfer")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let original = root.appendingPathComponent("原件.png")
        let retained = folder.appendingPathComponent("用户文件.png")
        let link = folder.appendingPathComponent(UUID().uuidString + ".png")
        let created = folder.appendingPathComponent(UUID().uuidString + ".png")
        for file in [original,retained,created] { try Data([1,2,3]).write(to:file) }
        try fm.createSymbolicLink(at:link,withDestinationURL:original)
        let (size, empty) = try TransferFiles.clean(before:.distantPast,folder:folder)
        #expect(size == 3 && empty.isEmpty)
        let (_,removed) = try TransferFiles.clean(before:.distantFuture,folder:folder)
        #expect(removed.count == 1)
        #expect(!fm.fileExists(atPath:created.path))
        for file in [original,retained,link] { #expect(try Data(contentsOf:file) == Data([1,2,3])) }
    }

    @Test func splitExportKeepsRemainderAndAvoidsOverwriting() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:folder) }
        let image = try #require(LongRender.context(100,265)?.makeImage())
        for _ in 0..<2 { #expect(try LongRender.export(image,folder:folder,height:100) == 3) }
        let groups = try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
        #expect(groups.count == 2)
        for group in groups {
            let files = try fm.contentsOfDirectory(at:group,includingPropertiesForKeys:nil).sorted { $0.path < $1.path }
            let heights = try files.compactMap { NSBitmapImageRep(data:try Data(contentsOf:$0))?.pixelsHigh }
            #expect(heights == [100,100,65])
        }
    }

    @Test @MainActor func staleFormCannotReopenOrOverwriteAfterSavingOrCancelling() throws {
        let suite = "FridayWorkspaceTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = WorkspaceStore(defaults:defaults)
        let item = SpaceWindow(bundle:"sample",name:"测试",title:"",window:1,pid:1,rect:ReviewEngine.bounds)
        let sample = SavedSpace(name:"临时",display:1,windows:[item])
        store.draft = sample
        let binding = store.formBinding(for:sample)
        store.draft = nil
        #expect(binding.name.wrappedValue == "临时")
        binding.name.wrappedValue = "延迟写入"
        #expect(store.draft == nil && store.list.isEmpty)
        let other = SavedSpace(name:"第二个",display:1,windows:[item])
        store.draft = other
        binding.name.wrappedValue = "过期"
        #expect(store.draft?.name == "第二个")
        let next = store.formBinding(for:other)
        next.name.wrappedValue = "已保存"
        store.save(next.wrappedValue)
        next.name.wrappedValue = "过期"
        #expect(store.draft == nil)
        let reopened = WorkspaceStore(defaults:defaults)
        #expect(reopened.list.first?.name == "已保存")
        reopened.remove(other.id)
        #expect(WorkspaceStore(defaults:defaults).list.isEmpty)
    }

    @Test func overlapPreviewDoesNotChangeDesktopLayout() {
        let items = (1...21).map { SpaceWindow(bundle:"demo",name:"测试",title:"窗口",window:UInt32($0),pid:1,rect:ReviewEngine.bounds) }
        var space = SavedSpace(name:"重叠窗口",display:1,windows:items)
        #expect(space.coveredWindows == Set(items.dropFirst().map(\.id)))
        #expect(space.windows == items)
        space.arrange(0.6)
        #expect(space.coveredWindows.isEmpty)
        #expect(space.windows.map(\.id) == items.map(\.id))
    }

    @Test func reviewAvoidsOverlapAndKeepsOriginalSelectionWhenPossible() {
        for flag in [true,false] {
            for size in [CGSize(width:1120,height:740),CGSize(width:760,height:540),CGSize(width:1440,height:900)] {
                let screen = CGRect(origin:.zero,size:size)
                let anchor = flag ? CGRect(x:32,y:114,width:708,height:494) : CGRect(x:28,y:127,width:541,height:446)
                for box in [screen,anchor,CGRect(x:size.width-200,y:0,width:200,height:200)] {
                    let layout = ReviewLayout(size:size,anchor:box,redacting:flag)
                    #expect(!layout.preview.intersects(layout.panel))
                    #expect(screen.contains(layout.preview))
                    #expect(screen.contains(layout.panel))
                    if box == anchor && size.width >= 1120 { #expect(layout.preview == anchor) }
                }
            }
        }
    }

    @Test @MainActor func numberMarksCanBeErasedAndRestored() {
        var marker = SnipMark(.number,color:.systemRed,at:CGPoint(x:40,y:50))
        marker.text = "12"
        var history = SnipHistory()
        history.append(marker)
        #expect(history.marks.count == 1)
        #expect(marker.contains(CGPoint(x:42,y:55)))
        #expect(!marker.contains(CGPoint(x:120,y:50)))
        history.erase(at:marker.start); history.finishErasing()
        #expect(history.marks.isEmpty)
        history.undo()
        #expect(history.marks.first?.text == "12")
    }

    @Test func layoutScalesAndRoundTrips() throws {
        let screen = CGRect(x:-1440,y:35,width:1440,height:910)
        let items = (1...3).map { SpaceWindow(bundle:"demo",name:"测试",title:"标题",window:UInt32($0),pid:1,rect:.zero) }
        var space = SavedSpace(name:"布局",display:2,windows:items)
        space.arrange(0.6)
        #expect(space.windows[0].frame(in:screen) == CGRect(x:-1440,y:35,width:864,height:910))
        #expect(space.windows[2].frame(in:screen) == CGRect(x:-576,y:490,width:576,height:455))
        let data = try JSONEncoder().encode(space)
        #expect(try JSONDecoder().decode(SavedSpace.self,from:data).windows == space.windows)
        space.verticalSplit = 0.7
        space.arrange(0.6)
        #expect(space.windows[1].frame(in:screen).maxY == space.windows[2].frame(in:screen).minY)
        space.arrange(1.4)
        #expect(space.split == 0.8)
        #expect(SpaceWindow.relative(screen,in:screen) == CGRect(x:0,y:0,width:1,height:1))
    }

    @Test func reviewMapsRowsAndProtectsPersonalData() {
        let doc = SnipOCRDocument([
            .init("姓名",rect:CGRect(x:0.1,y:0.8,width:0.1,height:0.04)),
            .init("手机号",rect:CGRect(x:0.32,y:0.8,width:0.1,height:0.04)),
            .init("电子邮箱",rect:CGRect(x:0.65,y:0.8,width:0.2,height:0.04)),
            .init("林沐",rect:CGRect(x:0.1,y:0.7,width:0.1,height:0.04)),
            .init("138 0000 0000",rect:CGRect(x:0.32,y:0.7,width:0.2,height:0.04)),
            .init("user@example.org",rect:CGRect(x:0.65,y:0.7,width:0.28,height:0.04))
        ])
        let masks = ReviewEngine.detect(doc)
        #expect(masks.filter(\.enabled).count == 2)
        #expect(masks.contains { $0.category == "姓名" && !$0.enabled })
        #expect(masks.allSatisfy { $0.rect.minY > 0.2 && $0.rect.maxY < 0.4 })
        #expect(ReviewEngine.detect(doc,keyword:"林沐").count == 1)
        let grid = ReviewEngine.table(doc)
        #expect(grid.count == 2)
        #expect(grid.last?.count == 3)
        #expect(ReviewEngine.encoded(grid,.tsv).contains("林沐\t138 0000 0000\tuser@example.org"))
    }

    @Test func emailWithOCRSpaceIsMasked() {
        for address in ["name @example.org","name@ example.org","name＠example.org"] {
            let line = SnipOCRDocument.Line(address,rect:CGRect(x:0.3,y:0.4,width:0.4,height:0.03))
            let masks = ReviewEngine.detect(SnipOCRDocument([line]))
            #expect(masks.count == 1)
            #expect(masks.first?.enabled == true)
            #expect(masks.first?.rect.contains(ReviewEngine.flipped(line.rect)) == true)
        }
    }

    @Test func sparseRowsKeepTheirColumnAndExportOrder() {
        let lines = [["序号","姓名","备注"],["01","林","甲"],["02","",""],["","","乙"],["03","周","丙"],["04","",""]]
        var parts = [SnipOCRDocument.Line("标题",rect:CGRect(x:0.1,y:0.96,width:0.2,height:0.04))]
        parts.append(.init("跨列副标题",rect:CGRect(x:0.1,y:0.82,width:0.6,height:0.04)))
        for (r,row) in lines.enumerated() {
            for (c,value) in row.enumerated() where !value.isEmpty {
                parts.append(.init(value,rect:CGRect(x:0.1+CGFloat(c)*0.3,y:0.72-CGFloat(r)*0.1,width:0.1,height:0.04)))
            }
        }
        let grid = ReviewEngine.table(SnipOCRDocument(parts))
        #expect(grid.map { $0.map(\.value) } == lines)
        #expect(ReviewEngine.encoded(grid,.csv).contains("\"02\",\"\",\"\"\r\n\"\",\"\",\"乙\""))
        #expect(ReviewEngine.encoded(grid,.tsv).contains("\n02\t\t\n\t\t乙\n"))
        #expect(ReviewEngine.encoded(grid,.markdown).contains("| 02 |  |  |"))
    }

    @Test func exportsEscapeCellContent() {
        let cells = [[ReviewCell(value:"A|B"),ReviewCell(value:"=1+2"),ReviewCell(value:"\"a,b\"")]]
        #expect(ReviewEngine.encoded(cells,.csv) == "\"A|B\",\"'=1+2\",\"\"\"a,b\"\"\"")
        #expect(ReviewEngine.encoded(cells,.markdown).contains("A\\|B"))
        #expect(ReviewEngine.encoded(cells,.tsv).contains("\t'=1+2\t"))
    }

    @Test @MainActor func redactionIsOneUndoableOperation() throws {
        var history = SnipHistory()
        var mark = SnipMark(.mosaic,color:.black,at:.zero)
        mark.end = CGPoint(x:20,y:20); mark.redacted = true
        history.applyMasks([mark,mark])
        #expect(history.marks.count == 2)
        history.undo()
        #expect(history.marks.isEmpty)
        history.redo()
        #expect(history.marks.count == 2)
    }

    @Test func cuttingOnlyDropsSelectedPixels() throws {
        let ctx = try #require(LongRender.context(40,120))
        for (i,gray) in [0.0,0.5,1.0].enumerated() {
            ctx.setFillColor(CGColor(gray:gray,alpha:1))
            ctx.fill(CGRect(x:0,y:i*40,width:40,height:40))
        }
        let original = try #require(ctx.makeImage())
        let area = CGRect(x:0,y:1.0/3,width:1,height:1.0/3)
        let cut = try #require(LongRender.edit(original,tool:.cut,area:area,origin:.zero))
        #expect(cut.height == 80)
        let data = try #require(cut.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        #expect(bytes[0] == 255)
        #expect(bytes[cut.bytesPerRow*79] == 0)
        #expect(LongRender.edit(original,tool:.cut,area:ReviewEngine.bounds,origin:.zero) == nil)
        let cropped = try #require(LongRender.edit(original,tool:.crop,area:area,origin:.zero))
        #expect(cropped.height == 40)
        let mask = ScreenMask(category:"手动",rect:CGRect(x:0,y:0,width:1,height:0.2))
        let redacted = try #require(LongRender.redact(original,masks:[mask],white:false))
        let pixels = try #require(redacted.dataProvider?.data)
        #expect(CFDataGetBytePtr(pixels)[0] < 50)
    }
}
