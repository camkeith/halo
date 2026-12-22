import AppKit
import Darwin
import Foundation
import HaloData
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// Task 5.1's surfaces: the Sources section, the export previews and the first-Home gate, over synthetic state.
/// The awake-Mac pass and the rendered PNGs stay with task 5.3; nothing here is inferred from an image.
@Suite @MainActor struct VaultSurfaceTests {
    /// D9: Sources takes the nonprimary slot, so shipping it leaves every Command digit where it was.
    @Test func sourcesIsNonprimaryAndLeavesTheCommandDigitsAlone() {
        let shipping = LibrarySectionRegistry.shipping
        #expect(shipping.shipped.contains(.sources))
        #expect(LibrarySection.sources.group == .sources)
        #expect(shipping.primaryShortcutDigit(for: .sources) == nil)

        let without = LibrarySectionRegistry(shipped: shipping.shipped.subtracting([.sources]))
        let digits = (1...9).map { shipping.section(forDigit: $0) }
        #expect(digits == (1...9).map { without.section(forDigit: $0) })
        #expect(digits.compactMap { $0 }.allSatisfy { $0.group == .primary })
        #expect(shipping.visibleSections(in: .sources) == [.sources])
    }

    /// O3 and O6: the Export Everything preview names what the bundle keeps before the owner picks a folder, and
    /// the Obsidian preview warns that Git history can carry earlier text. History starts unchecked.
    @Test func exportPreviewsNameTheirPlaintextScope() {
        let bundle = VaultExportPanel.scopeText(for: .jsonl)
        #expect(bundle.contains("Canvas and Base files keep their exact bytes in inert files"))
        #expect(bundle.contains("original names"))
        #expect(bundle.contains("the dictation text you see, including corrections"))
        #expect(bundle.contains("stay in Halo"))
        let vault = VaultExportPanel.scopeText(for: .markdown)
        #expect(vault.contains("plaintext Markdown notes and supported attachments"))
        #expect(vault.contains("Git history can also expose earlier text"))
        #expect(VaultExportPanel.historyCheckboxTitle == "Include history as a git repository")
        #expect(!VaultExportSelection.obsidian(includeHistory: false).includesHistory)
        #expect(VaultExportSelection.obsidian(includeHistory: false).folderName == "Halo Notes")
        #expect(VaultExportSelection.everything.folderName == "Halo Export")
        for kind in [VaultExportKind.markdown, .jsonl] {
            // Every preview carries the same warning about copies Halo cannot recall.
            let notice = VaultExportPanel.noticeText(for: kind)
            #expect(notice.hasPrefix(VaultExportPanel.scopeText(for: kind)))
            #expect(notice.contains("An interruption can leave hidden copies"))
            #expect(notice.contains("Spotlight, backups, and sync services"))
        }
    }

    /// The recovery sheet stays out of screen captures. Only the Debug snapshot fixture opts its own sheet in, and
    /// it puts the flag back, so no shipping or test run can present a shareable recovery form.
    @Test func theRecoverySheetIsNotShareableByDefault() {
        #expect(!VaultRecovery.allowsSnapshotCapture)
    }

    /// Cancelling a review drops the whole batch, writes nothing, and leaves the section ready to import again.
    @Test func cancellingAReviewLeavesNoSourceAndCanStartAgain() async throws {
        let fixture = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let store = LocalStore(root: fixture.library, keys: MemoryKeyStore())
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())

        let review = try #require(coordinator.prepare(picked: fixture.picked, protecting: [fixture.library]))
        await review.value
        #expect(coordinator.phase == .review)
        coordinator.cancel()
        #expect(coordinator.phase == .idle)
        #expect(coordinator.preview == nil)
        #expect(coordinator.progress == .init(notes: 0, opaqueAssets: 0))
        #expect(try await store.vaultImportStatuses().isEmpty)
        #expect(try await store.vaultImportTitleKeys().isEmpty)
        #expect(coordinator.start(trustingText: false, verifyRecovery: { true }) == nil)

