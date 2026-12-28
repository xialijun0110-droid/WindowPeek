import AppKit
import ScreenCaptureKit

struct WindowEntry {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    let frame: CGRect
    let onScreen: Bool

    var name: String { title.isEmpty ? appName : title }

    func matches(_ query: String) -> Bool {
        let text = appName + " " + title
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            text.localizedStandardContains($0)
        }
    }
}

enum WindowList {
    // 系统按窗口的前后关系返回。在最前面的窗口之后，优先列出最近置前的窗口。
    static func read(offscreen: Bool, excluded: Set<String>) async throws -> [WindowEntry] {
        let options: CGWindowListOption = offscreen ? [.excludeDesktopElements] : [.excludeDesktopElements, .optionOnScreenOnly]
        guard let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            throw CocoaError(.fileReadUnknown)
        }
        var visible: [WindowEntry] = []
        var hidden: [WindowEntry] = []
        var apps: [pid_t: NSRunningApplication] = [:]
        var ignored = Set([ProcessInfo.processInfo.processIdentifier])
        for row in rows {
            try Task.checkCancellation()
            guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, !ignored.contains(pid),
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  row[kCGWindowLayer as String] as? Int == 0,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 80, rect.height >= 48 else { continue }
            guard let app = apps[pid] ?? NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy != .prohibited,
                  !excluded.contains(app.bundleIdentifier ?? "") else {
                ignored.insert(pid)
                continue
            }
            apps[pid] = app
            let name = app.localizedName ?? row[kCGWindowOwnerName as String] as? String ?? ""
            let title = row[kCGWindowName as String] as? String ?? ""
            let shown = row[kCGWindowIsOnscreen as String] as? Bool ?? false
            // 保留没有标题的正常窗口（例如新建文档），排除后台工具的透明辅助层。
            guard !name.isEmpty, app.activationPolicy == .regular || !title.isEmpty else { continue }
            let item = WindowEntry(id: id, pid: pid, appName: name, title: title, frame: rect, onScreen: shown)
            if shown { visible.append(item) }
            else if offscreen { hidden.append(item) }
        }
        return visible + hidden
    }

    // 限制并发，避免窗口较多时瞬间启动大量截图。取消后不再提交下一张。
    static func thumbnails(_ entries: [WindowEntry], width: Int, concurrency: Int = 4,
                           deliver: @escaping @MainActor (WindowEntry, CGImage) async -> Void) async throws {
        guard !entries.isEmpty else { return }
        try Task.checkCancellation()
        let content = try await SCShareableContent.excludingDesktopWindows(
            true, onScreenWindowsOnly: entries.allSatisfy { $0.onScreen }
        )
        try Task.checkCancellation()
        let windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var pending = entries.compactMap { item -> SCWindow? in
            guard let window = windows[item.id], window.owningApplication?.processID == item.pid else { return nil }
            return window
        }.makeIterator()
        await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
            for _ in 0..<concurrency {
                guard let window = pending.next() else { break }
                group.addTask { await snapshot(window, width) }
            }
            for await (id, image) in group {
                guard !Task.isCancelled else { group.cancelAll(); break }
                if let image, let entry = byID[id] { await deliver(entry, image) }
                guard !Task.isCancelled else { group.cancelAll(); break }
                if let window = pending.next() { group.addTask { await snapshot(window, width) } }
            }
        }
    }

    private static func snapshot(_ window: SCWindow, _ width: Int) async -> (CGWindowID, CGImage?) {
        let size = window.frame.size
        guard !Task.isCancelled, size.width > 0, size.height > 0 else { return (window.windowID, nil) }
        let scale = min(CGFloat(width) / size.width, CGFloat(width) * 0.68 / size.height, 2)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((size.width * scale).rounded()))
        config.height = max(1, Int((size.height * scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.capturesAudio = false
        let filter = SCContentFilter(desktopIndependentWindow: window)
        // 受保护或已关闭的窗口可能不能截图，此时界面保留真实的图标和标题。
        let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (window.windowID, image)
    }
}

struct Grid {
    let columns: Int
    let count: Int
    let cell: CGSize
    let canvas: CGSize
    let viewport: CGSize

    init(count: Int, screen: CGSize, preferredWidth: Double, fixedColumns: Int) {
        self.count = count
        let available = max(180, screen.width - 78)
        let height = max(100, screen.height - 158)
        var width = min(available, preferredWidth)
        let maxColumns = max(1, Int(available / 150))
        let n = max(1, count)
        // 窗口较多时先缩小卡片，超过可读的下限后启用滚动。
        var cols = max(1, min(n, fixedColumns > 0 ? min(fixedColumns, maxColumns) : Int(ceil(available / width))))
        if fixedColumns == 0 {
            while cols < min(maxColumns, n) {
                let visibleHeight = CGFloat((n + cols - 1) / cols) * (min(width, available / CGFloat(cols)) * 0.60 + 40)
                guard visibleHeight > height else { break }
                cols += 1
            }
        }
        columns = cols
        width = floor(min(width, available / CGFloat(cols)))
        cell = CGSize(width: width, height: round(width * 0.60) + 40)
        let total = CGFloat((n + cols - 1) / cols) * cell.height
        canvas = CGSize(width: max(min(536, available), width * CGFloat(cols)) + 24,
                        height: total + 12)
        viewport = CGSize(width: canvas.width, height: min(canvas.height, height + 12))
    }

    func frame(_ index: Int) -> CGRect {
        let row = index / columns
        let inRow = min(columns, count - row * columns)
        let left = (canvas.width - CGFloat(inRow) * cell.width) / 2
        return CGRect(x: left + CGFloat(index % columns) * cell.width,
                      y: 6 + CGFloat(row) * cell.height, width: cell.width, height: cell.height)
    }

    // 不改变窗口顺序，只让反向切换时的最后一项和滚动区域内的卡片优先拿到预览。
    func previewOrder(selected: Int, visible: CGRect) -> [Int] {
        guard (0..<count).contains(selected) else { return [] }
        var first = [selected]
        var remaining: [Int] = []
        for index in 0..<count where index != selected {
            if frame(index).intersects(visible) { first.append(index) }
            else { remaining.append(index) }
        }
        return first + remaining
    }

    static func wrapped(_ offset: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (offset % count + count) % count
    }

    func move(from index: Int, horizontal: Int = 0, vertical: Int = 0) -> Int {
        guard count > 0 else { return 0 }
        if vertical == 0 { return Self.wrapped(index + horizontal, count: count) }
        let rows = (count + columns - 1) / columns
        let row = (index / columns + vertical + rows) % rows
        let range = (row * columns)..<min(count, (row + 1) * columns)
        let x = frame(index).midX
        return range.min { abs(frame($0).midX - x) < abs(frame($1).midX - x) } ?? index
    }
}
