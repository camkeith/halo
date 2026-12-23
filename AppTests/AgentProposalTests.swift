import AppKit
import Foundation
import HaloCore
import HaloData
import HaloNotes
import Testing

@testable import Halo

/// Cards that wait (add-agent-tools D6, 2.4): after outside text a change waits unless the owner named its item. Do It
/// runs exactly the frozen call, once, also after a restart, and not once the item changed.
@Suite(.serialized) @MainActor struct AgentProposalTests {
    @Test func afterOutsideTextAChangeWaitsUnlessTheOwnerNamedTheItem() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Harbor plan", body: "One", at: rig.instant)
        let unnamed = try await propose(rig, note, said: "summarize the call")
        #expect(unnamed.outcome.waits)
        #expect(try unnamed.outcome.result.get() == AgentGate.waiting)
        #expect(try await rig.store.noteRecord(id: note)?.isTrashed == false)
        let card = try #require(try await rig.store.askChanges(replyID: unnamed.reply).first)
        #expect(card.step.state == .proposed && card.id == unnamed.outcome.stepID)
        // Ids only: the card's words come from the library.
        #expect(card.step.arguments?.contains("Harbor") == false)
        let shown = AskViewInputs.changeCard(card, canOpen: true, isBusy: false, problem: nil)
        #expect(shown.sentence == "Halo wants to move Harbor plan to Trash" && shown.actions == [.doIt, .notNow])