        let again = try #require(coordinator.prepare(picked: fixture.picked, protecting: [fixture.library]))
        await again.value
        #expect(coordinator.phase == .review)
        #expect(coordinator.preview?.notes == 1)
        #expect(coordinator.preview?.mayDuplicate == false)
        await store.close()
    }

    /// A library that cannot be read reports it and offers Try Again, with no folder access of its own.
    @Test func aLockedLibraryReportsSourcesUnavailable() async throws {
        let fixture = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let store = LocalStore(root: fixture.library, keys: MemoryKeyStore())
        try await store.open()
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())
        await coordinator.refreshSources()
        #expect(!coordinator.sourcesUnavailable)
        await store.close()
        await coordinator.refreshSources()
        #expect(coordinator.sourcesUnavailable)
        #expect(coordinator.sources.isEmpty)
    }

    /// Task 3.2 across a relaunch: committed members of an interrupted import survive, no folder access does, and
    /// the next fresh review warns that importing again can duplicate them.
    @Test func aFreshImportAfterRelaunchWarnsAboutDuplicates() async throws {
        let fixture = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let keys = MemoryKeyStore()
        let first = LocalStore(root: fixture.library, keys: keys)
        try await first.open()
        await first.setNoteIndexer(NoteIndexAdapter())
        try await first.beginVaultImport(sourceID: "interrupted", displayLabel: "Notes", at: Date())
        try await first.importVaultNote(
            VaultImportNote(
                sourceID: "interrupted", entryID: "entry", noteID: "committed", title: "Committed",
                body: "earlier", folders: [], clipping: false, occurrences: []), at: Date())
        await first.close()

        // The next launch sees the interrupted row and its committed count, and no live review.
        let store = LocalStore(root: fixture.library, keys: keys)
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())
        await coordinator.refreshSources()
        let source = try #require(coordinator.sources.first)
        #expect(!source.complete)
        #expect(source.noteCount == 1)
        #expect(coordinator.phase == .idle)

        let review = try #require(coordinator.prepare(picked: fixture.picked, protecting: [fixture.library]))
        await review.value
        #expect(coordinator.preview?.mayDuplicate == true)

        // A completed source is not a duplicate warning.
        try await store.finishVaultImport(sourceID: "interrupted")
        coordinator.cancel()
        let settled = try #require(coordinator.prepare(picked: fixture.picked, protecting: [fixture.library]))
        await settled.value
        #expect(coordinator.preview?.mayDuplicate == false)
        await store.close()
    }

    /// D9 and O7: the help is a labelled action. Rendering Sources never calls it, and nothing in the section
    /// launches an app or asks for a folder on its own.
    @Test func renderingSourcesLaunchesNothingAndLabelsItsHelp() async throws {
        let fixture = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let store = LocalStore(root: fixture.library, keys: MemoryKeyStore())
        try await store.open()
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())
        var picks = 0
        var helps = 0
        var forgets: [String] = []
        var verifications = 0
        let view = VaultSourcesView(
            coordinator: coordinator, pick: { picks += 1 }, appleNotesHelp: { helps += 1 },
            verifyRecovery: {
                verifications += 1
                return false
            }, forget: { forgets.append($0) })
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 620, height: 480)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        #expect(picks == 0)
        #expect(helps == 0)
        #expect(verifications == 0)
        #expect(forgets.isEmpty)
        #expect(VaultAppleNotesHelp.title == "Bring in Apple Notes")
        await store.close()
    }

    struct Scratch {
        let base: URL
        let picked: URL
        let library: URL
    }

    static func scratch(note: String = "Trip.md", body: String = "Trip notes\n") throws -> Scratch {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let base = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "halo-vault-surface-\(UUID().uuidString)", directoryHint: .isDirectory)
        let picked = base.appending(path: "Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: picked.appending(path: note))
        return Scratch(
            base: base, picked: picked, library: base.appending(path: "Library", directoryHint: .isDirectory))
    }
}
