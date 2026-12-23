import AppKit
import Darwin
import Foundation
import HaloCore
import HaloData
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// Task 5.1's surfaces: the Sources section, the export previews and the first-Home gate, over synthetic state.
/// The awake-Mac pass and the rendered PNGs stay with task 5.3; nothing here is inferred from an image.
@Suite(.serialized) @MainActor struct VaultSurfaceTests {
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

    /// O3 and O6: the Export Everything preview names what the bundle keeps before the owner picks a folder, and both
    /// previews carry the same warning about copies Halo cannot recall.
    @Test func exportPreviewsNameTheirPlaintextScope() {
        let bundle = VaultExportPanel.confirmation(for: .jsonl)
        #expect(bundle.alert.messageText == "Export Everything")
        #expect(bundle.history == nil && bundle.alert.accessoryView == nil)
        for scope in [
            "Canvas and Base files keep their exact bytes in inert files", "original names",
            "the dictation text you see, including corrections", "stay in Halo",
        ] {
            #expect(bundle.alert.informativeText.contains(scope))
        }
        let vault = VaultExportPanel.confirmation(for: .markdown)
        #expect(vault.alert.messageText == "Export as Obsidian Vault")
        #expect(vault.alert.informativeText.contains("plaintext Markdown notes and supported attachments"))
        for alert in [bundle.alert, vault.alert] {
            #expect(alert.informativeText.contains("An interruption can leave hidden copies"))
            #expect(alert.informativeText.contains("Spotlight, backups, and sync services"))
            #expect(alert.buttons.map(\.title) == ["Choose Destination…", "Cancel"])
            #expect(alert.buttons.last?.keyEquivalent == "\u{1b}")
        }
        #expect(VaultExportSelection.obsidian(includeHistory: false).folderName == "Halo Notes")
        #expect(VaultExportSelection.everything.folderName == "Halo Export")
    }

