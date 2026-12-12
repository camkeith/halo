import AppKit
import HaloUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarDictationCopyTests {
    @Test(arguments: [false, true])
    func routerConfirmsOnlyAnAcceptedDictationWrite(acceptsWrite: Bool) async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let id = try await fixture.store.insertDictation(
            rawText: "Original words", cleanedText: "Shown words", bundleID: nil, createdAt: LibraryFixtures.now)
        let board = NSPasteboard(name: .init("halo-calendar-copy-\(UUID())"))
        defer { board.releaseGlobally() }
        let writer = ControlledPasteboard(board: board, acceptsWrite: acceptsWrite)
        let library = LibraryWindowModel(
            store: fixture.store, defaults: LibraryTestStore.defaults(), pasteboard: writer)
        var announced: [String] = []
        library.announce = { announced.append($0) }
        await library.storeOpened()
        let rowID = LibraryWindowState.rowID(.dictation, id)
        library.state.selection = [rowID]
        let router = CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), pasteboard: board, library: library)

        let accepted = await router.perform(.copyDictation(id))
        #expect(accepted == acceptsWrite)
        #expect(writer.writes == 1)
        #expect(board.string(forType: .string) == (acceptsWrite ? "Shown words" : nil))
        #expect(library.state.copied == (acceptsWrite ? [rowID] : []))
        #expect(announced == (acceptsWrite ? ["Copied"] : []))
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
        let writer = ControlledPasteboard(board: board, acceptsWrite: true)
        let library = LibraryWindowModel(
            store: fixture.store, defaults: LibraryTestStore.defaults(), pasteboard: writer)
        var announced: [String] = []
        library.announce = { announced.append($0) }
        let router = CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), pasteboard: board, library: library)

        #expect(await !router.perform(.copyDictation(id)))
        #expect(writer.writes == 0 && board.string(forType: .string) == "Private sentinel")
        #expect(library.state.copied.isEmpty && announced.isEmpty)
        await fixture.store.close()
    }

    private final class ControlledPasteboard: NSPasteboard {
        let board: NSPasteboard
        let acceptsWrite: Bool
        private(set) var writes = 0

        init(board: NSPasteboard, acceptsWrite: Bool) {
            self.board = board
            self.acceptsWrite = acceptsWrite
            super.init()
        }

        override func clearContents() -> Int { board.clearContents() }

        override func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
            writes += 1
            return acceptsWrite && board.setString(string, forType: type)
        }
    }
}
