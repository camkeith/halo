import Darwin
import Foundation
import HaloData
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// Task 5.2 under O7: Vault ships no outbound action at all, so this suite proves the absence. The
/// policy-dependent clauses (Offline at startup, live cancellation with no replay, and an explicit allowed click)
/// come with the change that adds an action, which consults the shared Offline policy (`ModelEgressPolicy`) at its
/// call site; see tasks.md 5.2 and design.md, Lead decisions 2026-12-21.
@Suite @MainActor struct VaultOutboundPolicyTests {
    /// Records every request the shared URL session is asked about, without answering any of them. A session with its
    /// own configuration never consults it: `noVaultOutbound` in the lint guards keeps those out of App/Vault.
    final class RequestRecorder: URLProtocol, @unchecked Sendable {
        static let seen = Mutex<[String]>([])

        override class func canInit(with request: URLRequest) -> Bool {
            seen.withLock { $0.append(request.url?.absoluteString ?? "unknown") }
            return false
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {}
        override func stopLoading() {}

        static func seen(containing fragment: String) -> Bool {
            seen.withLock { $0.contains { $0.contains(fragment) } }
        }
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

    /// Reviewing a picked folder, committing the reviewed batch and writing both exports are entirely local: none of
    /// them asks for the remote addresses the notes contain. The probe shows the recorder is listening.
    @Test func reviewImportAndBothExportsMakeNoNetworkRequest() async throws {
        let base = try Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let host = "vault-\(UUID().uuidString.lowercased()).example.com"
        let picked = base.appending(path: "Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: false)
        let trip = "See [[Other]], https://\(host)/page and [site](https://\(host)/site)\n"
        try Data(trip.utf8).write(to: picked.appending(path: "Trip.md"))
        try Data("![remote](https://\(host)/a.png)\n".utf8).write(to: picked.appending(path: "Other.md"))
        let library = base.appending(path: "Library", directoryHint: .isDirectory)
        let destination = base.appending(path: "Destination", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let store = LocalStore(root: library, keys: MemoryKeyStore(), requiresNotesRecovery: true)
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        let key = try #require(try await store.pendingVaultRecoveryKey())
        try await store.confirmVaultRecovery(key: key)

        URLProtocol.registerClass(RequestRecorder.self)
        defer { URLProtocol.unregisterClass(RequestRecorder.self) }
        let probe = try #require(URL(string: "halo-probe://\(host)-probe"))
        await #expect(throws: (any Error).self) { try await URLSession.shared.data(from: probe) }
        #expect(RequestRecorder.seen(containing: "halo-probe://\(host)-probe"))

        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())
        let review = try #require(coordinator.prepare(picked: picked, protecting: [library, destination]))
        await review.value
        #expect(coordinator.phase == .review)
        let applied = coordinator.start(trustingText: false, verifyRecovery: { true })
        await (try #require(applied)).value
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
        #expect(notes.contains { $0.contains("https://\(host)/a.png") })
        #expect(!RequestRecorder.seen(containing: "https://\(host)"))
        await store.close()
    }

    /// An imported note renders through an opener that does nothing: its remote image, its web, mail and other links
    /// reach no handler, and Offline reads as on. The same text in a note the owner wrote is the control.
    @Test func anImportedNoteRendersWithEveryRemoteActionInert() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        var dispatched: [URL] = []
        var routes = LinkOpener.inert
        routes.openInBrowser = { dispatched.append($0) }
        routes.openInMail = { dispatched.append($0) }
        routes.openOutside = { dispatched.append($0) }
        routes.confirm = { _, _ in true }
        routes.loadImage = {
            dispatched.append($0)
            return nil
        }
        let live = NoteViewContext.live(coordinator: rig.coordinator, settings: rig.settings)
        let context = NoteViewContext(
            coordinator: rig.coordinator, readingStyle: live.readingStyle, paste: live.paste, links: routes)

        let image = try #require(URL(string: "https://remote.example.com/a.png"))
        let addresses = ["https://remote.example.com/", "mailto:cameron@example.com", "ftp://remote.example.com/a"]
        let links = try addresses.map { try #require(URL(string: $0)) }
        let body = "![remote](\(image)) [site](\(links[0])) [mail](\(links[1])) [files](\(links[2]))\n"
        try await rig.store.beginVaultImport(sourceID: "remote", at: rig.instant)
        try await rig.store.importVaultNote(
            VaultImportNote(
                sourceID: "remote", entryID: "entry", noteID: "imported", title: "Imported", body: body, folders: [],
                clipping: false, occurrences: []), at: rig.instant)
        let own = try await rig.store.createNote(title: "Own", body: body, at: rig.instant)

        let cases: [(id: String, expected: [URL])] = [("imported", []), (own, links + [image])]
        for (id, expected) in cases {
            let host = context.makeHost(noteID: id)
            await host.load()
            #expect(host.isLoaded)
            host.showReading()
            try await waitUntil { host.editor.documentView === host.editor.readingView }
            // Rendering alone asks for nothing, in either note.
            #expect(dispatched.isEmpty)

            let opener = host.editor.renderer.actions.links
            #expect(opener.isOffline() == expected.isEmpty)
            for link in links { await LinkPolicy(opener: opener).open(link)?.value }
            _ = await opener.loadImage(image)
            #expect(dispatched == expected)
            dispatched.removeAll()
        }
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