    /// O3 and O5: the Obsidian export offers Git history, as 0.0.2 did. The checkbox starts clear, and the preview names
    /// the earlier text that history can expose. Export Everything has no such choice.
    @Test func obsidianExportOffersGitHistoryAndStartsClear() throws {
        let vault = VaultExportPanel.confirmation(for: .markdown)
        let checkbox = try #require(vault.history)
        #expect(vault.alert.accessoryView === checkbox)
        #expect(checkbox.title == "Include history as a git repository")
        #expect(checkbox.isEnabled && checkbox.state == .off)
        #expect(
            vault.alert.informativeText.contains(
                "Including Git history can also expose earlier text that is still retained in Halo."))
        #expect(VaultExportPanel.confirmation(for: .jsonl).history == nil)
    }

    @Test func anExportSaysHowManyLinksItLeft() {
        #expect(VaultExportPanel.completionText(folder: "Halo Notes", linksLeft: 0) == "Your files are in Halo Notes.")
        #expect(
            VaultExportPanel.completionText(folder: "Halo Notes", linksLeft: 1)
                == "Your files are in Halo Notes. 1 link to an exported note or attachment was left as written.")
        #expect(
            VaultExportPanel.completionText(folder: "Halo Notes", linksLeft: 2)
                == "Your files are in Halo Notes. 2 links to exported notes or attachments were left as written.")
    }

    /// The recovery sheet stays out of screen captures. Only the snapshot fixture, an empty form over a store that was
    /// never opened, shows a shareable one, and it puts the flag back when it closes.
    @Test func onlyTheLockedFixtureShowsAShareableRecoverySheet() async throws {
        #expect(!VaultRecovery.allowsSnapshotCapture)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer { window.close() }
        let finish = try await LibraryFixtures.openLockedVault(in: window)
        #expect(window.attachedSheet?.title == "Enter Recovery Key")
        #expect(window.attachedSheet?.contentView?.frame.size == NSSize(width: 520, height: 280))
        #expect(window.attachedSheet?.sharingType == .readOnly)
        finish()
        try await waitUntil { window.attachedSheet == nil }
        #expect(!VaultRecovery.allowsSnapshotCapture)
    }

    /// The whole way of a person before the first note, by keyboard: the sheet opens on the key, refuses a wrong one,
    /// takes the right one and closes, and the library writes notes.
    @Test func theRecoverySheetTakesTheKeyAndLetsNotesBeWritten() async throws {
        let fixture = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let store = LocalStore(root: fixture.library, keys: MemoryKeyStore(), requiresNotesRecovery: true)
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.createNote(title: "Before", body: "", at: Date())
        }
        let key = try #require(try await store.pendingVaultRecoveryKey())
        let recovery = VaultRecovery(store: store)
        let verified = Task { await recovery.verify(in: window, locked: false) }
        try await waitUntil { window.attachedSheet?.isKeyWindow == true }
        let sheet = try #require(window.attachedSheet)
        let content = try #require(sheet.contentView)
        #expect(content.frame.size == NSSize(width: 520, height: 280), "the form can be seen")
        func field() -> NSSecureTextField? {
            ((sheet.firstResponder as? NSTextView)?.delegate as? NSSecureTextField)
        }
        // Posted, as a keyboard's are: Return reaches a default button from a field only on this way.
        func pressReturn() { NSApp.postEvent(Key.returnKey.event(in: sheet), atStart: false) }
        // "I Saved It", once the key is there: before that, and with an empty field, Return does nothing.
        try await waitUntil {
            if field() == nil { pressReturn() }
            try await Task.sleep(for: .milliseconds(150))
            return field() != nil
        }

        for typed in ["WRONG-KEY", key] {
            try await waitUntil { field()?.stringValue == "" }
            for character in typed { sheet.sendEvent(Key.character(String(character)).event(in: sheet)) }
            try await waitUntil { field()?.stringValue == typed }
            // Verify Key turns on a frame after the first character; nobody presses Return sooner.
            try await Task.sleep(for: .milliseconds(300))
            pressReturn()
            // A wrong key empties the field and leaves the sheet open.
            if typed != key { try await waitUntil { field()?.stringValue == "" && window.attachedSheet === sheet } }
        }
        try await waitUntil { window.attachedSheet == nil }
        if let open = window.attachedSheet { window.endSheet(open, returnCode: .cancel) }
        #expect(await verified.value)
        #expect(try await store.vaultRecoveryStatus() == .confirmed)
        _ = try await store.createNote(title: "After", body: "", at: Date())
        await store.close()
    }

    /// New Folder's own sheet can still be leaving when Halo asks for the key. The key's sheet waits for it; it used to
    /// give up, and the folder was never made.
    @Test func theRecoverySheetWaitsForTheSheetThatLeaves() async throws {
        let fixture = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let store = LocalStore(root: fixture.library, keys: MemoryKeyStore(), requiresNotesRecovery: true)
        try await store.open()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let leaving = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled], backing: .buffered,
            defer: false)
        leaving.isReleasedWhenClosed = false
        Task { _ = await window.beginSheet(leaving) }
        try await waitUntil { window.attachedSheet === leaving }
        let recovery = VaultRecovery(store: store)
        let verified = Task { await recovery.verify(in: window, locked: false) }
        try await Task.sleep(for: .milliseconds(150))
        window.endSheet(leaving)
        try await waitUntil { window.attachedSheet?.title == "Verify Recovery Key" }
        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
        let answer = await verified.value
        #expect(!answer)
        await store.close()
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

    /// The buttons of the first Home offer open what they name. The question still counted as the window's sheet while its
    /// answer ran, so these two opened nothing, and the offer never comes back.
    @Test(arguments: ["Import Markdown Notes…", "Bring in Apple Notes…"])
    func homesOfferOpensWhatItNames(title: String) async throws {
        let fixture = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let store = LocalStore(root: fixture.library, keys: MemoryKeyStore(), requiresNotesRecovery: true)
        let app = AppDelegate(networkDefaults: LibraryTestStore.defaults())
        app.configureLibrary(
            service: NoReplies(), tier: .essentials, defaults: LibraryTestStore.defaults(), makeStore: { store })
        await app.openStore()
        let home = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        home.representedObject = LibrarySection.home.rawValue
        app.showLibrarySection(home)
        let window = try #require(app.mainWindowController?.window)
        window.setFrameAutosaveName("")
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }
        try await waitUntil {
            if window.attachedSheet == nil, !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
            return window.attachedSheet != nil
        }
        let offer = try #require(window.attachedSheet)
        try #require(Self.buttons(in: offer.contentView).first { $0.title == title }).performClick(nil)
        try await waitUntil { window.attachedSheet.map { $0 !== offer } == true }
        let next = try #require(window.attachedSheet)
        #expect(next.frame.width >= 200 && next.frame.height >= 100, "\(next.frame)")
        #expect((next is NSOpenPanel) == (title == "Import Markdown Notes…"))
        if let panel = next as? NSOpenPanel { panel.cancel(nil) } else { window.endSheet(next, returnCode: .cancel) }
        try await waitUntil { window.attachedSheet == nil }
    }

    /// D5 and O1: the first Home offer can be skipped and does not come back, and the next Notes write asks for the
    /// recovery key instead. Declining writes nothing; once the key is confirmed the same write goes through.
    @Test func skippingTheFirstHomeOfferLeavesTheNextNotesWriteToAsk() async throws {
        let fixture = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let store = LocalStore(root: fixture.library, keys: MemoryKeyStore(), requiresNotesRecovery: true)
        let app = AppDelegate(networkDefaults: LibraryTestStore.defaults())
        app.configureLibrary(
            service: NoReplies(), tier: .essentials, defaults: LibraryTestStore.defaults(), makeStore: { store })
        await app.openStore()
        let home = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        home.representedObject = LibrarySection.home.rawValue
        app.showLibrarySection(home)
        let window = try #require(app.mainWindowController?.window)
        window.setFrameAutosaveName("")
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }

        // The offer waits for the key window, which another suite's window may take in between.
        try await waitUntil {
            if window.attachedSheet == nil, !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
            return window.attachedSheet != nil
        }
        let offer = try #require(window.attachedSheet)
        let titles = Self.buttons(in: offer.contentView).map(\.title)
        for title in ["Verify Recovery Key…", "Import Markdown Notes…", "Bring in Apple Notes…", "Not Now"] {
            #expect(titles.contains(title))
        }
        try #require(Self.buttons(in: offer.contentView).first { $0.title == "Not Now" }).performClick(nil)
        try await waitUntil { window.attachedSheet == nil }
        let dictations = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        dictations.representedObject = LibrarySection.dictations.rawValue
        app.showLibrarySection(dictations)
        try await Task.sleep(for: .milliseconds(100))
        app.showLibrarySection(home)
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.attachedSheet == nil)

        let notes = try #require(app.notesCoordinator)
        let refused = Task { try await notes.newNote(folderID: nil) }
        try await waitUntil { window.attachedSheet != nil }
        let recovery = try #require(window.attachedSheet)
        #expect(recovery.title == "Verify Recovery Key")
        #expect(recovery.contentView?.frame.size == NSSize(width: 520, height: 280), "the form can be seen")
        #expect(recovery.sharingType == .none)
        window.endSheet(recovery, returnCode: .cancel)
        await #expect(throws: StoreError.recoveryRequired) { try await refused.value }
        #expect(try await store.libraryRows(.note).isEmpty)

        let key = try #require(try await store.pendingVaultRecoveryKey())
        try await store.confirmVaultRecovery(key: key)
        let written = try await notes.newNote(folderID: nil)
        #expect(window.attachedSheet == nil)
        #expect(try await store.libraryRows(.note).map(\.id) == [written])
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

    private static func buttons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
    }

    /// No Ask model: the app under test never asks for a reply.
    private actor NoReplies: AskStreamingService {
        func streamAsk(
            _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
        ) async throws -> LLMResult {
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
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
