import AppKit
import HaloUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarDictationCopyTests {
    @Test
    func routerConfirmsAnAcceptedDictationWrite() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let id = try await fixture.store.insertDictation(
            rawText: "Original words", cleanedText: "Shown words", bundleID: nil, createdAt: LibraryFixtures.now)
        let board = NSPasteboard(name: .init("halo-calendar-copy-\(UUID())"))
        defer { board.releaseGlobally() }
        let library = LibraryWindowModel(
            store: fixture.store, defaults: LibraryTestStore.defaults(), pasteboard: board)
        var announced: [String] = []
        library.announce = { announced.append($0) }
        await library.storeOpened()
        let rowID = LibraryWindowState.rowID(.dictation, id)
        library.state.selection = [rowID]
        let router = CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), pasteboard: board, library: library)

        let accepted = await router.perform(.copyDictation(id))
        #expect(accepted)
        #expect(board.string(forType: .string) == "Shown words")
        #expect(library.state.copied == [rowID])
        #expect(announced == ["Copied"])
        #expect(library.state.selection == [rowID])
        await fixture.store.close()
    }

    @Test(arguments: [false, true])
    func missingOrDeletedDictationDoesNotReportACopy(deleted: Bool) async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let id: String
        if deleted {
            id = try await fixture.store.insertDictation(
                rawText: "Deleted words", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
            try await fixture.store.deleteDictation(id: id)
        } else {
            id = "missing"
        }
        let board = NSPasteboard(name: .init("halo-calendar-copy-stale-\(UUID())"))
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("Private sentinel", forType: .string))
        let library = LibraryWindowModel(
            store: fixture.store, defaults: LibraryTestStore.defaults(), pasteboard: board)
        var announced: [String] = []
        library.announce = { announced.append($0) }
        let router = CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), pasteboard: board, library: library)

        #expect(await !router.perform(.copyDictation(id)))
        #expect(board.string(forType: .string) == "Private sentinel")
        #expect(library.state.copied.isEmpty && announced.isEmpty)
        await fixture.store.close()
    }

}
