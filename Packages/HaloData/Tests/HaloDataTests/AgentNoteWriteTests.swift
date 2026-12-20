import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// What Halo writes into notes, and how one step is undone (add-agent-tools D7).
@Suite struct AgentNoteWriteTests {
    @Test func textFromHaloIsNeverFirstParty() async throws {
        try await withAskStore { store, _ in
            let plain = try await store.createNote(title: "Plain", body: "Halo wrote", author: .agent, at: askEpoch)
            #expect(try await store.noteTaintRuns(id: plain) == [TaintRun(start: 0, end: 10, label: .thirdParty)])
            let mixed = try await store.createNote(
                title: "Mixed", body: "Halo wrote", runs: [TaintRun(start: 0, end: 10, label: .mixed)],
                author: .agent, at: askEpoch)
            #expect(try await store.noteTaintRuns(id: mixed) == [TaintRun(start: 0, end: 10, label: .mixed)])
            for runs in [[], [TaintRun(start: 0, end: 10, label: .firstParty)]] {
                await #expect(throws: StoreError.invalidJournal) {
                    try await store.createNote(
                        title: "Own", body: "Halo wrote", runs: runs, author: .agent, at: askEpoch)
                }
            }
            #expect(try await store.noteID(forTitleKey: TitleKey.make("Own")) == nil)
            let created = try #require(try await changeSets(store).first { $0.objects.contains(plain) })
            #expect(created.author == "agent" && created.key == "created-note" && created.pin != nil)
            // The owner's note without runs is first-party, as before.
            let own = try await store.createNote(title: "Owner", body: "Mine", at: askEpoch)
            #expect(try await store.noteTaintRuns(id: own) == [])
            #expect(try await changeSets(store).first { $0.objects.contains(own) }?.author == "owner")
        }
    }

    @Test func addedToNoteRendersWithTheLiveTitle() throws {
        #expect(try ChangeMessage.text(key: "added-to-note", noteExists: true, title: "Plan") == "Added to \"Plan\"")
        #expect(try ChangeMessage.text(key: "added-to-note", noteExists: false, title: "Plan") == "Added to a note")
        #expect(ChangeMessage.noteSubjectKeys.contains("added-to-note"))
    }

    @Test func undoStepMovesACreatedNoteToTrashWithItsTextWhole() async throws {
        try await withAskStore { store, _ in
            let (step, note) = try await created(store, "Test plan", "1. Pack\n2. Move")
            let results = try await store.undoStep(id: step.id, at: askEpoch + 60)
            #expect(results.count == 1 && results.first?.state == .undone && results.first?.keptFields == [])
            let record = try #require(try await store.noteRecord(id: note))
            #expect(record.isTrashed && record.title == "Test plan")
            #expect(try await store.noteBody(id: note) == "1. Pack\n2. Move")
            #expect(try await store.steps(replyID: step.replyID).first?.undoState == .undone)
            // A second press finds nothing left to undo, and the note stays in Trash.
            #expect(try await store.undoStep(id: step.id, at: askEpoch + 90) == [])
            #expect(try await store.noteRecord(id: note)?.isTrashed == true)
            let trashSet = try #require(results.first?.recordedChangeSetID)
            let trash = try #require(try await changeSets(store).first { $0.id == trashSet })
            #expect(trash.key == "trashed-note" && trash.author == "owner" && trash.turn == nil)
        }
    }

    @Test(arguments: [false, true])
    func aCreatedNoteTheOwnerChangedKeepsTheirEditsAndTitle(renamedOnly: Bool) async throws {
        try await withAskStore { store, _ in
            let (step, note) = try await created(store, "Test plan", "1. Pack\n2. Move")
            if renamedOnly {
                try await store.commitNote(
                    id: note, title: "Moving plan", body: "1. Pack\n2. Move", author: .owner, at: askEpoch + 30)
            } else {
                try await store.commitNote(
                    id: note, title: "Test plan", body: "Call Jon\n1. Pack\n2. Move", author: .owner,
                    at: askEpoch + 30)
            }
            let results = try await store.undoStep(id: step.id, at: askEpoch + 60)
            #expect(results.first?.state == .undone && results.first?.keptFields.contains("title") == true)
            let record = try #require(try await store.noteRecord(id: note))
            #expect(!record.isTrashed)
            #expect(record.title == (renamedOnly ? "Moving plan" : "Test plan"))
            #expect(try await store.noteBody(id: note) == (renamedOnly ? "" : "Call Jon\n"))
        }
    }

    @Test func undoOfAnAdditionKeepsALaterEditOfAnotherLine() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo\nThree", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
            try await LocalStore.recordingStep(step) { try await add(store, "Four", to: note) }
            try await store.endStep(id: step.id)
            try await store.commitNote(
                id: note, title: "Plan", body: "One!\nTwo\nThree\nFour", author: .owner, at: askEpoch + 60)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 90)
            #expect(results.map(\.state) == [.undone])
            #expect(try await store.noteBody(id: note) == "One!\nTwo\nThree")
        }
    }

    @Test func undoStepKeepsANoteTheOwnerAlreadyTrashed() async throws {
        try await withAskStore { store, _ in
            let (step, note) = try await created(store, "Test plan", "Boxes")
            try await store.trashNote(id: note, at: askEpoch + 30)
            #expect(try await store.undoStep(id: step.id, at: askEpoch + 60).map(\.state) == [.undone])
            #expect(try await store.noteRecord(id: note)?.isTrashed == true)
            #expect(try await store.noteBody(id: note) == "Boxes")
        }
    }

    @Test func undoStepOfAnUnknownStepThrows() async throws {
        try await withAskStore { store, _ in
            await #expect(throws: StoreError.invalidChat) { try await store.undoStep(id: "gone", at: askEpoch) }
        }
    }

    /// `create_note` through a step, as the writer does it.
    fileprivate func created(_ store: LocalStore, _ title: String, _ body: String) async throws -> (
        AskStepWrite, String
    ) {
        let reply = try await runningReply(store).reply
        let step = AskStepWrite(replyID: reply, tool: "create_note")
        try await store.beginStep(step, at: askEpoch)
        let note = try await LocalStore.recordingStep(step) {
            try await store.createNote(
                title: title, body: body, runs: [TaintRun(start: 0, end: body.utf16.count, label: .mixed)],
                author: .agent, at: askEpoch)
        }
        #expect(try await store.endStep(id: step.id) == .applied)
        #expect(try await store.steps(replyID: reply).first?.itemID == note)
        return (step, note)
    }
}

extension AgentNoteWriteTests {
    /// A line added under Halo's last line: the journal cannot place Halo's text, so the note stays whole.
    @Test func aCreatedNoteWithALineAddedBelowStaysWhole() async throws {
        try await withAskStore { store, _ in
            let (step, note) = try await created(store, "Test plan", "1. Pack\n2. Move")
            try await store.commitNote(
                id: note, title: "Test plan", body: "1. Pack\n2. Move\nCall Jon", author: .owner, at: askEpoch + 30)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 60)
            #expect(results.map(\.state) == [.undone] && results.first?.keptFields == ["body", "title"])
            let record = try #require(try await store.noteRecord(id: note))
            #expect(!record.isTrashed && record.title == "Test plan")
            #expect(try await store.noteBody(id: note) == "1. Pack\n2. Move\nCall Jon")
        }
    }
}
