import Foundation
import CoreServices

// 仅监听已启用来源。文件变动合并后交给同一个读取任务，暂停时连同监听器一起释放。
final class SessionWatch {
    private final class Signals {
        let stream: AsyncStream<Set<String>>
        let continuation: AsyncStream<Set<String>>.Continuation
        init() {
            (stream, continuation) = AsyncStream.makeStream(of: Set<String>.self, bufferingPolicy: .bufferingNewest(4))
        }
    }
    private let signals = Signals()
    var updates: AsyncStream<Set<String>> { signals.stream }
    private var watch: FSEventStreamRef?
    private var fallback: Task<Void,Never>?

    init(sources: Set<AgentSource>, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let paths = sources.map { home.appendingPathComponent($0.directory).path }
        let continuation = signals.continuation
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(signals).toOpaque(),
            retain: { pointer in
                _ = Unmanaged<Signals>.fromOpaque(pointer!).retain()
                return pointer
            }, release: { pointer in
                Unmanaged<Signals>.fromOpaque(pointer!).release()
            }, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents |
                           kFSEventStreamCreateFlagWatchRoot)
        if !paths.isEmpty, let handle = FSEventStreamCreate(nil, { _, info, count, raw, flags, _ in
            guard let info else { return }
            let sink = Unmanaged<Signals>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<NSArray>.fromOpaque(raw).takeUnretainedValue()
            var dirty = Set<String>()
            for i in 0..<count {
                if flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 {
                    dirty.insert("*")
                }
                if let path = paths[i] as? String, path.hasSuffix(".jsonl") { dirty.insert(path) }
            }
            if !dirty.isEmpty { sink.continuation.yield(dirty) }
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.20, flags) {
            FSEventStreamSetDispatchQueue(handle, DispatchQueue.global(qos: .utility))
            if FSEventStreamStart(handle) { watch = handle }
            else {
                FSEventStreamInvalidate(handle)
                FSEventStreamRelease(handle)
            }
        }
        // 兜底处理缺少权限、系统合并事件、新建目录及事件丢失。
        let interval = watch == nil ? 2 : 5
        fallback = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                continuation.yield([])
            }
        }
        continuation.yield([])
    }

    deinit {
        fallback?.cancel()
        if let watch {
            FSEventStreamStop(watch)
            FSEventStreamInvalidate(watch)
            FSEventStreamRelease(watch)
        }
        signals.continuation.finish()
    }
}
