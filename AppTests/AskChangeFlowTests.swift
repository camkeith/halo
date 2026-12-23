import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

/// The change cards under an answer and what their buttons do (add-agent-tools D14).
@Suite(.serialized) @MainActor struct AskChangeFlowTests {
    // MARK: Cards

    @Test func aCardSaysWhatChangedWithTheLiveTitle() {
        let created = AskViewInputs.changeCard(
            record(tool: .createNote, title: "Harbor plan", folder: "Harbor work", before: "", after: "Dock\r\nLights"),
            canOpen: true, isBusy: false, problem: nil)
        #expect(created.kind == .createdNote && created.sentence == "Created Harbor plan in Harbor work")
        #expect(created.state == .done && created.canOpen && created.canUndo)
        // A created note is all added; a carriage return is part of no line.
        #expect(created.difference.map(\.kind) == [.added, .added])
        let added = AskViewInputs.changeCard(
            record(tool: .addToNote, title: "", before: "One", after: "One\nTwo"), canOpen: true, isBusy: true,
            problem: "Couldn't undo. Try again.")
        #expect(added.sentence == "Added to Note" && added.isBusy && added.problem != nil)
        #expect(added.difference.map(\.kind) == [.unchanged, .added])
    }

    @Test func aPurgedOrUndoneNoteSaysSoAndCannotBeOpened() {
        let purged = AskViewInputs.changeCard(
            record(tool: .addToNote, title: nil, undo: .available), canOpen: true, isBusy: false, problem: nil)
        #expect(purged.sentence == "Added to a note that was deleted" && !purged.canOpen && purged.difference.isEmpty)
        let undone = AskViewInputs.changeCard(
            record(tool: .createNote, title: "Plan", undo: .undone, trashed: true), canOpen: true, isBusy: false,
            problem: nil)
        #expect(undone.state == .undone && !undone.canOpen && !undone.canUndo)
        let kept = AskViewInputs.changeCard(
            record(tool: .addToNote, title: "Plan", undo: .undone, edited: true), canOpen: true, isBusy: false,
            problem: nil)
        #expect(kept.state == .undoneKeptEdits && kept.canOpen)
        let working = AskViewInputs.changeCard(
            record(tool: .createNote, title: nil, state: .running, undo: nil), canOpen: false, isBusy: false,
            problem: nil)
        #expect(working.state == .working && working.actions.isEmpty && working.sentence == "Creating a note")
    }

    @Test func theRetryQuestionCountsAndMapsItsButtons() {
        #expect(AskSession.retryQuestion(1) == "This answer made 1 change.")
        #expect(AskSession.retryQuestion(3) == "This answer made 3 changes.")
        let alert = AskRetryQuestion.makeAlert(changes: 2)
        #expect(alert.buttons.map(\.title) == ["Undo and Retry", "Keep and Retry", "Cancel"])
        #expect(AskRetryQuestion.choice(.alertFirstButtonReturn) == .undoAndRetry)
        #expect(AskRetryQuestion.choice(.alertSecondButtonReturn) == .keepAndRetry)
        #expect(AskRetryQuestion.choice(.alertThirdButtonReturn) == .cancel)
        #expect(AskRetryQuestion.choice(.abort) == .cancel)
    }

    // MARK: Flow

    @Test func undoAllUndoesNewestFirstAndAnnouncesOnce() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let (chat, version, notes) = try await answerWithTwoNotes(store)
        var spoken: [String] = []
        let session = AskSession(store: store, runner: runner(store), announceCopy: { spoken.append($0) })
        var undone: [String] = []
        session.undoStep = { id in
            undone.append(id)
            return try await store.undoStep(id: id, at: .now)
        }
        session.openItem = { _ in }
        let watch = Task { await session.watchChat(chat) }
        defer { watch.cancel() }
        try await waitUntil { session.transcript?.replies[version]?.changes.count == 2 }
        let shown = try #require(session.transcript?.thread.version(id: version))
        #expect(session.changeCards(for: shown).cards.map(\.sentence) == ["Created First", "Created Second"])
        // Made before this session: shown, never spoken.
        #expect(spoken.isEmpty)

        await session.performChange(.undoAll, for: shown)
        let ids = try #require(session.transcript?.replies[version]?.changes.map(\.id))
        #expect(undone == ids.reversed())
        #expect(spoken == ["Undone."])
        try await waitUntil { session.changeCards(for: shown).cards.allSatisfy { $0.state == .undone } }
        #expect(session.changeCards(for: shown).note == nil)
        for note in notes { #expect(try await store.noteRecord(id: note)?.isTrashed == true) }
    }

