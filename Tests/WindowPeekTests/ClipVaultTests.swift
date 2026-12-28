import CryptoKit
import Foundation
import Testing
@testable import WindowPeek

struct ClipVaultTests {
    private let key = SymmetricKey(size: .bits256)
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var vault: ClipVault { ClipVault(directory: folder, key: key) }

    private func item(_ content: ClipContent) -> ClipEntry {
        ClipEntry(id: UUID(), date: Date(), sourceName: "test-source-only", sourceBundle: nil,
                  content: content, favorite: false)
    }

    private func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

    @Test func historyPreservesFormatsButLeavesNoClearTextOnDisk() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = vault
        let url = URL(fileURLWithPath: "/tmp/fixture-only.txt")
        let records = [item(.text("测试", rtf: Data("RTF".utf8), html: Data("HTML".utf8))),
                       item(.image(Data("synthetic-image".utf8))), item(.files([url]))]
        #expect(records[0].content.cost == 13)
        #expect(records[1].content.cost == 15)
        #expect(records[2].content.cost == url.absoluteString.utf8.count)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try storage.load().isEmpty)
        try storage.save(records)
        #expect(try vault.load() == records)
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        for file in try files() {
            let bytes = try Data(contentsOf: file)
            for secret in ["test-source-only", "fixture-only.txt", "synthetic-image"] {
                #expect(bytes.range(of: Data(secret.utf8)) == nil)
            }
        }
    }

    @Test func favoriteAndOrderingOnlyRewriteTheIndexAndClearRemovesPayloads() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = vault
        _ = try storage.load()
        var picture = item(.image(Data(repeating: 5, count: 128 * 1024)))
        let note = item(.text("a", rtf: nil, html: nil))
        try storage.save([picture, note])
        let urls = try files().filter { $0.pathExtension == "clip" }
        let blobs = try urls.map { try Data(contentsOf: $0) }
        picture.favorite = true
        picture.date = picture.date.addingTimeInterval(90)
        try storage.save([note, picture])
        #expect(try vault.load() == [note, picture])
        #expect(try urls.map { try Data(contentsOf: $0) } == blobs)
        try storage.save([])
        #expect(try files().allSatisfy { $0.pathExtension != "clip" })
        #expect(try vault.load().isEmpty)
    }

    @Test func cannotReplaceRecordsAfterReadFailureOrExternalChanges() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = vault
        let stale = vault
        let record = item(.text("受保护的记录", rtf: nil, html: nil))
        #expect(throws: (any Error).self) { try first.save([]) }
        _ = try first.load()
        _ = try stale.load()
        try first.save([record])
        #expect(throws: (any Error).self) { try stale.save([]) }
        let other = ClipVault(directory: folder, key: SymmetricKey(size: .bits256))
        #expect(throws: (any Error).self) { try other.load() }
        #expect(throws: (any Error).self) { try other.save([]) }
        #expect(try vault.load() == [record])
        let file = try #require(try files().first { $0.pathExtension == "clip" })
        try Data().write(to: file)
        #expect(throws: (any Error).self) { try first.load() }
        #expect(throws: (any Error).self) { try first.save([]) }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func invalidSnapshotsLeaveTheLastValidHistoryIntact() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = vault
        _ = try storage.load()
        let note = item(.text("ok", rtf: nil, html: nil))
        try storage.save([note])
        #expect(throws: (any Error).self) { try storage.save([note, note]) }
        let data = Data(repeating: 7, count: 1024 * 1024)
        let large = (0..<49).map { _ in item(.image(data)) }
        #expect(throws: (any Error).self) { try storage.save(large) }
        storage.close()
        #expect(throws: (any Error).self) { try storage.save([]) }
        #expect(try storage.load() == [note])
    }

    @Test func interruptedWriteKeepsTheOldIndexAndRemovesUncommittedPayloads() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = vault
        _ = try storage.load()
        let old = item(.text("older", rtf: nil, html: nil))
        try storage.save([old])
        let original = try files()
        let bytes = try original.map { try Data(contentsOf: $0) }
        // 第一条已写入，第二条的来源超出单条元数据上限，触发回滚。
        let invalid = ClipEntry(id: UUID(), date: Date(), sourceName: String(repeating: "x", count: 70000),
                                sourceBundle: nil, content: .files([]), favorite: false)
        let new = item(.text("synthetic-transient", rtf: nil, html: nil))
        #expect(throws: (any Error).self) { try storage.save([new, invalid]) }
        #expect(try Set(files()) == Set(original))
        #expect(try original.map { try Data(contentsOf: $0) } == bytes)
        #expect(try vault.load() == [old])
        try storage.save([new])
        #expect(try vault.load() == [new])
    }
}
