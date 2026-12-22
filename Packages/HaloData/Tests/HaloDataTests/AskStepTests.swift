import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The step of one tool call and the change it makes commit together or not at all (add-agent-tools D7, D8).
@Suite struct AskStepTests {
    /// A version Forget kept out of Ask (`kept_from_ask`) is not shown again in the card's Changes (D14).
    @Test func aCardOfAForgottenVersionShowsNoWords() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
            try await LocalStore.recordingStep(step) { _ = try await add(store, "Secret two", to: note) }
            _ = try await store.endStep(id: step.id)
            let shown = try #require(try await store.askChanges(replyID: reply).first)
            #expect(shown.after?.contains("Secret two") == true && !shown.forgotten)
            let version = try await store.noteVersionID(id: note)
            try await store.write { db in
                try db.execute(sql: "UPDATE note_version SET kept_from_ask = 1 WHERE id = ?", arguments: [version])
            }
            let card = try #require(try await store.askChanges(replyID: reply).first)
            #expect(card.forgotten && card.before == nil && card.after == nil)
        }
    }

    @Test func aChangeAndItsStepCommitTogether() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
            let set = try await LocalStore.recordingStep(step) {
                try await add(store, "Two", to: note)
            }
            #expect(try await store.endStep(id: step.id) == .applied)
            let saved = try #require(try await store.steps(replyID: reply).first)
            #expect(saved.state == .applied && saved.turnID == step.id && saved.tool == "add_to_note")
            #expect(saved.itemKind == "note" && saved.itemID == note && saved.undoState == .available)
            #expect(saved.ordinal == 1 && saved.arguments == nil)
            let marked = try #require(try await changeSets(store).first { $0.id == set })
            #expect(marked.author == "agent" && marked.turn == step.id && marked.key == "added-to-note")
            let written = askEpoch + 30
            #expect(marked.pin == StoreTime.string(from: try #require(StoreTime.addingMonths(12, to: written))))
        }
    }

    @Test func aFailedOperationLeavesNeitherStepNorChange() async throws {
        try await withAskStore { store, _ in
            try await store.createNote(title: "Plan", at: askEpoch)
            let reply = try await runningReply(store).reply
            let before = try await changeSets(store).count
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            await #expect(throws: StoreError.titleTaken) {
                try await LocalStore.recordingStep(step) {
                    try await store.createNote(title: "Plan", body: "Halo", author: .agent, at: askEpoch)
                }
            }
            #expect(try await store.endStep(id: step.id) == nil)
            #expect(try await store.steps(replyID: reply).isEmpty)
            #expect(try await changeSets(store).count == before)
        }
    }

    @Test func aWriteWithoutAChangeSetLeavesNoStep() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, at: askEpoch)
            try await LocalStore.recordingStep(step) {
                try await store.updateReplyText(id: reply, text: "Writing")
            }
            #expect(try await store.endStep(id: step.id) == nil)
            #expect(try await store.steps(replyID: reply).isEmpty)
        }
    }

    /// A step that a quit cut off before its change leaves no card. One that came from a card waits again.
    @Test func aQuitBetweenBeginStepAndTheChangeLeavesNoCard() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
        let reply = try await runningReply(store).reply
        let direct = AskStepWrite(replyID: reply, tool: "create_note")
        try await store.beginStep(direct, at: askEpoch)
        let card = AskStepWrite(replyID: reply, tool: "add_to_note")
        try await store.saveStep(
            card, state: .proposed, itemKind: "note", itemID: note, arguments: #"{"item":1,"text":"Two"}"#,
            at: askEpoch)
        try await store.beginStep(card, at: askEpoch)
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.markInterruptedReplies(at: askEpoch) == 1)
        let left = try await reopened.steps(replyID: reply)
        #expect(left.map(\.id) == [card.id])
        #expect(left.first?.state == .proposed && left.first?.arguments == #"{"item":1,"text":"Two"}"#)
        await reopened.close()
    }

    @Test func twoPressesOfDoItRunOnce() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let chat = try await askChat(store, text: "Add two to Plan")
            let reply = try #require(chat.selectedPath().first?.reply?.id)
            let card = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.saveStep(
                card, state: .proposed, itemKind: "note", itemID: note, arguments: "{}", at: askEpoch)
            async let first: Bool = pressed(store, card)
            async let second: Bool = pressed(store, card)
            let presses = try await [first, second]
            #expect(presses.filter { $0 }.count == 1)
            #expect(try await store.steps(replyID: reply).first?.state == .running)
            await #expect(throws: StoreError.conflict) { try await store.beginStep(card, at: askEpoch) }
        }
    }

    @Test func aSecondWriteThatFailsLeavesTheStepForTheFirst() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            try await store.createNote(title: "Taken", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "move_notes")
            try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
            var first: String?
            await #expect(throws: StoreError.titleTaken) {
                try await LocalStore.recordingStep(step) {
                    first = try await add(store, "Two", to: note)
                    try await store.createNote(title: "Taken", author: .agent, at: askEpoch)
                }
            }
            #expect(try await store.endStep(id: step.id) == .applied)
            #expect(try await changeSets(store).filter { $0.turn == step.id }.map(\.id) == [try #require(first)])
            #expect(try await store.steps(replyID: reply).first?.undoState == .available)
        }
    }

    /// `Task {}` inherits the value, so a write it makes after the call returned must find the step closed.
    @Test func aWriteFromATaskStartedInsideIsNotMarkedOnceTheCallReturned() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            let gate = StepGate()
            let late = try await LocalStore.recordingStep(step) {
                try await store.createNote(title: "Halo", body: "Text", author: .agent, at: askEpoch)
                return Task {
                    await gate.wait()
                    return try await store.createNote(title: "Later", at: askEpoch)
                }
            }
            await gate.open()
            let later = try await late.value
            #expect(try await store.endStep(id: step.id) == .applied)
            let sets = try await changeSets(store)
            let laterSet = try #require(sets.first { $0.objects.contains(later) })
            #expect(laterSet.author == "owner" && laterSet.turn == nil && laterSet.pin == nil)
            #expect(sets.filter { $0.turn == step.id }.count == 1)
        }
    }

    @Test func anotherTasksWriteAtTheSameTimeIsNotMarked() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            let started = StepGate()
            let done = StepGate()
            let other = Task {
                await started.wait()
                let id = try await store.createNote(title: "Owner", at: askEpoch)
                await done.open()
                return id
            }
            let halo = try await LocalStore.recordingStep(step) {
                await started.open()
                await done.wait()
                return try await store.createNote(title: "Halo", body: "Text", author: .agent, at: askEpoch)
            }
            let owner = try await other.value
            let sets = try await changeSets(store)
            let ownerSet = try #require(sets.first { $0.objects.contains(owner) })
            let haloSet = try #require(sets.first { $0.objects.contains(halo) })
            #expect(ownerSet.author == "owner" && ownerSet.turn == nil)
            #expect(haloSet.author == "agent" && haloSet.turn == step.id)
        }
    }

    @Test func anAgentStepIsPinnedForTwelveMonthsAndAnOwnerStepIsNot() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let reply = try await runningReply(store).reply
            let agent = AskStepWrite(replyID: reply, tool: "add_to_note")
            let owner = AskStepWrite(replyID: reply, tool: "save_person", author: .owner)
            for step in [agent, owner] {
                try await store.beginStep(step, at: askEpoch)
                _ = try await LocalStore.recordingStep(step) {
                    try await store.commitNote(
                        id: note, title: "Plan", body: "One\n\(step.tool)", author: step.author, at: askEpoch)
                }
                try await store.endStep(id: step.id)
            }
            let sets = try await changeSets(store)
            let agentSet = try #require(sets.first { $0.turn == agent.id })
            let ownerSet = try #require(sets.first { $0.turn == owner.id })
            #expect(agentSet.author == "agent" && agentSet.pin != nil)
            #expect(ownerSet.author == "owner" && ownerSet.pin == nil)
            #expect(try await store.steps(replyID: reply).map(\.ordinal) == [1, 2])
        }
    }

    /// Halo's step cannot record a note set as the owner's: the text would keep first-party labels (audit note 3). The
    /// same holds for a title alone, which a rename writes.
    @Test(arguments: [("Plan", "One\nTwo"), ("Moving plan", "One")])
    func anAgentStepRefusesANoteWriteMadeAsTheOwner(title: String, body: String) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, at: askEpoch)
            let before = try await changeSets(store).count
            await #expect(throws: StoreError.invalidJournal) {
                try await LocalStore.recordingStep(step) {
                    try await store.commitNote(
                        id: note, title: title, body: body, author: .owner, at: askEpoch + 1)
                }
            }
            #expect(try await store.noteBody(id: note) == "One")
            #expect(try await store.noteRecord(id: note)?.title == "Plan")
            #expect(try await changeSets(store).count == before)
            #expect(try await store.endStep(id: step.id) == nil)
        }
    }

    /// The step's item is the note its own write changed, never one the owner edited while it ran (doubt 3).
    @Test func theStepsItemIsNeverAnOwnerEditDuringIt() async throws {
        try await withAskStore { store, _ in
            let owners = try await store.createNote(title: "Mine", body: "One", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            try await store.commitNote(id: owners, title: "Mine", body: "One\nTwo", author: .owner, at: askEpoch + 1)
            let created = try await LocalStore.recordingStep(step) {
                let id = try await store.createNote(title: "Halo", body: "Milk", author: .agent, at: askEpoch + 2)
                // The owner edits again from another task (no step) before the step's second write.
                _ = try await Task.detached {
                    try await store.commitNote(
                        id: owners, title: "Mine", body: "One\nTwo\nThree", author: .owner, at: askEpoch + 3)
                }.value
                try await add(store, "Eggs", to: id, at: askEpoch + 4)
                return id
            }
            #expect(try await store.endStep(id: step.id) == .applied)
            let saved = try #require(try await store.steps(replyID: reply).first)
            #expect(saved.itemKind == "note" && saved.itemID == created)
            let sets = try await changeSets(store)
            let mine = sets.filter { $0.turn == step.id }
            #expect(mine.count == 2 && mine.allSatisfy { Set($0.objects) == [created] })
            #expect(sets.filter { $0.objects.contains(owners) }.allSatisfy { $0.author == "owner" && $0.turn == nil })
        }
    }

    /// A property's object id is a name of the owner's, not a row, so it never becomes the step's item (task 2.12).
    @Test func aPropertyIsNeverTheStepsItem() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "edit_note")
            try await store.beginStep(step, at: askEpoch)
            try await LocalStore.recordingStep(step) {
                _ = try await store.setPropertyType(name: "zanzibarkey", type: .number, at: askEpoch + 1)
            }
            #expect(try await store.endStep(id: step.id) == .applied)
            let saved = try #require(try await store.steps(replyID: reply).first)
            #expect(saved.itemKind == nil && saved.itemID == nil)
        }
    }

    /// Moving and trashing write no text, and their writers know only the owner: Halo's step takes them (slice 2).
    @Test func anAgentStepTakesAMoveAndTrash() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "move_to_trash")
            try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
            try await LocalStore.recordingStep(step) { try await store.trashNote(id: note, at: askEpoch + 1) }
            #expect(try await store.endStep(id: step.id) == .applied)
            #expect(try await changeSets(store).last?.author == "agent")
        }
    }

    /// A write that declines its own step while it writes a change set fails whole (mutant M6). The decline stands in
    /// for an erasure trigger that fires inside the write (code audit note 2: a step that trashes a meeting it cited).
    @Test func aStepDeclinedInsideAWriteWithAChangeFailsTheWrite() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            // A card keeps its call while it runs, so an erasure trigger declines it.
            try await store.saveStep(step, state: .proposed, arguments: #"{"title":"Halo"}"#, at: askEpoch)
            try await store.beginStep(step, at: askEpoch)
            let before = try await changeSets(store).count
            await #expect(throws: StoreError.conflict) {
                try await LocalStore.recordingStep(step) {
                    try await store.write { db in
                        _ = try Folders.create(
                            db, name: "Halo", parentID: nil, createdAt: StoreTime.string(from: askEpoch))
                        try db.execute(
                            sql: "UPDATE ask_reply SET meeting_inputs_erased = 1 WHERE id = ?", arguments: [reply])
                    }
                }
            }
            #expect(try await changeSets(store).count == before)
            #expect(try await store.folders().isEmpty)
            #expect(try await store.steps(replyID: reply).first?.state == .running)
        }
    }

    /// A write outside `write`'s transaction cannot be marked, so it refuses while a step is open, and works again
    /// once the step has closed.
    @Test func aWriteThatCannotBeMarkedRefusesWhileAStepIsOpen() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            try await LocalStore.recordingStep(step) {
                await #expect(throws: StoreError.invalidChat) { try await store.durableWrite { _ in 1 } }
                await #expect(throws: StoreError.invalidChat) { try await store.writeWithoutStep { _ in 1 } }
                await #expect(throws: StoreError.invalidChat) { _ = try await store.vaultExportGeneration() }
            }
            #expect(try await store.durableWrite { _ in 1 } == 1)
            #expect(try await store.writeWithoutStep { _ in 1 } == 1)
        }
    }

    enum Target: CaseIterable, Sendable { case meeting, dictation, folder, tag }

    /// Delete Now of the item a waiting card would change clears the card's call and declines it, for every kind
    /// that has a row of its own (run audit note: `ask_step_note_deleted` covered only notes).
    @Test(arguments: Target.allCases)
    func deletingTheTargetDeclinesAWaitingCard(_ target: Target) async throws {
        try await withIndexedStore { store, _ in
            func folder(_ name: String) async throws -> String {
                try await store.createFolder(name: name, parentID: nil, at: askEpoch)
                return try #require(try await store.folders().first { $0.name == name }).id
            }
            let other = try await folder("Keep")
            let (kind, id): (String, String)
            switch target {
            case .meeting: (kind, id) = ("meeting", try await store.call("Pier review"))
            case .dictation:
                (kind, id) = (
                    "dictation",
                    try await store.insertDictation(
                        rawText: "Pier review", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
                )
            case .folder:
                (kind, id) = ("folder", try await folder("Old"))
            case .tag:
                _ = try await store.createNote(title: "Plan", body: "#errand", at: askEpoch)
                (kind, id) = ("tag", try #require(try await store.tags().first { $0.path == "errand" }).id)
            }
            let reply = try await runningReply(store).reply
            let card = AskStepWrite(replyID: reply, tool: "rename")
            try await store.saveStep(
                card, state: .proposed, itemKind: kind, itemID: id, arguments: #"{"name":"Pier"}"#, at: askEpoch)
            let bystander = AskStepWrite(replyID: reply, tool: "rename")
            try await store.saveStep(
                bystander, state: .proposed, itemKind: "folder", itemID: other, arguments: #"{"name":"Kept"}"#,
                at: askEpoch)
            switch target {
            case .meeting: try await store.deleteMeetingNow(id: id)
            case .dictation: try await store.deleteDictation(id: id)
            case .folder: _ = try await store.deleteFolder(id: id, at: askEpoch + 10)
            case .tag:
                let note = try #require(try await store.noteID(forTitleKey: TitleKey.make("Plan")))
                try await store.commitNote(id: note, title: "Plan", body: "", author: .owner, at: askEpoch + 10)
            }
            let steps = try await store.steps(replyID: reply)
            let gone = try #require(steps.first { $0.id == card.id })
            #expect(gone.state == .declined && gone.arguments == nil)
            let kept = try #require(steps.first { $0.id == bystander.id })
            #expect(kept.state == .proposed && kept.arguments != nil)
        }
    }

    /// A step id that another reply's step holds is a conflict, not an SQLite constraint error.
    @Test func aStepIdTakenByAnotherReplyIsAConflict() async throws {
        try await withAskStore { store, _ in
            let first = try await runningReply(store, "First").reply
            let second = try await runningReply(store, "Second").reply
            let step = AskStepWrite(replyID: first, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            let copy = AskStepWrite(id: step.id, replyID: second, tool: "create_note")
            await #expect(throws: StoreError.conflict) { try await store.beginStep(copy, at: askEpoch) }
            await #expect(throws: StoreError.conflict) {
                try await store.saveStep(copy, state: .read, at: askEpoch)
            }
        }
    }

    @Test func aStepNeedsALiveReply() async throws {
        try await withAskStore { store, _ in
            await #expect(throws: StoreError.invalidChat) {
                try await store.beginStep(AskStepWrite(replyID: "gone", tool: "create_note"), at: askEpoch)
            }
            let reply = try await runningReply(store).reply
            try await erase(store, reply)
            await #expect(throws: StoreError.invalidChat) {
                try await store.beginStep(AskStepWrite(replyID: reply, tool: "create_note"), at: askEpoch)
            }
            await #expect(throws: StoreError.invalidChat) {
                try await store.saveStep(
                    AskStepWrite(replyID: reply, tool: "search_library"), state: .read, at: askEpoch)
            }
        }
    }

    /// Redact between `beginStep` and the write: what the reply read is gone, so nothing it read may be written.
    @Test func aReplyErasedAfterBeginStepRefusesTheWrite() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
            try await erase(store, reply)
            await #expect(throws: StoreError.invalidChat) {
                try await LocalStore.recordingStep(step) { try await add(store, "Two", to: note) }
            }
            #expect(try await store.noteBody(id: note) == "One")
            #expect(try await store.endStep(id: step.id) == nil)
        }
    }

    @Test func aStepIsUsedForOneCallOnly() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            try await LocalStore.recordingStep(step) {}
            await #expect(throws: StoreError.invalidChat) {
                try await LocalStore.recordingStep(step) {
                    try await store.createNote(title: "Unmarked", at: askEpoch)
                }
            }
            #expect(try await store.noteID(forTitleKey: TitleKey.make("Unmarked")) == nil)
        }
    }

    /// A card whose note is deleted while Do It runs: the trigger declines it and the write fails whole.
    @Test func aCardDeclinedDuringItsWriteFailsTheWrite() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let target = try await store.createNote(title: "Gone", body: "Soon", at: askEpoch)
            let chat = try await askChat(store, text: "Add two to Plan")
            let reply = try #require(chat.selectedPath().first?.reply?.id)
            let card = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.saveStep(
                card, state: .proposed, itemKind: "note", itemID: target, arguments: "{}", at: askEpoch)
            try await store.beginStep(card, at: askEpoch)
            try await store.deleteNoteNow(id: target)
            await #expect(throws: StoreError.conflict) {
                try await LocalStore.recordingStep(card) { try await add(store, "Two", to: note) }
            }
            #expect(try await store.noteBody(id: note) == "One")
            let declined = try #require(try await store.steps(replyID: reply).first)
            #expect(declined.state == .declined && declined.arguments == nil)
        }
    }

    @Test func saveStepKeepsArgumentsOnlyOnAWaitingCard() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            await #expect(throws: StoreError.invalidChat) {
                try await store.saveStep(
                    AskStepWrite(replyID: reply, tool: "search_library"), state: .read, arguments: "{}", at: askEpoch)
            }
            await #expect(throws: StoreError.invalidChat) {
                try await store.saveStep(
                    AskStepWrite(replyID: reply, tool: "create_note"), state: .applied, at: askEpoch)
            }
            try await store.saveStep(
                AskStepWrite(replyID: reply, tool: "search_library"), state: .read, at: askEpoch)
            try await store.saveStep(AskStepWrite(replyID: reply, tool: "rename"), state: .failed, at: askEpoch)
            let steps = try await store.steps(replyID: reply)
            #expect(steps.map(\.state) == [.read, .failed] && steps.allSatisfy { $0.undoState == nil })
        }
    }

    /// v47 on a library made at v46, which a release may ship first: replies keep their text, have no label, the v25
    /// rules still hold, and a named speaker stays.
    @Test(.timeLimit(.minutes(2))) func v47MigratesAPopulatedLibrary() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v46-meeting-speakers")
        try await old.open()
        #expect(try await old.migrationIdentifiers().last == "v46-meeting-speakers")
        let note = try await old.createNote(title: "Plan", body: "lineagekestrel", at: askEpoch)
        // v46 has no label column, so the reply is left as a quit leaves it.
        let (chat, _, reply) = try await runningReply(old, "Earlier")
        try await old.updateReplyText(id: reply, text: "Kept")
        let meeting = try await finishedMeeting(old, at: askEpoch, seconds: 2, state: .processing)
        try await old.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 0, endMs: 900, text: "hello", speaker: 0)],
            engine: "ultra", ms: 1)
        let speaker = try #require(try await old.meetingSpeakers(id: meeting).first?.id)
        _ = try await old.nameMeetingSpeakers(meetingID: meeting, names: [speaker: "Jon"], at: askEpoch)
        while try await old.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
        await old.close()

        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers().contains("v47-ask-steps"))
        #expect(try await store.meetingSpeakers(id: meeting).map(\.name) == ["Jon"])
        #expect(try await store.meetingSegments(id: meeting).map(\.speakerID) == [speaker])
        #expect(try await store.markInterruptedReplies(at: askEpoch) == 1)
        #expect(try await store.conversation(id: chat)?.selectedPath().first?.reply?.text == "Kept")
        let details = try #require(try await store.replyDetails(conversationID: chat).values.first)
        #expect(details.replyID == reply && details.taint == nil && details.steps == [])
        #expect(try await askCount(store, "ask_step") == 0)
        let (_, running) = try await readingReply(store, "lineagekestrel")
        try await store.commitNote(id: note, title: "Plan", body: "changed", author: .owner, at: askEpoch + 60)
        #expect(try await replyState(store, running).erased)
        await store.close()
    }
}