    @Test func undoAllThatStopsSaysHowManyAndKeepsTheProblem() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let (chat, version, _) = try await answerWithTwoNotes(store)
        let session = AskSession(store: store, runner: runner(store), announceCopy: { _ in })
        let refused = try #require(try await store.askChanges(replyID: replyID(store, chat, version)).first?.id)
        session.undoStep = { id in
            if id == refused { throw StoreError.conflict }
            return try await store.undoStep(id: id, at: .now)
        }
        let watch = Task { await session.watchChat(chat) }
        defer { watch.cancel() }
        try await waitUntil { session.transcript?.replies[version]?.changes.count == 2 }
        let shown = try #require(session.transcript?.thread.version(id: version))
        await session.performChange(.undoAll, for: shown)
        let (cards, note) = session.changeCards(for: shown)
        #expect(note == "Undid 1 of 2.")
        #expect(cards.first { $0.id == refused }?.problem == AskSession.undoProblem)
        #expect(cards.allSatisfy { !$0.isBusy })
    }

    /// When the owner rewrote Halo's lines, the store undoes nothing and the card says why, not "Try again".
    @Test func anUndoThatLeavesRewrittenLinesSaysSo() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let (chat, version, _) = try await answerWithTwoNotes(store)
        let session = AskSession(store: store, runner: runner(store), announceCopy: { _ in })
        let kept = try #require(try await store.askChanges(replyID: replyID(store, chat, version)).first?.id)
        session.undoStep = { id in
            [UndoResult(changeSetID: id, state: .available, keptFields: ["body"], recordedChangeSetID: nil)]
        }
        let watch = Task { await session.watchChat(chat) }
        defer { watch.cancel() }
        try await waitUntil { session.transcript?.replies[version]?.changes.count == 2 }
        let shown = try #require(session.transcript?.thread.version(id: version))
        await session.performChange(.card(kept, .undo), for: shown)
        let card = try #require(session.changeCards(for: shown).cards.first { $0.id == kept })
        #expect(card.problem == AskSession.undoRewritten && !card.isBusy)
    }

    /// An undo made in the note's History, outside Ask, shows on the open chat's card.
    @Test func anUndoInTheNotesHistoryShowsOnTheCard() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let (chat, version, notes) = try await answerWithTwoNotes(store)
        let session = AskSession(store: store, runner: runner(store), announceCopy: { _ in })
        let watch = Task { await session.watchChat(chat) }
        defer { watch.cancel() }
        try await waitUntil { session.transcript?.replies[version]?.changes.count == 2 }
        let shown = try #require(session.transcript?.thread.version(id: version))
        let set = try #require(
            try await store.noteVersions(id: notes[1]).first { $0.author == .agent }?.changeSetID)
        _ = try await store.undoChangeSet(id: set, at: .now)
        try await waitUntil {
            session.changeCards(for: shown).cards.map(\.state) == [.done, .undone]
        }
        #expect(session.changeCards(for: shown).cards.last?.actions.contains(.undo) == false)
    }

    @Test func retryAsksFirstAndCancelKeepsEverything() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let (chat, version, notes) = try await answerWithTwoNotes(store)
        let session = AskSession(store: store, runner: runner(store), announceCopy: { _ in })
        session.undoStep = { id in try await store.undoStep(id: id, at: .now) }
        var asked: [Int] = []
        var answer = AskSession.RetryChoice.cancel
        session.confirmRetry = { count in
            asked.append(count)
            return answer
        }
        let watch = Task { await session.watchChat(chat) }
        defer { watch.cancel() }
        try await waitUntil { session.transcript?.replies[version]?.changes.count == 2 }

        await session.retryAsking(version)
        #expect(asked == [2])
        #expect(try await store.conversation(id: chat)?.turns.first?.versions.count == 1)
        for note in notes { #expect(try await store.noteRecord(id: note)?.isTrashed == false) }

        answer = .undoAndRetry
        await session.retryAsking(version)
        #expect(asked == [2, 2])
        for note in notes { #expect(try await store.noteRecord(id: note)?.isTrashed == true) }
        try await waitUntil { session.transcript?.thread.selectedPath().first?.ordinal == 2 }
    }

    @Test func retryWithoutStandingChangesDoesNotAsk() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let (chat, version, _) = try await answerWithTwoNotes(store)
        let session = AskSession(store: store, runner: runner(store), announceCopy: { _ in })
        for change in try await store.askChanges(replyID: replyID(store, chat, version)) {
            _ = try await store.undoStep(id: change.id, at: .now)
        }
        var asked = false
        session.confirmRetry = { _ in
            asked = true
            return .cancel
        }
        let watch = Task { await session.watchChat(chat) }
        defer { watch.cancel() }
        try await waitUntil { session.transcript?.replies[version]?.changes.count == 2 }
        await session.retryAsking(version)
        #expect(!asked)
        try await waitUntil { session.transcript?.thread.selectedPath().first?.ordinal == 2 }
    }

    // MARK: Waiting cards (2.4)

    /// Do It goes to the writer once, says what came of it, and a card that found its item changed closes.
    @Test func doItAndNotNowAnswerACardOnce() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let (chat, version, notes) = try await answerWithTwoNotes(store)
        let reply = try await replyID(store, chat, version)
        var cards: [String] = []
        for note in notes {
            let change = AgentChange.trash([.init(kind: "note", id: note)])
            let step = AskStepWrite(replyID: reply, tool: change.tool.rawValue)
            let proposal = AgentProposal(
                change: change, since: try await store.journalPosition(), hasReadOutsideText: true)
            try await store.saveStep(
                step, state: .proposed, itemKind: "note", itemID: note, arguments: try proposal.encoded(),
                at: Date.now.addingTimeInterval(60))
            cards.append(step.id)
        }
        var spoken: [String] = []
        let session = AskSession(store: store, runner: runner(store), announceCopy: { spoken.append($0) })
        var pressed: [String] = []
        var answer = AgentWriter.Answer.notDone("A note with that name exists already.")
        session.doIt = { id in
            pressed.append(id)
            return answer
        }
        var isOn = true
        session.changesLibrary = { isOn }
        let watch = Task { await session.watchChat(chat) }
        defer { watch.cancel() }
        try await waitUntil { session.transcript?.replies[version]?.changes.count == 4 }
        let shown = try #require(session.transcript?.thread.version(id: version))
        func card(_ id: String) -> AskChangeCard? { session.changeCards(for: shown).cards.first { $0.id == id } }
        // The cards are newer than the window, so they are spoken once.
        try await waitUntil { spoken.count == 2 }
        #expect(spoken.first == "Halo wants to move First to Trash")
        #expect(card(cards[0])?.actions == [.doIt, .notNow])
        // While Let Ask change your library is off only Not Now is left.
        isOn = false
        #expect(card(cards[0])?.actions == [.notNow] && card(cards[0])?.status == AskChangeCard.changesOffText)
        isOn = true

        await session.performChange(.card(cards[0], .doIt), for: shown)
        #expect(pressed == [cards[0]] && card(cards[0])?.problem == "A note with that name exists already.")
        #expect(card(cards[0])?.isBusy == false && card(cards[0])?.actions == [.doIt, .notNow])
        answer = .done
        await session.performChange(.card(cards[0], .doIt), for: shown)
        #expect(pressed.count == 2 && card(cards[0])?.problem == nil && spoken.last == "Done.")

        await session.performChange(.card(cards[1], .notNow), for: shown)
        #expect(spoken.last == "Not done." && pressed.count == 2)
        #expect(try await store.askStep(id: cards[1])?.state == .declined)
        try await waitUntil { card(cards[1])?.state == .declined }
        #expect(card(cards[1])?.sentence == "Halo wanted to move Second to Trash")
        // A closed card has no Do It, also when the press came from an older drawing.
        await session.performChange(.card(cards[1], .doIt), for: shown)
        #expect(pressed.count == 2)
        // A card that waits is no change to undo before Retry.
        #expect(!AskChangeList.offersUndoAll(session.changeCards(for: shown).cards.filter { cards.contains($0.id) }))
    }

    // MARK: Support

    private func record(
        tool: AgentToolName, title: String?, folder: String? = nil, before: String? = nil, after: String? = nil,
        state: AskStepState = .applied, undo: UndoState? = .available, trashed: Bool = false, edited: Bool = false
    ) -> AskChangeRecord {
        AskChangeRecord(
            step: AskStepRecord(
                id: "step", replyID: "reply", ordinal: 1, turnID: "turn", tool: tool.rawValue, serverID: nil,
                state: state, itemKind: "note", itemID: "note", itemCount: 1, arguments: nil, createdAt: .now,
                undoState: undo),
            title: title, folder: folder, isTrashed: trashed, before: before, after: after, editedSince: edited)
    }

    /// A finished answer that created two notes through two steps.
    private func answerWithTwoNotes(_ store: LocalStore) async throws -> (String, String, [String]) {
        let start = Date.now.addingTimeInterval(-60)
        let thread = AskThread.start(text: "Make two notes", lookIn: AskScope(shipped: [.dictations]), at: start)
        let first = try #require(thread.selectedPath().first)
        try await store.createConversation(id: thread.id, firstVersion: first, attachments: [], at: start)
        let reply = try await store.beginReply(versionID: first.id, at: start)
        var notes: [String] = []
        for title in ["First", "Second"] {
            let step = AskStepWrite(replyID: reply, tool: AgentToolName.createNote.rawValue)
            try await store.beginStep(step, at: start)
            let note = try await LocalStore.recordingStep(step) {
                try await store.createNote(title: title, body: "Line of \(title)", author: .agent, at: start)
            }
            try await store.endStep(id: step.id)
            notes.append(note)
        }
        try await store.finishReply(
            id: reply, state: .done, text: "Made them.", modelID: HardwareModelTiers.qwen4B, durationMs: 10,
            sources: [], at: start)
        return (thread.id, first.id, notes)
    }

    private func replyID(_ store: LocalStore, _ chat: String, _ version: String) async throws -> String {
        try #require(try await store.replyDetails(conversationID: chat)[version]?.replyID)
    }

    private func runner(_ store: LocalStore) -> AskRunner {
        AskRunner(store: store, service: NoGeneration(), tier: .essentials)
    }

    private func waitUntil(at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), sourceLocation: location)
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}
