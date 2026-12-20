import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// v45's lineage triggers (add-agent-tools D7, D8): a `running` step keeps the reply that is changing what it read,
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