// MARK: Helpers shared by the step suites

/// A chat whose reply is still running, as an answer with tools has it.
func runningReply(_ store: LocalStore, _ prompt: String = "Make a note")
    async throws -> (chat: String, version: String, reply: String)
{
    let thread = AskThread.start(text: prompt, lookIn: askScope(), at: askEpoch)
    let version = try requireValue(thread.selectedPath().first)
    try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
    return (thread.id, version.id, try await store.beginReply(versionID: version.id, at: askEpoch))
}

/// A running reply that has read the indexed passage holding `word`.
func readingReply(_ store: LocalStore, _ word: String, meetings: Bool = false, prompt: String = "Question")
    async throws -> (chat: String, reply: String)
{
    while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
    let request = RetrievalLexicalQuery(query: .init(terms: [.init(text: word)]), notes: .all, meetings: meetings)
    let passage = try requireValue(try await store.retrievalLexicalPage(request).passages.first)
    let (chat, _, reply) = try await runningReply(store, prompt)
    try await store.registerAskRetrievalInputs(replyID: reply, citations: [1: passage.citation])
    try await store.updateReplyText(id: reply, text: "Partial")
    return (chat, reply)
}

/// Adds a line at the end of a note as Halo would, through `commitNotes`: the step's label covers the line break
/// before the line too (`AgentNoteText.Addition.inserted`).
@discardableResult
func add(
    _ store: LocalStore, _ line: String, to note: String, label: TaintLabel = .mixed, at time: Date = askEpoch + 30
) async throws -> String {
    let body = try requireValue(try await store.noteBody(id: note))
    let title = try await store.noteRecord(id: note)?.title
    let version = try await store.noteVersionID(id: note)
    let next = body + "\n" + line
    let start = body.utf16.count
    return try await store.commitNotes(
        [
            NoteEdit(
                id: note, expectedVersionID: version, title: title, body: next,
                runs: [TaintRun(start: start, end: next.utf16.count, label: label)])
        ], messageKey: "added-to-note", refs: .note(id: note), author: .agent, at: time)
}

