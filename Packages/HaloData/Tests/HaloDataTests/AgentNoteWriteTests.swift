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

    /// The owner's line directly below Halo's addition stays, and Halo's line goes (audit B1).
    @Test(arguments: ["Call Jon", "Call Jon\n", "\nCall Jon"])
    func undoOfAnAdditionKeepsTheOwnersLineBelowIt(owner: String) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("Milk", to: note, store)
            try await store.commitNote(
                id: note, title: "Plan", body: "One\nTwo\nMilk\n" + owner, author: .owner, at: askEpoch + 60)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 90)
            #expect(results.map(\.state) == [.undone])
            let body = try #require(try await store.noteBody(id: note))
            #expect(!body.contains("Milk") && body.contains("Call Jon") && body.hasPrefix("One\nTwo\n"))
            #expect(try await store.steps(replyID: step.replyID).first?.undoState == .undone)
        }
    }

    /// When the owner changed Halo's own line, Undo cannot take it out: nothing is undone, the step stays undoable,
    /// and the note keeps its text (audit B1, backstop).
    @Test func undoOfAnAdditionTheOwnerRewroteUndoesNothing() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("Milk\nEggs", to: note, store)
            let edited = "One\nTwo\nMilk, oat\nEggs"
            try await store.commitNote(id: note, title: "Plan", body: edited, author: .owner, at: askEpoch + 60)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 90)
            #expect(!results.isEmpty && results.allSatisfy { $0.state == .available })
            #expect(try await store.noteBody(id: note) == edited)
            #expect(try await store.steps(replyID: step.replyID).first?.undoState == .available)
            // Once the owner takes Halo's words out themselves, Undo is done with nothing left to remove.
            try await store.commitNote(id: note, title: "Plan", body: "One\nTwo", author: .owner, at: askEpoch + 120)
            #expect(try await store.undoStep(id: step.id, at: askEpoch + 150).map(\.state) == [.undone])
            #expect(try await store.noteBody(id: note) == "One\nTwo")
        }
    }

    /// Attacks on the merge of an addition: words written onto Halo's line keep the step undoable; Halo's line deleted
    /// by the owner is done; an older step undoes under a newer one; a line Halo repeated from the note stays once.
    @Test func undoOfAnAdditionUnderOwnerEditsNeverClaimsTooMuch() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("Milk", to: note, store)
            try await store.commitNote(
                id: note, title: "Plan", body: "One\nTwo\nMilk and bread", author: .owner, at: askEpoch + 60)
            #expect(try await store.undoStep(id: step.id, at: askEpoch + 90).allSatisfy { $0.state == .available })
            #expect(try await store.noteBody(id: note) == "One\nTwo\nMilk and bread")
            try await store.commitNote(id: note, title: "Plan", body: "One\nTwo", author: .owner, at: askEpoch + 120)
            #expect(try await store.undoStep(id: step.id, at: askEpoch + 150).map(\.state) == [.undone])
            #expect(try await store.noteBody(id: note) == "One\nTwo")

            let other = try await store.createNote(title: "List", body: "Tea", at: askEpoch)
            let older = try await addition("Milk", to: other, store)
            let newer = try await addition("Eggs", to: other, store)
            #expect(try await store.undoStep(id: older.id, at: askEpoch + 200).map(\.state) == [.undone])
            #expect(try await store.noteBody(id: other) == "Tea\nEggs")
            #expect(try await store.undoStep(id: newer.id, at: askEpoch + 210).map(\.state) == [.undone])
            #expect(try await store.noteBody(id: other) == "Tea")

            let echo = try await store.createNote(title: "Echo", body: "Tea", at: askEpoch)
            let repeated = try await addition("Tea", to: echo, store)
            #expect(try await store.undoStep(id: repeated.id, at: askEpoch + 220).map(\.state) == [.undone])
            #expect(try await store.noteBody(id: echo) == "Tea")
        }
    }

    /// Undo straight after the addition gives back the exact text, line break included.
    @Test func undoOfAnUntouchedAdditionRestoresTheBody() async throws {
        try await withAskStore { store, _ in
            for body in ["One\nTwo", "One\nTwo\n", "", "\n"] {
                let note = try await store.createNote(title: "Plan \(body.utf16.count)", body: body, at: askEpoch)
                let step = try await addition("Milk", to: note, store)
                #expect(try await store.undoStep(id: step.id, at: askEpoch + 90).map(\.state) == [.undone])
                #expect(try await store.noteBody(id: note) == body)
            }
        }
    }

    private func addition(_ line: String, to note: String, _ store: LocalStore) async throws -> AskStepWrite {
        let reply = try await runningReply(store, "Add \(line)").reply
        let step = AskStepWrite(replyID: reply, tool: "add_to_note")
        try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
        try await LocalStore.recordingStep(step) { try await add(store, line, to: note) }
        try await store.endStep(id: step.id)
        return step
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
    /// A line added under Halo's last line: Halo's lines go, and the owner's line and the title stay (audit B1).
    @Test func aCreatedNoteWithALineAddedBelowKeepsTheOwnersLine() async throws {
        try await withAskStore { store, _ in
            let (step, note) = try await created(store, "Test plan", "1. Pack\n2. Move")
            try await store.commitNote(
                id: note, title: "Test plan", body: "1. Pack\n2. Move\nCall Jon", author: .owner, at: askEpoch + 30)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 60)
            #expect(results.map(\.state) == [.undone] && results.first?.keptFields == ["title"])
            let record = try #require(try await store.noteRecord(id: note))
            #expect(!record.isTrashed && record.title == "Test plan")
            #expect(try await store.noteBody(id: note) == "Call Jon")
        }
    }
}
