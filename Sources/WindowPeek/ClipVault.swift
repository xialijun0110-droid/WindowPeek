import CryptoKit
import Foundation
import Security

struct ClipEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var date: Date
    let sourceName: String
    let sourceBundle: String?
    let content: ClipContent
    var favorite: Bool
}

enum ClipContent: Codable, Equatable, Sendable {
    case text(String, rtf: Data?, html: Data?)
    case image(Data)
    case files([URL])

    var cost: Int {
        switch self {
        case let .text(value, rtf, html): value.utf8.count + (rtf?.count ?? 0) + (html?.count ?? 0)
        case let .image(data): data.count
        case let .files(urls): urls.reduce(0) { $0 + $1.absoluteString.utf8.count }
        }
    }
}

// 只在剪贴板历史的串行后台队列使用。首次 load 前不会创建目录或访问钥匙串。
final class ClipVault {
    private struct Reference: Codable {
        let token: UUID
        let date: Date
        let favorite: Bool
    }

    private enum Failure: Error {
        case invalidArchive, unavailable, capacity, changed
    }

    static let maxCount = 200
    static let maxBytes = 48 * 1024 * 1024
    private static let indexLimit = 1024 * 1024

    // 二进制 plist 中混合文字可能按 UTF-16 存储，另外为来源信息和容器留出空间。
    private static func recordLimit(_ cost: Int) -> Int { cost * 2 + 64 * 1024 }
    private let directory: URL
    private let provideKey: (_ create: Bool) throws -> SymmetricKey
    private var key: SymmetricKey?
    private var index: Data?
    private var previous = [UUID: (token: UUID, item: ClipEntry)]()

    init() {
        let identifier = Bundle.main.bundleIdentifier ?? "io.github.xialijun0110-droid.WindowPeek"
        directory = URL.applicationSupportDirectory.appending(path: identifier + "/Clipboard-v1")
        provideKey = { try Self.keychainKey(service: identifier + ".Clipboard", create: $0) }
    }

    init(directory: URL, key: SymmetricKey) {
        self.directory = directory
        provideKey = { _ in key }
    }

    private static func keychainKey(service: String, create: Bool) throws -> SymmetricKey {
        // 本地签名没有 Apple Team ID，使用 Mac 登录钥匙串，不启用 iCloud 同步。
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "history-v1",
            kSecReturnData as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        // 历史已存在时，即使找不到旧密钥也绝不替换。
        guard status == errSecItemNotFound, create else { throw Failure.unavailable }
        let key = SymmetricKey(size: .bits256)
        query.removeValue(forKey: kSecReturnData as String)
        query[kSecAttrLabel as String] = "\(AppBrand.name)剪贴板历史"
        query[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
        return key
    }

    private func read(_ name: String, limit: Int) throws -> Data {
        let url = directory.appendingPathComponent(name)
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= limit else { throw Failure.invalidArchive }
        return try Data(contentsOf: url)
    }

    private func open<T: Decodable>(_ data: Data, as type: T.Type, name: String, key: SymmetricKey) throws -> T {
        let box = try AES.GCM.SealedBox(combined: data)
        let clear = try AES.GCM.open(box, using: key, authenticating: Data(name.utf8))
        return try PropertyListDecoder().decode(type, from: clear)
    }

    @discardableResult
    private func seal<T: Encodable>(_ value: T, name: String, key: SymmetricKey, limit: Int) throws -> Data {
        let data = try PropertyListEncoder().encode(value)
        let box = try AES.GCM.seal(data, using: key, authenticating: Data(name.utf8))
        guard let bytes = box.combined else { throw Failure.unavailable }
        guard bytes.count <= limit else { throw Failure.capacity }
        try bytes.write(to: directory.appendingPathComponent(name), options: .atomic)
        return bytes
    }

    // 防止另一个应用副本同时清理尚未加入索引的内容。
    private func withLock<T>(_ body: () throws -> T) throws -> T {
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.unavailable }
        return try body()
    }

    func close() {
        previous.removeAll()
        key = nil
        index = nil
    }

    func load() throws -> [ClipEntry] {
        close()
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return try withLock {
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try folder.setResourceValues(flags)
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            let fresh = !names.contains("index")
            guard !fresh || !names.contains(where: { $0.hasSuffix(".clip") }) else { throw Failure.invalidArchive }
            let secret = try provideKey(fresh)
            let bytes = fresh ? try seal([Reference](), name: "index", key: secret, limit: Self.indexLimit)
                              : try read("index", limit: Self.indexLimit)
            let refs = try open(bytes, as: [Reference].self, name: "index", key: secret)
            guard refs.count <= Self.maxCount else { throw Failure.capacity }
            var remaining = Self.maxBytes
            var items = [UUID: (token: UUID, item: ClipEntry)]()
            let entries = try refs.map { ref in
                let name = ref.token.uuidString + ".clip"
                let data = try read(name, limit: Self.recordLimit(remaining))
                var entry = try open(data, as: ClipEntry.self, name: name, key: secret)
                remaining -= entry.content.cost
                guard remaining >= 0, items[entry.id] == nil else { throw Failure.invalidArchive }
                entry.date = ref.date
                entry.favorite = ref.favorite
                items[entry.id] = (ref.token, entry)
                return entry
            }
            previous = items
            key = secret
            index = bytes
            return entries
        }
    }

    func save(_ entries: [ClipEntry]) throws {
        guard let key, let index else { throw Failure.unavailable }
        guard entries.count <= Self.maxCount, Set(entries.map(\.id)).count == entries.count,
              entries.reduce(0, { $0 + $1.content.cost }) <= Self.maxBytes else { throw Failure.capacity }
        try withLock {
            guard try read("index", limit: Self.indexLimit) == index else { throw Failure.changed }
            do {
                try commit(entries, key: key)
            } catch {
                // 磁盘满等情况中途失败，仅在旧索引仍有效时回收未提交的加密文件。
                if try read("index", limit: Self.indexLimit) == index { try removeOrphans() }
                throw error
            }
            try removeOrphans()
        }
    }

    private func commit(_ entries: [ClipEntry], key: SymmetricKey) throws {
        // 收藏、排序和时间变动只重写小索引，不重新加密整份图片历史。
        var next = [UUID: (token: UUID, item: ClipEntry)]()
        let refs = try entries.map { item in
            let token: UUID
            if let old = previous[item.id], old.item.content == item.content,
               old.item.sourceName == item.sourceName, old.item.sourceBundle == item.sourceBundle {
                token = old.token
            } else {
                token = UUID()
                try seal(item, name: token.uuidString + ".clip", key: key, limit: Self.recordLimit(item.content.cost))
            }
            next[item.id] = (token, item)
            return Reference(token: token, date: item.date, favorite: item.favorite)
        }
        // 先写新内容，再原子替换索引。只有完整提交后才清理旧内容。
        index = try seal(refs, name: "index", key: key, limit: Self.indexLimit)
        previous = next
    }

    private func removeOrphans() throws {
        let keep = Set(previous.values.map(\.token))
        let manager = FileManager.default
        for name in try manager.contentsOfDirectory(atPath: directory.path) where name.hasSuffix(".clip") {
            guard let token = UUID(uuidString: String(name.dropLast(5))), !keep.contains(token) else { continue }
            let file = directory.appendingPathComponent(name)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            try manager.removeItem(at: file)
        }
    }
}