struct StoredSet: Sendable {
    let id: String
    let author: String
    let turn: String?
    let pin: String?
    let key: String
    let state: String
    let objects: [String]
}

func changeSets(_ store: LocalStore) async throws -> [StoredSet] {
    try await store.withDatabase { db in
        try Row.fetchAll(
            db,
            sql: """
                SELECT id, author, turn_id, pin_until, message_key, undo_state,
                  (SELECT group_concat(object_id) FROM change_field WHERE change_set_id = change_set.id) AS objects
                FROM change_set ORDER BY seq
                """
        ).map { row in
            StoredSet(
                id: row["id"], author: row["author"], turn: row["turn_id"], pin: row["pin_until"],
                key: row["message_key"], state: row["undo_state"],
                objects: ((row["objects"] as String?) ?? "").split(separator: ",").map(String.init))
        }
    }
}

/// What a lineage trigger leaves of a reply.
func replyState(_ store: LocalStore, _ reply: String) async throws -> (text: String, state: String, erased: Bool) {
    try await store.withDatabase { db in
        let row = try requireValue(
            try Row.fetchOne(
                db, sql: "SELECT text, state, meeting_inputs_erased FROM ask_reply WHERE id = ?", arguments: [reply]))
        return (row["text"], row["state"], (row["meeting_inputs_erased"] as Int) == 1)
    }
}

/// Erases a reply as Redact does, without a meeting.
func erase(_ store: LocalStore, _ reply: String) async throws {
    try await store.withWrite { db in
        try db.execute(
            sql: "UPDATE ask_reply SET text = '', state = 'stopped', meeting_inputs_erased = 1 WHERE id = ?",
            arguments: [reply])
    }
}

private func pressed(_ store: LocalStore, _ card: AskStepWrite) async throws -> Bool {
    do {
        try await store.beginStep(card, at: askEpoch)
        return true
    } catch StoreError.conflict {
        return false
    }
}

/// Opens once; every waiter before and after goes on.
actor StepGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}
