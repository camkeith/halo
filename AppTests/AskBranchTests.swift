import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskBranchTests {
    @Test func moreBranchesThroughThatReplyAndWindowUndoTrashesOnlyTheCopy() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let scope = AskScope(shipped: [.dictations])
        let bytes = Data("Synthetic file".utf8)
        let blob = AskDraftAttachment(data: bytes, kind: "text")
        let card = AskAttachmentRef(blobHash: blob.hash, name: "Fixture.txt")
        let thread = AskThread.start(text: "Original question", attachments: [card], lookIn: scope, at: .now)
        let first = try #require(thread.selectedPath().first)
        let id = try await store.createConversation(firstVersion: first, attachments: [blob], at: .now)
        let second = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Later question", sentAt: .now, lookIn: scope, attachments: [])
        try await store.appendTurn(conversationID: id, parentVersionID: first.id, version: second, attachments: [])
        for (version, text) in [(first, "Original answer"), (second, "Later answer")] {
            let replyID = try await store.beginReply(versionID: version.id, at: .now)
            try await store.finishReply(
                id: replyID, state: .done, text: text, modelID: HardwareModelTiers.qwen4B, durationMs: 1,
                sources: [], at: .now)
        }
        let original = try #require(try await store.conversation(id: id))
        let directory = fixture.root.appendingPathComponent("Attachments", isDirectory: true)
        let originalFiles = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try #require(originalFiles.count == 1)

        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, id))
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials))
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)
        let undo = try #require(window.undoManager)

        func moreButtons() -> [NSButton] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.filter { $0.identifier?.rawValue == "More" }
                .sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        }
        try await waitUntil { moreButtons().count == 2 }
        let button = try #require(moreButtons().first)
        window.makeFirstResponder(button)
        let menuObserver = BranchMenuObserver()
        NotificationCenter.default.addObserver(
            menuObserver, selector: #selector(BranchMenuObserver.chooseBranch(_:)),
            name: NSMenu.didBeginTrackingNotification, object: nil)
        defer { NotificationCenter.default.removeObserver(menuObserver) }
        button.performClick(nil)
        try #require(menuObserver.choseBranch)

        try await waitUntil { library.state.path.last != .item(.chat, id) && undo.canUndo }
        guard case .item(.chat, let copyID)? = library.state.path.last else {
            Issue.record("The new chat did not open")
            return
        }
        let copy = try #require(try await store.conversation(id: copyID))
        #expect(copyID != id)
        #expect(copy.selectedPath().map(\.text) == [first.text])
        #expect(copy.selectedPath().map { $0.reply?.text } == ["Original answer"])
        #expect(copy.selectedPath().first?.attachments == [card])
        #expect(try await store.conversation(id: id) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == originalFiles)
        #expect(undo.undoActionName == "Branch into New Chat")

        undo.undo()
        try await waitUntil { library.state.trashRows.map(\.itemID) == [copyID] }
        #expect(!library.state.path.contains(.item(.chat, copyID)))
        #expect(try await store.trashRows().map(\.id) == [copyID])
        #expect(try await store.conversation(id: id) == original)
        #expect(try await store.blobData(hash: blob.hash) == bytes)
    }

    private func waitUntil(at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), sourceLocation: location)
    }

    private final class BranchMenuObserver: NSObject {
        var choseBranch = false

        @objc func chooseBranch(_ note: Notification) {
            guard let menu = note.object as? NSMenu,
                let index = menu.items.firstIndex(where: { $0.title == "Branch into New Chat" })
            else { return }
            choseBranch = true
            menu.performActionForItem(at: index)
            menu.cancelTracking()
        }
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Branching must not start a model")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}