        let named = try await propose(rig, note, said: "trash the harbor PLAN please")
        #expect(!named.outcome.waits)
        #expect(try await rig.store.noteRecord(id: note)?.isTrashed == true)
    }

    @Test func aSecondCardOfOneToolIsRefused() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let first = try await rig.store.createNote(title: "First", body: "One", at: rig.instant)
        let second = try await rig.store.createNote(title: "Second", body: "One", at: rig.instant)
        let turn = AgentTurn(replyID: try await chat(rig).reply)
        var run = AgentRun(
            passages: [.init(kind: "note", id: first), .init(kind: "note", id: second)], outside: true)
        let one = await writer(rig).write(.moveToTrash, try call(.moveToTrash, ["items": [1]]), turn: turn, run: &run)
        let two = await writer(rig).write(.moveToTrash, try call(.moveToTrash, ["items": [2]]), turn: turn, run: &run)
        #expect(one.waits && two.refusal == .tooManyCards && two.stepID == nil)
        #expect(try await rig.store.steps(replyID: turn.replyID).count == 1)
    }

    /// The card's words, its labels and its Undo are those of a change that ran at once.
    @Test func doItRunsTheFrozenCallAfterARestart() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Plan", body: "Movers on Monday", at: rig.instant)
        let mine = try await chat(rig)
        var run = AgentRun(passages: [.init(kind: "note", id: note)], outside: true)
        let waiting = await writer(rig).write(
            .editNote, try call(.editNote, ["item": 1, "find": "Monday", "replace": "Friday"]),
            turn: AgentTurn(replyID: mine.reply), run: &run)
        let step = try #require(waiting.stepID)
        // The answer finishes without waiting for the card, and Halo quits.
        try await rig.store.finishReply(
            id: mine.reply, state: .done, text: "It waits for you.", modelID: nil, durationMs: 1, sources: [],
            at: rig.instant)
        await rig.store.close()
        try await rig.store.open()
        _ = try await rig.store.markInterruptedReplies(at: rig.instant)
        rig.tick()
        #expect(await writer(rig).doIt(step) == .done)
        #expect(try await rig.store.noteBody(id: note) == "Movers on Friday")
        #expect(try await rig.store.noteTaintRuns(id: note).map(\.label) == [.thirdParty])
        let card = try #require(try await rig.store.askChanges(replyID: mine.reply).first)
        #expect(card.step.state == .applied && card.step.arguments == nil && card.after == "Movers on Friday")
        // Pressed again, it does nothing.
        #expect(await writer(rig).doIt(step) == .gone)
        rig.tick()
        _ = try await rig.coordinator.undoStep(step)
        #expect(try await rig.store.noteBody(id: note) == "Movers on Monday")
    }

    @Test func twoPressesAtOnceRunOnce() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Plan", body: "One", at: rig.instant)
        let step = try #require(try await propose(rig, note, said: "").outcome.stepID)
        let w = writer(rig)
        async let first = w.doIt(step)
        async let second = w.doIt(step)
        let answers = await [first, second]
        #expect(answers.filter { $0 == .done }.count == 1 && answers.contains(.gone))
        #expect(try await rig.store.trashRows().count == 1)
    }

    enum Change: CaseIterable, Sendable { case edited, typing, trashed, purged }

    /// The owner changed the note since, in the store or only in an open editor: nothing runs and the card is closed.
    @Test(arguments: Change.allCases) func anItemThatChangedSinceIsLeftAlone(_ change: Change) async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Plan", body: "One", at: rig.instant)
        let session = change == .typing ? try await rig.open(note) : nil
        let proposed = try await propose(rig, note, said: "", edit: ["find": "One", "replace": "Two"])
        let step = try #require(proposed.outcome.stepID)
        rig.tick()
        switch change {
        case .edited:
            try await rig.store.commitNote(id: note, title: "Plan", body: "One more", author: .owner, at: rig.instant)
        case .typing: session?.view.insertText("Mine: ", replacementRange: NSRange(location: 0, length: 0))
        case .trashed: _ = try await rig.store.trashNote(id: note, at: rig.instant)
        case .purged: try await rig.store.deleteNoteNow(id: note)
        }
        let answer = await writer(rig).doIt(step)
        // A purge closed the card itself, with its words.
        #expect(answer == (change == .purged ? .gone : .changedSince))
        let closed = try #require(try await rig.store.askStep(id: step))
        #expect(closed.state == (change == .purged ? .declined : .failed) && closed.arguments == nil)
        switch change {
        case .edited: #expect(try await rig.store.noteBody(id: note) == "One more")
        case .typing: #expect(try await rig.store.noteBody(id: note) == "Mine: One")
        case .trashed: #expect(try await rig.store.noteBody(id: note) == "One")
        case .purged: #expect(try await rig.store.noteRecord(id: note) == nil)
        }
        let card = try #require(try await rig.store.askChanges(replyID: proposed.reply).first)
        let shown = AskViewInputs.changeCard(card, canOpen: true, isBusy: false, problem: nil)
        #expect(!shown.actions.contains(.doIt) && !shown.actions.contains(.undo))
        if change != .purged { #expect(shown.status == "This changed since. Ask again.") }
    }

    /// A refusal that is no change of the item keeps the card, with a sentence, and it can still run later.
    @Test func aNameTakenSinceKeepsTheCard() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Test plan", body: "One", at: rig.instant)
        let turn = AgentTurn(replyID: try await chat(rig).reply)
        var run = AgentRun(passages: [.init(kind: "note", id: note)], outside: true)
        let waiting = await writer(rig).write(
            .rename, try call(.rename, ["item": 1, "name": "Moving plan"]), turn: turn, run: &run)
        let step = try #require(waiting.stepID)
        let taken = try await rig.store.createNote(title: "Moving plan", body: "", at: rig.instant)
        #expect(await writer(rig).doIt(step) == .notDone("A note with that name exists already."))
        #expect(try await rig.store.askStep(id: step)?.state == .proposed)
        _ = try await rig.store.trashNote(id: taken, at: rig.instant)
        #expect(await writer(rig).doIt(step) == .done)
        #expect(try await rig.store.noteRecord(id: note)?.title == "Moving plan")
    }

    /// The folder a card would move notes to is gone: the card is closed. A person who has the workplace already keeps it.
    @Test func aFolderThatIsGoneClosesTheCard() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Plan", body: "One", at: rig.instant)
        try await rig.store.createFolder(name: "Old", parentID: nil, at: rig.instant)
        let folder = try #require(try await rig.store.folders().first).id
        let turn = AgentTurn(replyID: try await chat(rig).reply)
        var run = AgentRun(passages: [.init(kind: "note", id: note)], outside: true)
        let waiting = await writer(rig).write(
            .moveNotes, try call(.moveNotes, ["items": [1], "folder": "Old"]), turn: turn, run: &run)
        let step = try #require(waiting.stepID)
        _ = try await rig.store.deleteFolder(id: folder, at: rig.instant)
        #expect(await writer(rig).doIt(step) == .changedSince)
        #expect(try await rig.store.askStep(id: step)?.state == .failed)
        #expect(try await rig.store.folders().isEmpty)
    }

    @Test func aWorkplaceThatIsThereAlreadyKeepsTheCard() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let turn = AgentTurn(replyID: try await chat(rig).reply)
        var run = AgentRun(passages: [])
        let work: [String: Any] = ["name": "Jon Bell", "company": "Harbor Labs", "kind": "person"]
        let first = await writer(rig).write(.savePerson, try call(.savePerson, work), turn: turn, run: &run)
        #expect(await writer(rig).doIt(try #require(first.stepID)) == .done)
        rig.tick()
        var again = AgentRun(passages: [])
        let second = await writer(rig).write(.savePerson, try call(.savePerson, work), turn: turn, run: &again)
        guard case .notDone(let problem) = await writer(rig).doIt(try #require(second.stepID)) else {
            Issue.record("the same workplace was saved twice")
            return
        }
        #expect(problem.contains("in your library already"))
        #expect(try await rig.store.ownerGraphDirectory(kind: .person).entries.count == 1)
    }

    @Test func aBranchedChatCannotRunTheCardAgain() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Plan", body: "One", at: rig.instant)
        let mine = try await chat(rig)
        var run = AgentRun(passages: [.init(kind: "note", id: note)], outside: true)
        _ = await writer(rig).write(
            .moveToTrash, try call(.moveToTrash, ["items": [1]]), turn: AgentTurn(replyID: mine.reply), run: &run)
        try await rig.store.finishReply(
            id: mine.reply, state: .done, text: "It waits.", modelID: nil, durationMs: 1, sources: [], at: rig.instant)
        let branch = try await rig.store.branchConversation(throughVersionID: mine.version, at: rig.instant)
        let copy = try #require(try await rig.store.replyDetails(conversationID: branch).values.first?.steps.first)
        #expect(copy.state == .declined && copy.arguments == nil)
        #expect(await writer(rig).doIt(copy.id) == .gone)
        #expect(try await rig.store.noteRecord(id: note)?.isTrashed == false)
    }

    /// Redact erases the answer, and the words of its card with it.
    @Test func afterRedactTheCardIsGone() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let store = rig.store
        let note = try await store.createNote(title: "Plan", body: "One", at: rig.instant)
        let meeting = try await store.insertMeeting(title: "Pier review", createdAt: rig.instant)
        try await store.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 0, endMs: 900, text: "Call Zanzibar")],
            engine: "test", ms: 1)
        let mine = try await chat(rig)
        try await store.registerAskMeetingInputs(
            replyID: mine.reply,
            sources: [
                .init(number: 1, kind: "meeting", itemID: meeting, excerpt: "Call Zanzibar", meetingGeneration: 0)
            ], previousReplies: [])
        var run = AgentRun(passages: [.init(kind: "note", id: note)], outside: true)
        let waiting = await writer(rig).write(
            .editNote, try call(.editNote, ["item": 1, "find": "One", "replace": "Call Zanzibar"]),
            turn: AgentTurn(replyID: mine.reply), run: &run)
        let step = try #require(waiting.stepID)
        let segment = try #require(try await store.meetingSegments(id: meeting).first)
        try await store.redactMeetingSegment(meetingID: meeting, segmentID: segment.id)
        #expect(try await store.askStep(id: step)?.arguments == nil)
        #expect(await writer(rig).doIt(step) == .gone)
        #expect(try await store.noteBody(id: note) == "One")
    }

    /// The gate reads only the owner's words of this chat: what an earlier answer changed counts, a pasted name does not.
    @Test func anEarlierChangeNamesTheNoteAndAPastedNameDoesNot() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Plan", body: "One", at: rig.instant)
        let item = AgentItem(kind: "note", id: note)
        let pasted = AskVersion(
            turnID: "t", ordinal: 1, text: "trash Plan", origins: [.init(0..<6, .typed), .init(6..<10, .outside)],
            sentAt: rig.instant, lookIn: AskScope(shipped: [.notes]))
        var run = AgentRun(passages: [.init(kind: "note", id: note)], outside: true)
        let waits = await writer(rig).write(
            .moveToTrash, try call(.moveToTrash, ["items": [1]]),
            turn: AgentTurn(replyID: try await chat(rig).reply, ownWords: AgentOwnWords(path: [pasted])), run: &run)
        #expect(waits.waits)
        var later = AgentRun(passages: [.init(kind: "note", id: note)], outside: true)
        let runs = await writer(rig).write(
            .moveToTrash, try call(.moveToTrash, ["items": [1]]),
            turn: AgentTurn(replyID: try await chat(rig).reply, changedEarlier: [item]), run: &later)
        #expect(!runs.waits)
    }

    // MARK: Support

    private func writer(_ rig: NotesRig) -> AgentWriter {
        AgentWriter(store: rig.store, notes: rig.coordinator, now: { rig.instant })
    }

    /// Trashes the note, or edits it, in an answer that read outside text.
    private func propose(_ rig: NotesRig, _ note: String, said words: String, edit: [String: Any]? = nil) async throws
        -> (outcome: AgentWriter.Outcome, reply: String)
    {
        let reply = try await chat(rig).reply
        var run = AgentRun(passages: [.init(kind: "note", id: note)], outside: true)
        let turn = AgentTurn(replyID: reply, ownWords: AgentOwnWords(parts: [words]))
        let outcome =
            if let edit {
                await writer(rig).write(
                    .editNote, try call(.editNote, edit.merging(["item": 1]) { $1 }), turn: turn, run: &run)
            } else {
                await writer(rig).write(
                    .moveToTrash, try call(.moveToTrash, ["items": [1]]), turn: turn, run: &run)
            }
        return (outcome, reply)
    }

    private func call(_ tool: AgentToolName, _ values: [String: Any]) throws -> AgentArguments {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
        return try AgentArguments(
            LLMToolCall(name: tool.rawValue, arguments: json), offered: AgentTools.offered(changes: true))
    }

    private func chat(_ rig: NotesRig) async throws -> (chat: String, version: String, reply: String) {
        let thread = AskThread.start(text: "Tidy up", lookIn: AskScope(shipped: [.dictations]), at: rig.instant)
        let version = try #require(thread.selectedPath().first)
        try await rig.store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: rig.instant)
        return (thread.id, version.id, try await rig.store.beginReply(versionID: version.id, at: rig.instant))
    }
}
