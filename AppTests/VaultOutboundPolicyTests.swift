import Darwin
import Foundation
import HaloData
import Synchronization
import Testing

@testable import Halo

/// Task 5.2 under O7: Vault ships no outbound action at all, so this suite proves the absence. The
/// policy-dependent clauses (Offline at startup, live cancellation with no replay, and an explicit allowed click)
/// stay held until a shared Offline policy owner exists; see tasks.md 5.2 and design.md, Lead decisions 2026-12-21.
@Suite @MainActor struct VaultOutboundPolicyTests {
    /// Records every request the URL loading system is asked about, without answering any of them.
    final class RequestRecorder: URLProtocol {
        static let seen = Mutex<[String]>([])

        override class func canInit(with request: URLRequest) -> Bool {
            seen.withLock { $0.append(request.url?.absoluteString ?? "unknown") }
            return false
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {}
        override func stopLoading() {}
    }

    /// Both Apple Notes routes are work the owner does in another app. Halo explains them and names no address, so
    /// there is nothing for a shared Offline policy to block and nothing to click by accident.
    @Test func appleNotesHelpStaysLocalTextWithNoAddress() throws {
        let copy = VaultAppleNotesHelp.title + "\n" + VaultAppleNotesHelp.body
        #expect(VaultAppleNotesHelp.body.contains("File › Export as Markdown"))
        #expect(VaultAppleNotesHelp.body.contains("Importer plugin in Obsidian"))
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let found = detector.matches(in: copy, range: NSRange(location: 0, length: (copy as NSString).length))
        #expect(found.isEmpty)
        for fragment in ["http", "://", "www.", "mailto:", "obsidian://", "apps.apple.com"] {
            #expect(!copy.lowercased().contains(fragment))
        }
    }

    /// Reviewing a picked folder, committing the reviewed batch and writing both exports are entirely local. With a
    /// recorder installed in the URL loading system, none of them asks it about a single request.
    @Test func reviewImportAndBothExportsMakeNoNetworkRequest() async throws {
        let base = try Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let picked = base.appending(path: "Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: false)
        try Data("See [[Other]] and https://example.com/remote.png\n".utf8)
            .write(to: picked.appending(path: "Trip.md"))
        try Data("![remote](https://example.com/a.png)\n".utf8).write(to: picked.appending(path: "Other.md"))
        let library = base.appending(path: "Library", directoryHint: .isDirectory)
        let destination = base.appending(path: "Destination", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let store = LocalStore(root: library, keys: MemoryKeyStore())
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())

        RequestRecorder.seen.withLock { $0.removeAll() }
        URLProtocol.registerClass(RequestRecorder.self)
        defer { URLProtocol.unregisterClass(RequestRecorder.self) }

        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())
        let review = try #require(coordinator.prepare(picked: picked, protecting: [library, destination]))
        await review.value
        #expect(coordinator.phase == .review)
        let applied = try #require(coordinator.start(trustingText: false, verifyRecovery: { true }))
        await applied.value
        #expect(coordinator.phase == .completed)
        #expect(try await store.vaultImportTitleKeys() == ["trip", "other"])

        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let vault = try await VaultExchange.export(
            .obsidian(includeHistory: false), from: store, into: destination, protecting: [library], at: time,
            waitForWork: {}, waitForHistory: {})
        let bundle = try await VaultExchange.export(
            .everything, from: store, into: destination, protecting: [library], at: time,
            waitForWork: {}, waitForHistory: {})
        #expect(FileManager.default.fileExists(atPath: bundle.appending(path: "export.json").path))

        // The remote image in the exported body is written as the owner wrote it, and never fetched.
        let notes = try FileManager.default.contentsOfDirectory(at: vault, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
            .map { try String(decoding: Data(contentsOf: $0), as: UTF8.self) }
        #expect(notes.contains { $0.contains("https://example.com/a.png") })
        #expect(RequestRecorder.seen.withLock { $0 }.isEmpty)
        await store.close()
    }

    private static func scratchDirectory() throws -> URL {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let root = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "halo-vault-outbound-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
}
