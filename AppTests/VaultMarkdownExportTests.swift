import Darwin
import Foundation
import HaloData
import Testing

@testable import Halo

@Suite struct VaultMarkdownExportTests {
    @Test func currentStagingKeepsExactAssetsAndEligiblePaths() async throws {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let root = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "halo-vault-markdown-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: library, keys: MemoryKeyStore())
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        let now = Date()
        _ = try await store.createFolder(name: "Work", parentID: nil, at: now)
        let folder = try #require(try await store.folders().first?.id)
        let target = try await store.createNote(title: "Plan", body: "# Day", folderID: folder, at: now)
        let source = try await store.createNote(title: "Today", at: now)
        let bytes = Data([0x00, 0xff, 0x0a, 0x0d])
        let name = try await store.addAttachment(
            noteID: source, name: "Map.png", contentType: "image/png", data: bytes, taint: .thirdParty, at: now)
        _ = try await store.commitNote(
            id: source, title: "Today", body: "See [[Plan#Day|the plan]] ![[\(name)|Map]].",
            author: .owner, at: now)
        let deleted = try await store.createNote(title: "Deleted", body: "hidden body", at: now)
        _ = try await store.trashNote(id: deleted, at: now)
        let parent = try VaultRoot(picked: root, protecting: [library])
        let stage = try parent.makeStaging()

        try await VaultObsidianExport.writeCurrent(from: store, into: stage.root) {}
        let stageURL = root.appending(path: stage.name)
        let body = try String(contentsOf: stageURL.appending(path: "Today.md"), encoding: .utf8)
        #expect(body.contains("halo-id: \(source)"))
        #expect(body.contains("[[Work/Plan#Day|the plan]]"))
        #expect(body.contains("![[Today/Map.png|Map]]"))
        let plan = try String(contentsOf: stageURL.appending(path: "Work/Plan.md"), encoding: .utf8)
        #expect(plan.contains("halo-id: \(target)"))
        #expect(try Data(contentsOf: stageURL.appending(path: "Today/Map.png")) == bytes)
        #expect(!FileManager.default.fileExists(atPath: stageURL.appending(path: "Deleted.md").path))
        await store.close()
    }
}
