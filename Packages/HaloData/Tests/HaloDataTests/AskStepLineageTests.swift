import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// v47's lineage triggers (add-agent-tools D7, D8): a `running` step keeps the reply that is changing what it read,
/// and every erasure still reaches it.
@Suite struct AskStepLineageTests {
    enum NoteChange: String, CaseIterable, Sendable {
        case edit, move, trash
    }

    @Test(.timeLimit(.minutes(2)), arguments: NoteChange.allCases, [true, false])
    func aRunningStepKeepsTheReplyThroughAChangeOfANoteItRead(_ change: NoteChange, running: Bool) async throws {
        try await withAskStore { store, _ in
            try await store.createFolder(name: "Work", parentID: nil, at: askEpoch)
            let folder = try #require(try await store.folders().first).id
            let note = try await store.createNote(title: "Plan", body: "lineageosprey", at: askEpoch)
            let (_, reply) = try await readingReply(store, "lineageosprey")
            let (_, other) = try await readingReply(store, "lineageosprey", prompt: "Another chat")
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            if running { try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch) }
            let later = askEpoch + 60
            switch change {
            case .edit: try await add(store, "More", to: note, at: later)
            case .move: try await store.fileNotes(ids: [note], folderID: folder, at: later)
            case .trash: try await store.trashNote(id: note, at: later)
            }
            let kept = try await replyState(store, reply)
            if running {
                #expect(kept.text == "Partial" && kept.state == "writing" && !kept.erased)
            } else {
                #expect(kept.text == "" && kept.state == "stopped" && kept.erased)
            }
            // Another chat's running reply that read the same note still ends.
            #expect(try await replyState(store, other).erased)
            guard running else { return }
            try await store.endStep(id: step.id)
            try await store.deleteNoteNow(id: note)
            let erased = try await replyState(store, reply)
            #expect(erased.text == "" && erased.erased)
        }
    }

    /// A purge is no change of what the reply read: it erases the reply also while a step runs.
    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func aPurgeWhileAStepRunsStillErasesTheReply(historyOnly: Bool) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "lineageplover", at: askEpoch)
            let (_, reply) = try await readingReply(store, "lineageplover")
            try await store.beginStep(AskStepWrite(replyID: reply, tool: "add_to_note"), at: askEpoch)
            if historyOnly {
                // The step changes the note, so the version the reply read is history; removing it is a purge.
                try await add(store, "More", to: note, at: askEpoch + 60)
                #expect(try await replyState(store, reply).erased == false)
                try await store.removeNoteHistory(id: note)
            } else {
                try await store.deleteNoteNow(id: note)
            }
            let erased = try await replyState(store, reply)
            #expect(erased.text == "" && erased.state == "stopped" && erased.erased)
        }
    }

    @Test(.timeLimit(.minutes(2)), arguments: [true, false])
    func trashOfAMeetingItReadKeepsTheReplyOnlyWhileAStepRuns(running: Bool) async throws {
        try await withAskStore { store, _ in
            let meeting = try await finishedMeeting(store, at: askEpoch, state: .processing)
            try await store.replaceSegments(
                meetingID: meeting, track: .others,
                with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "lineagegrebe agreed")],
                engine: "parakeetUltra", ms: 10)
            try await store.setMeetingState(id: meeting, .done)
            let (_, reply) = try await readingReply(store, "lineagegrebe", meetings: true)
            let input = AskSourceRecord(
                number: 2, kind: "meeting", itemID: meeting, excerpt: "lineagegrebe", meetingGeneration: 0)
            try await store.registerAskMeetingInputs(replyID: reply, sources: [input], previousReplies: [])
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            if running { try await store.beginStep(step, at: askEpoch) }
            try await store.trashMeeting(id: meeting, at: askEpoch + 60)
            #expect(try await replyState(store, reply).erased == !running)
            guard running else { return }
            try await store.endStep(id: step.id)
            try await store.deleteMeetingNow(id: meeting)
            #expect(try await replyState(store, reply).erased)
        }
    }

    /// A finished answer that cited one line of a meeting, with a card to move that meeting to Trash.
    private func cardToTrashACitedMeeting(_ store: LocalStore) async throws -> (
        meeting: String, reply: String, card: AskStepWrite
    ) {
        let meeting = try await finishedMeeting(store, at: askEpoch, state: .processing)
        try await store.replaceSegments(
            meetingID: meeting, track: .others,
            with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "lineagegrebe agreed")],
            engine: "parakeetUltra", ms: 10)
        try await store.setMeetingState(id: meeting, .done)
        let (_, reply) = try await readingReply(store, "lineagegrebe", meetings: true)
        let bound = try #require(try await store.askRetrievalCitation(replyID: reply, number: 1)).source
        try await store.registerAskMeetingInputs(replyID: reply, sources: [bound], previousReplies: [])
        try await store.finishReply(
            id: reply, state: .done, text: "Shall I move it? [1]", modelID: nil, durationMs: 1, sources: [bound],
            at: askEpoch)
        let card = AskStepWrite(replyID: reply, tool: "move_to_trash")
        try await store.saveStep(
            card, state: .proposed, itemKind: "meeting", itemID: meeting, arguments: "{}", at: askEpoch)
        return (meeting, reply, card)
    }

    /// The meeting's chunks go with the move, and the answer's citation of them; the card still finishes (task 2.10).
    @Test(.timeLimit(.minutes(2))) func aCardCanTrashAMeetingItsOwnAnswerCited() async throws {
        try await withAskStore { store, _ in
            let (meeting, reply, card) = try await cardToTrashACitedMeeting(store)
            try await store.beginStep(card, at: askEpoch)
            try await LocalStore.recordingStep(card) { try await store.trashMeeting(id: meeting, at: askEpoch + 60) }
            #expect(try await store.endStep(id: card.id) == .applied)
            #expect(try await replyState(store, reply).erased == false)
            #expect(try await store.undoStep(id: card.id, at: askEpoch + 70).map(\.state) == [.undone])
            #expect(try await store.meeting(id: meeting)?.trashedAt == nil)
            try await store.deleteMeetingNow(id: meeting)
            #expect(try await replyState(store, reply).erased)
        }
    }

    /// Do It on one card leaves the others of its answer waiting. They still close when the meeting is erased.
    @Test(.timeLimit(.minutes(2))) func trashingACitedMeetingFromACardLeavesTheOtherCardsWaiting() async throws {
        try await withAskStore { store, _ in
            let (meeting, reply, card) = try await cardToTrashACitedMeeting(store)
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let other = AskStepWrite(replyID: reply, tool: "edit_note")
            try await store.saveStep(
                other, state: .proposed, itemKind: "note", itemID: note, arguments: #"{"text":"lineagegrebe"}"#,
                at: askEpoch)
            try await store.beginStep(card, at: askEpoch)
            try await LocalStore.recordingStep(card) { try await store.trashMeeting(id: meeting, at: askEpoch + 60) }
            #expect(try await store.endStep(id: card.id) == .applied)
            let waiting = try #require(try await store.askStep(id: other.id))
            #expect(waiting.state == .proposed && waiting.arguments != nil)
            try await store.deleteMeetingNow(id: meeting)
            let closed = try #require(try await store.askStep(id: other.id))
            #expect(closed.state == .declined && closed.arguments == nil)
        }
    }

    enum Interruption: CaseIterable, Sendable { case ownerTrash, redact, purge }

    /// What the owner does to the cited meeting closes the card: Trash while it waits, and an erasure also while it runs.
    @Test(.timeLimit(.minutes(2)), arguments: Interruption.allCases)
    func whatTheOwnerDoesToACitedMeetingClosesTheCard(_ interruption: Interruption) async throws {
        try await withAskStore { store, _ in
            let (meeting, _, card) = try await cardToTrashACitedMeeting(store)
            if interruption != .ownerTrash { try await store.beginStep(card, at: askEpoch) }
            switch interruption {
            case .ownerTrash: try await store.trashMeeting(id: meeting, at: askEpoch + 60)
            case .redact:
                let segment = try #require(try await store.meetingSegments(id: meeting).first)
                try await store.redactMeetingSegment(meetingID: meeting, segmentID: segment.id)
            case .purge: try await store.deleteMeetingNow(id: meeting)
            }
            let closed = try #require(try await store.askStep(id: card.id))
            #expect(closed.state == .declined && closed.arguments == nil)
        }
    }

    enum LostChunk: CaseIterable, Sendable { case sameInstant, template }

    /// A note's chunk that goes while its version stays takes the only record of the reading with it, so the answer
    /// ends rather than outlive a later Delete Now (task 2.11).
    @Test(.timeLimit(.minutes(2)), arguments: LostChunk.allCases)
    func anAnswerThatLosesItsRecordOfANoteEnds(_ lost: LostChunk) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "lineagesmew", at: askEpoch)
            let (_, reply) = try await readingReply(store, "lineagesmew")
            let step = AskStepWrite(replyID: reply, tool: "edit_note")
            try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
            switch lost {
            case .sameInstant: try await add(store, "More", to: note, at: askEpoch)
            case .template:
                try await store.withWrite { db in
                    try db.execute(sql: "UPDATE note SET is_template = 1 WHERE id = ?", arguments: [note])
                }
            }
            let ended = try await replyState(store, reply)
            #expect(ended.erased && ended.text == "")
            try await store.deleteNoteNow(id: note)
            #expect(try await replyState(store, reply).text == "")
        }
    }

    /// A meeting whose title `list_items` showed is recorded with the answer, so Delete Now finds the answer after a
    /// step of it moved the meeting to Trash.
    @Test(.timeLimit(.minutes(2))) func aListedMeetingStaysRecordedAfterAStepTrashedIt() async throws {
        try await withAskStore { store, _ in
            let meeting = try await finishedMeeting(store, at: askEpoch, state: .processing)
            try await store.replaceSegments(
                meetingID: meeting, track: .others,
                with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "lineageteal")],
                engine: "parakeetUltra", ms: 10)
            try await store.setMeetingState(id: meeting, .done)
            while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
            let reply = try await runningReply(store).reply
            try await store.updateReplyText(id: reply, text: "Partial")
            #expect(try await store.registerAskOpenedItem(replyID: reply, kind: "meeting", itemID: meeting))
            let step = AskStepWrite(replyID: reply, tool: "move_to_trash")
            try await store.beginStep(step, itemKind: "meeting", itemID: meeting, at: askEpoch)
            try await LocalStore.recordingStep(step) { try await store.trashMeeting(id: meeting, at: askEpoch + 60) }
            try await store.endStep(id: step.id)
            #expect(try await replyState(store, reply).text == "Partial")
            try await store.deleteMeetingNow(id: meeting)
            #expect(try await replyState(store, reply).erased)
        }
    }

    enum Erasure: String, CaseIterable, Sendable {
        case redact, citedItem, targetNote
    }

    /// Each erasure clears the words of a waiting card and declines it.
    @Test(.timeLimit(.minutes(2)), arguments: Erasure.allCases)
    func anErasureDeclinesAWaitingCard(_ erasure: Erasure) async throws {
        try await withAskStore { store, _ in
            let cited = try await store.createNote(title: "Cited", body: "lineagetern", at: askEpoch)
            let target = try await store.createNote(title: "Target", body: "Other", at: askEpoch)
            let meeting = try await store.insertMeeting(title: "Planning", createdAt: askEpoch)
            try await store.replaceSegments(
                meetingID: meeting, track: .me, with: [.init(startMs: 100, endMs: 200, text: "secret")],
                engine: "test", ms: 1)
            let (chat, reply) = try await readingReply(store, "lineagetern")
            let meetingSource = AskSourceRecord(
                number: 2, kind: "meeting", itemID: meeting, excerpt: "secret", meetingGeneration: 0)
            try await store.registerAskMeetingInputs(replyID: reply, sources: [meetingSource], previousReplies: [])
            let bound = try #require(try await store.askRetrievalCitation(replyID: reply, number: 1))
            try await store.finishReply(
                id: reply, state: .done, text: "Shall I add it?", modelID: nil, durationMs: 1,
                sources: [bound.source, meetingSource], at: askEpoch)
            let card = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.saveStep(
                card, state: .proposed, itemKind: "note", itemID: target, arguments: #"{"text":"lineagetern"}"#,
                at: askEpoch)
            switch erasure {
            case .redact:
                let segment = try #require(try await store.meetingSegments(id: meeting).first)
                try await store.redactMeetingSegment(meetingID: meeting, segmentID: segment.id)
            case .citedItem: try await store.deleteNoteNow(id: cited)
            case .targetNote: try await store.deleteNoteNow(id: target)
            }
            let declined = try #require(try await store.replyDetails(conversationID: chat).values.first?.steps.first)
            #expect(declined.state == .declined && declined.arguments == nil)
            await #expect(throws: StoreError.self) { try await store.beginStep(card, at: askEpoch) }
        }
    }
}

extension PurgeScanTests {
    /// Spec "Purge leaves no content" for a waiting card that would add a note's words to another note.
    @Test func aWaitingCardKeepsNoWordOfAPurgedNote() async throws {
        try await withAskStore { store, _ in
            let token = "halopurgecard\(UUID().uuidString.prefix(8).lowercased())"
            let target = try await store.createNote(title: "Target", body: "Other", at: askEpoch)
            let chat = try await askChat(store, text: "Add it to Target")
            let reply = try #require(chat.selectedPath().first?.reply?.id)
            try await store.saveStep(
                AskStepWrite(replyID: reply, tool: "add_to_note"), state: .proposed, itemKind: "note", itemID: target,
                arguments: #"{"item":1,"text":"\#(token)"}"#, at: askEpoch)
            #expect(try await textHit(store, token: token) == "ask_step.arguments")
            try await store.deleteNoteNow(id: target)
            #expect(try await textHit(store, token: token) == nil)
            #expect(!contains(Data(token.utf8), in: try await decryptedPages(store)))
        }
    }
}
