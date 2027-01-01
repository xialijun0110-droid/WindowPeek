import AppKit

/// 拼接和缩略图只在后台串行生成。暂停、回预览和继续时保留同一份已对齐像素。
actor SnipLongBuffer {
    private let stitcher = SnipStitcher()
    private let thumbnailSize = CGSize(width: 420, height: 930)

    func append(_ image: CGImage, refresh: Bool = false) throws -> (SnipStitcher.Change, CGSize, CGImage?) {
        try Task.checkCancellation()
        let change = stitcher.append(image)
        let thumbnail = change == .appended || refresh ? stitcher.preview(maxSize: thumbnailSize) : nil
        return (change, stitcher.pixelSize, thumbnail)
    }

    func snapshot() -> (CGImage?, CGImage?) {
        (stitcher.result(), stitcher.preview(maxSize: thumbnailSize))
    }
}

@MainActor
final class SnipLongCapture {
    typealias State = SnipLongUI.State
    private let screen: NSScreen
    private let rect: CGRect
    private let openFrames: () async throws -> SnipFrameFeed
    private let onEnd: (String?) -> Void
    private let onSave: (CGImage, @escaping (Bool) -> Void) -> Void
    private let buffer = SnipLongBuffer()
    private lazy var ui = SnipLongUI(screen: screen, rect: rect) { [weak self] in self?.perform($0) }
    private var task: Task<Void, Never>?
    private var firstFrameTimeout: Task<Void, Never>?
    private var pendingMismatch: Task<Void, Never>?
    private var state = State.starting
    private var size = CGSize.zero
    private var result: CGImage?
    private var atLimit = false
    private var copying = false
    private var closed = false

    init(screen: NSScreen, rect: CGRect, openFrames: @escaping () async throws -> SnipFrameFeed,
         onSave: @escaping (CGImage, @escaping (Bool) -> Void) -> Void, onEnd: @escaping (String?) -> Void) {
        self.screen = screen
        self.rect = rect
        self.openFrames = openFrames
        self.onSave = onSave
        self.onEnd = onEnd
    }

    func start() {
        guard !closed, !atLimit else { return }
        task?.cancel()
        result = nil
        ui.showCapture()
        update(.starting)
        firstFrameTimeout?.cancel()
        firstFrameTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self, self.state == .starting else { return }
            self.task?.cancel()
            self.interrupted()
        }
        task = Task(priority: .userInitiated) { [weak self, openFrames, buffer] in
            do {
                let feed = try await openFrames()
                defer { feed.stop() }
                try Task.checkCancellation()
                for try await image in feed.frames {
                    let (change, size, preview) = try await buffer.append(image, refresh: self?.state == .starting)
                    try Task.checkCancellation()
                    guard let self else { return }
                    self.size = size
                    switch change {
                    case .appended: self.update(.capturing, preview)
                    case .unchanged:
                        self.clearMismatch()
                        if self.state != .capturing { self.update(.capturing, preview) }
                    case .unmatched:
                        self.mismatch(preview)
                    case .limit:
                        if size == .zero { self.onEnd("选区过大，请缩小后重试") }
                        else {
                            self.atLimit = true
                            self.update(.limit)
                        }
                        return
                    }
                }
                if !Task.isCancelled { self?.interrupted() }
            } catch {
                if !Task.isCancelled { self?.interrupted() }
            }
        }
    }

    private func interrupted() {
        if size == .zero { onEnd("无法采集选区，请检查录屏权限或重新框选") }
        else { update(.paused) }
    }

    // 页面刚开始滚动时，悬停效果和动画可能造成一两帧错位，避免提示和侧栏反复跳动。
    private func mismatch(_ thumbnail: CGImage?) {
        guard state != .unmatched, pendingMismatch == nil else { return }
        pendingMismatch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            if !Task.isCancelled { self?.update(.unmatched, thumbnail) }
        }
    }

    private func clearMismatch() {
        pendingMismatch?.cancel()
        pendingMismatch = nil
    }

    private func update(_ next: State, _ thumbnail: CGImage? = nil) {
        clearMismatch()
        if next != .starting { firstFrameTimeout?.cancel() }
        state = next
        ui.update(state: next, preview: thumbnail, pixelSize: size)
    }

    func close() {
        closed = true
        clearMismatch()
        firstFrameTimeout?.cancel()
        task?.cancel()
        task = nil
        ui.close()
        result = nil
    }

    func perform(_ action: SnipLongUI.Action) {
        guard !closed, !copying || action == .cancel else { return }
        switch action {
        case .cancel: onEnd(nil)
        case .pause:
            guard state == .capturing || state == .unmatched else { return }
            task?.cancel()
            update(.paused)
        case .resume:
            if state == .paused { start() }
        case .realign:
            // 重新采当前画面，与最后成功的接缝比较，不能把错位的画面当成新起点。
            if state == .unmatched { start() }
        case .continueScrolling:
            if result != nil { start() }
        case .finish:
            guard state != .processing, size != .zero else { return }
            task?.cancel()
            update(.processing)
            task = Task(priority: .userInitiated) { [weak self, buffer] in
                let (image, preview) = await buffer.snapshot()
                guard let self, !Task.isCancelled else { return }
                guard let image else { self.onEnd("无法生成长图，请缩小选区后重试"); return }
                self.result = image
                self.size = CGSize(width: image.width, height: image.height)
                self.update(.processing, preview)
                self.ui.onEdit = { [weak self] edited in self?.result = edited }
                self.ui.showResult(image)
            }
        case .transfer:
            guard let result else { return }
            onEnd(nil)
            TransferStation.shared.add(image: result)
        case .save:
            guard let result else { return }
            ui.hideResultForSave()
            onSave(result) { [weak self] success in
                guard let self, !self.closed else { return }
                if success { self.onEnd(nil) }
                else { self.ui.showResult(result) }
            }
        case .copy:
            guard let result else { return }
            copying = true
            ui.setCopying(true)
            task = Task(priority: .userInitiated) { [weak self] in
                let data = await Task.detached(priority: .userInitiated) { SnipController.pngData(result) }.value
                guard let self, !Task.isCancelled else { return }
                self.copying = false
                self.ui.setCopying(false)
                guard let data else { NSSound.beep(); return }
                let board = NSPasteboard.general
                board.clearContents()
                if board.setData(data, forType: .png) { self.onEnd(nil) }
                else { NSSound.beep() }
            }
        }
    }
}
