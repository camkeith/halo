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

    @Test func rejectedWriteHasNoCopyFeedback() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let id = try await fixture.store.insertDictation(
            rawText: "Shown words", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
        let board = NSPasteboard(name: .init("halo-calendar-copy-refusal-\(UUID())"))
        defer { board.releaseGlobally() }
        let refusingPasteboard = DictationsModelTests.RefusingPasteboard()
        let library = LibraryWindowModel(
            store: fixture.store, defaults: LibraryTestStore.defaults(), pasteboard: refusingPasteboard)
        var announced: [String] = []
        library.announce = { announced.append($0) }
        let router = CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), pasteboard: board, library: library)
        #expect(await !router.perform(.copyDictation(id)))
        #expect(refusingPasteboard.attemptedText == ["Shown words"] && board.string(forType: .string) == nil)
        #expect(library.state.copied.isEmpty && announced.isEmpty)
        await fixture.store.close()
    }

    @Test func batchFeedbackIncludesOnlyResolvedNonemptyDictations() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let first = try await fixture.store.insertDictation(
            rawText: "First words", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
        let empty = try await fixture.store.insertDictation(
            rawText: "", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
        let second = try await fixture.store.insertDictation(
            rawText: "Second words", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
        let board = NSPasteboard(name: .init("halo-calendar-copy-batch-\(UUID())"))
        defer { board.releaseGlobally() }
        let library = LibraryWindowModel(
            store: fixture.store, defaults: LibraryTestStore.defaults(), pasteboard: board)
        var announced: [String] = []
        library.announce = { announced.append($0) }
        #expect(await library.copyDictations([second, "missing", empty, first]))
        #expect(board.string(forType: .string) == "Second words\n\nFirst words")
        #expect(library.state.copied == Set([second, first].map { LibraryWindowState.rowID(.dictation, $0) }))
        #expect(announced == ["Copied 2 dictations"])
        #expect(await !library.copyDictations([empty]))
        #expect(board.string(forType: .string) == "Second words\n\nFirst words")
        await fixture.store.close()
        #expect(await !library.copyDictations([first]))
        #expect(await !library.copyDictations([]))
    }

    @Test func unavailableStoreCannotReportCopySuccess() async {
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        #expect(await !library.copyDictations(["missing"]))
        #expect(library.state.copied.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func copyUsesTheAuthoritativeShownText(corrected: Bool, aiEditUndone: Bool) async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let id = try await fixture.store.insertDictation(
            rawText: "Raw words", cleanedText: "Cleaned words", bundleID: nil, createdAt: LibraryFixtures.now)
        if corrected { try await fixture.store.setCorrectedText(id: id, text: "  Corrected words\n") }
        try await fixture.store.setAIEditUndone(id: id, aiEditUndone)
        let record = try #require(try await fixture.store.dictation(id: id))
        let board = NSPasteboard(name: .init("halo-calendar-copy-shown-\(UUID())"))
        defer { board.releaseGlobally() }
        let library = LibraryWindowModel(
            store: fixture.store, defaults: LibraryTestStore.defaults(), pasteboard: board)
        var announced: [String] = []
        library.announce = { announced.append($0) }
        let router = CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), pasteboard: board, library: library)
        #expect(await router.perform(.copyDictation(id)))
        #expect(board.string(forType: .string) == record.shownText)
        #expect(
            board.string(forType: .string)
                == (corrected ? "  Corrected words\n" : aiEditUndone ? "Raw words" : "Cleaned words"))
        #expect(library.state.copied == [LibraryWindowState.rowID(.dictation, id)] && announced == ["Copied"])
        await fixture.store.close()
    }

    @Test(arguments: ["", " \t\r\n"]) func blankCorrectionHidesCopyUntilWordsReturn(blank: String) async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let words = String(repeating: " ", count: 200) + "Shown words"
        let id = try await fixture.store.insertDictation(
            rawText: "Raw words", cleanedText: words, bundleID: nil, createdAt: LibraryFixtures.now)
        let board = NSPasteboard(name: .init("halo-calendar-copy-empty-correction-\(UUID())"))
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("Private sentinel", forType: .string))
        let library = LibraryWindowModel(
            store: fixture.store, defaults: LibraryTestStore.defaults(), pasteboard: board)
        var announced: [String] = []
        library.announce = { announced.append($0) }
        let router = CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), pasteboard: board, library: library)
        let source = DictationCalendarSource(store: fixture.store, history: nil)
        let interval = DateInterval(start: LibraryFixtures.now, duration: 60)
        func actions(expectedPreview: String) async throws -> [CalendarAction] {
            let item = try #require(try await source.items(in: interval).first)
            #expect(item.id == id && item.state == .ready && item.title == expectedPreview)
            return CalendarEventActions.items(forDictation: item, router: router).map(\.action)
        }
        let available: [CalendarAction] = [.openDictation(id), .copyDictation(id)]
        let prefix = String(words.prefix(200))
        #expect(try await actions(expectedPreview: prefix) == available)
        try await fixture.store.setCorrectedText(id: id, text: blank)
        #expect(try await actions(expectedPreview: "") == [.openDictation(id)])
        #expect(await !router.perform(.copyDictation(id)))
        #expect(
            board.string(forType: .string) == "Private sentinel" && library.state.copied.isEmpty && announced.isEmpty)
        try await fixture.store.setCorrectedText(id: id, text: nil)
        #expect(try await actions(expectedPreview: prefix) == available)
        #expect(await router.perform(.copyDictation(id)))
        #expect(board.string(forType: .string) == words && announced == ["Copied"])
        await fixture.store.close()
    }

}
