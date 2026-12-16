import Foundation
import HaloData
import HaloNotes
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct VaultImportedLinkRoutingTests {
    @Test func reviewedLinksUseExactIDAndBlockFallbackAndExternalDispatch() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let context = NoteViewContext.live(coordinator: rig.coordinator, settings: rig.settings)
        var external: [URL] = []
        var opened: [String] = []
        var routes = LinkOpener.inert
        routes.openInBrowser = { external.append($0) }
        let testing = NoteViewContext(
            coordinator: rig.coordinator, readingStyle: context.readingStyle, paste: context.paste, links: routes)
        testing.openNote = { opened.append($0) }

        let time = rig.instant
        let body = "[[Alias#Heading]] [[Missing]] https://example.com"
        let targetRange = try #require(HaloMarkdown.parse(body).links.first?.targetRange)
        try await rig.store.beginVaultImport(sourceID: "review", at: time)
        try await rig.store.importVaultNote(
            VaultImportNote(
                sourceID: "review", entryID: "target", noteID: "exact", title: "Renamed target", body: "# Heading",
                folders: [], clipping: false, occurrences: []), at: time)
        try await rig.store.importVaultNote(
            VaultImportNote(
                sourceID: "review", entryID: "source", noteID: "source", title: "Imported", body: body, folders: [],
                clipping: false, occurrences: [.init(targetRange: targetRange, targetNoteID: "exact")]), at: time)
        let unrelated = try await rig.store.createNote(title: "Alias", at: time)
        let host = testing.makeHost(noteID: "source")
        await host.load()
        #expect(host.isLoaded)
        let links = HaloMarkdown.parse(body).links
        try #require(links.count == 3)

        await host.follow(links[0])?.value
        #expect(opened == ["exact"])
        #expect(testing.takeAnchor(for: "exact") == .heading("Heading"))
        #expect(testing.takeAnchor(for: unrelated) == nil)
        await host.follow(links[1])?.value
        await host.follow(links[2])?.value
        #expect(opened == ["exact"])
        #expect(external.isEmpty)
        #expect(try await rig.store.noteID(forTitleKey: "missing") == nil)

        _ = try await rig.store.commitNote(
            id: "source", title: "Imported", body: "Moved " + body, author: .owner, at: time.addingTimeInterval(1))
        await host.follow(links[0])?.value
        #expect(opened == ["exact"])
        host.showReading()
        try await waitUntil { host.editor.documentView === host.editor.readingView }
        #expect(host.editor.renderer.actions.links.isOffline())
    }
}
