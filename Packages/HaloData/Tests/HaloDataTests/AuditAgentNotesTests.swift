import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Independent audit of the step store (add-agent-tools 1.8 to 1.12). Attacks: erasures that must reach a step,
/// races between a step and the owner, Undo, quit and migration.
@Suite struct AuditAgentNotesTests {
    // MARK: Erasure

    /// Forget of a wish: only answers that repeat it go. A waiting card whose frozen call repeats it is such a copy.
    @Test func forgetOfAWishClearsAWaitingCardThatRepeatsIt() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Answer in \(token) words"
            let wish = try await store.save(words, kind: .preference, from: .typed(typed(words)))
            let read = try await store.openVersion(wish)
            let done = try await store.answer("Shall I save that?", reading: [read])
            let card = AskStepWrite(replyID: done.replyID, tool: "create_note")
            try await store.saveStep(
                card, state: .proposed, arguments: #"{"title":"Style","text":"\#(words)"}"#, at: askEpoch)
            try await store.forget(wish)
            let left = try await store.steps(replyID: done.replyID)
            #expect(left.first?.arguments == nil, "the card still holds the forgotten words")
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }

    /// The frozen call is JSON: an escaped letter does not hide the words, a running card is declined too, and a card
    /// that does not say them keeps its call.
    @Test func forgetOfAWishReadsTheCallsStringsNotItsJSON() async throws {
        try await withAskStore { store, _ in
            let token = memoryToken()
            let words = "Answer in \(token) words"
            let wish = try await store.save(words, kind: .preference, from: .typed(typed(words)))
            let read = try await store.openVersion(wish)
            let done = try await store.answer("Shall I save that?", reading: [read])
            let escaped = AskStepWrite(replyID: done.replyID, tool: "create_note")
            try await store.saveStep(
                escaped, state: .proposed, arguments: #"{"title":"Style","text":"\u0041nswer in \#(token) words"}"#,
                at: askEpoch)
            try await store.beginStep(escaped, at: askEpoch)
            let other = try await store.answer("Shall I note the plan?", reading: [])
            let kept = AskStepWrite(replyID: other.replyID, tool: "create_note")
            let keptCall = #"{"title":"Plan","text":"Pack boxes"}"#
            try await store.saveStep(kept, state: .proposed, arguments: keptCall, at: askEpoch)
            try await store.forget(wish)
            let left = try #require(try await store.steps(replyID: done.replyID).first)
            #expect(left.arguments == nil && left.state == .declined)
            let untouched = try #require(try await store.steps(replyID: other.replyID).first)
            #expect(untouched.arguments == keptCall && untouched.state == .proposed)
        }
    }

    /// The words in a key of the call (escaped, so the raw JSON does not hold them) and the words split over two
    /// fields, read in their written order, decline the card; the same two fields in the other order do not say them.
    @Test(arguments: [
        (#"{"\u0041nswer in TOKEN words":"x"}"#, true),
        (#"{"title":"Answer in","text":"TOKEN words"}"#, true),
        (#"{"title":"TOKEN words","text":"Answer in"}"#, false),
    ])
    func forgetOfAWishReadsKeysAndFieldsInOrder(_ template: String, _ declines: Bool) async throws {
        try await withAskStore { store, _ in
            let token = memoryToken()
            let words = "Answer in \(token) words"
            let wish = try await store.save(words, kind: .preference, from: .typed(typed(words)))
            let read = try await store.openVersion(wish)
            let done = try await store.answer("Shall I save that?", reading: [read])
            let step = AskStepWrite(replyID: done.replyID, tool: "create_note")
            let call = template.replacingOccurrences(of: "TOKEN", with: token)
            try await store.saveStep(step, state: .proposed, arguments: call, at: askEpoch)
            try await store.forget(wish)
            let left = try #require(try await store.steps(replyID: done.replyID).first)
            #expect(declines ? left.arguments == nil && left.state == .declined : left.arguments == call)
        }
    }

    /// Control: a fact clears every answer that read it, and with it the card.
    @Test func forgetOfAFactClearsAWaitingCardOfAnAnswerThatReadIt() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let fact = try await store.tell("Jon leads \(token)")
            let read = try await store.openVersion(fact)
            let done = try await store.answer("Shall I note it?", reading: [read])
            let card = AskStepWrite(replyID: done.replyID, tool: "create_note")
            try await store.saveStep(
                card, state: .proposed, arguments: #"{"text":"Jon leads \#(token)"}"#, at: askEpoch)
            try await store.forget(fact)
            let left = try #require(try await store.steps(replyID: done.replyID).first)
            #expect(left.arguments == nil && left.state == .declined)
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }

    /// `ask_step_source_removed` alone: a cited dictation deleted, the reply not erased.
    @Test func aDeletedCitedDictationDeclinesAWaitingCard() async throws {
        try await withAskStore { store, _ in
            let token = "auditdict\(UUID().uuidString.prefix(6).lowercased())"
            let thread = AskThread.start(text: "question", lookIn: askScope(), at: askEpoch)
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
            let dictation = try await store.insertDictation(
                rawText: token, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            try await store.finishReply(
                id: reply, state: .done, text: "Shall I add it?", modelID: nil, durationMs: 1,
                sources: [AskSourceRecord(number: 1, kind: "dictation", itemID: dictation, excerpt: token)],
                at: askEpoch)
            try await store.saveStep(
                AskStepWrite(replyID: reply, tool: "create_note"), state: .proposed,
                arguments: #"{"text":"\#(token)"}"#, at: askEpoch)
            try await store.deleteDictationNow(id: dictation)
            #expect(try await replyState(store, reply).erased == false)
            let left = try #require(try await store.steps(replyID: reply).first)
            #expect(left.state == .declined && left.arguments == nil)
            #expect(try await textHit(store, token: token) == nil)
        }
    }

    /// D7's purge rule for meetings without v18's binding: a reply that read a meeting only through the index, then
    /// Delete Now while a step runs.
    @Test(.timeLimit(.minutes(2))) func deleteNowOfAMeetingReadThroughTheIndexErasesWhileAStepRuns() async throws {
        try await withAskStore { store, _ in
            let meeting = try await store.call("auditheron agreed")
            let (_, reply) = try await readingReply(store, "auditheron", meetings: true)
            try await store.beginStep(AskStepWrite(replyID: reply, tool: "create_note"), at: askEpoch)
            try await store.deleteMeetingNow(id: meeting)
            #expect(try await replyState(store, reply).erased)
        }
    }

    /// Redact while a step runs, for a reply bound only through the index (no `ask_reply_meeting_input`).
    @Test(.timeLimit(.minutes(2))) func redactOfAMeetingReadThroughTheIndexErasesWhileAStepRuns() async throws {
        try await withAskStore { store, _ in
            let meeting = try await store.call("auditcrane agreed")
            let (_, reply) = try await readingReply(store, "auditcrane", meetings: true)
            try await store.beginStep(AskStepWrite(replyID: reply, tool: "create_note"), at: askEpoch)
            let segment = try #require(try await store.meetingSegments(id: meeting).first)
            try await store.redactMeetingSegment(meetingID: meeting, segmentID: segment.id)
            #expect(
                try await replyState(store, reply).erased, "index-only reader keeps redacted words while a step runs")
        }
    }

    // MARK: Lineage through the step's own write

    /// The second write of one step edits a note the reply read: `open` must set `running` again.
    @Test(.timeLimit(.minutes(2))) func theSecondWriteOfAStepKeepsTheReplyThatReadItsNote() async throws {
        try await withAskStore { store, _ in
            let other = try await store.createNote(title: "Other", body: "Plain", at: askEpoch)
            let note = try await store.createNote(title: "Plan", body: "auditplover", at: askEpoch)
            let (_, reply) = try await readingReply(store, "auditplover")
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, at: askEpoch)
            try await LocalStore.recordingStep(step) {
                try await add(store, "First", to: other)
                try await add(store, "Second", to: note, at: askEpoch + 40)
            }
            #expect(try await store.endStep(id: step.id) == .applied)
            let kept = try await replyState(store, reply)
            #expect(kept.text == "Partial" && !kept.erased)
            #expect(try await changeSets(store).filter { $0.turn == step.id }.count == 2)
        }
    }

    /// The running condition also covers the citations of the second trigger.
    @Test(.timeLimit(.minutes(2)), arguments: [true, false])
    func aRunningStepKeepsTheCitationOfANoteItEdits(running: Bool) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "auditsnipe", at: askEpoch)
            let (_, reply) = try await readingReply(store, "auditsnipe")
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            if running {
                try await store.beginStep(step, at: askEpoch)
                try await LocalStore.recordingStep(step) { try await add(store, "More", to: note, at: askEpoch + 60) }
            } else {
                try await add(store, "More", to: note, at: askEpoch + 60)
            }
            let removed = try await store.withDatabase { db in
                try Bool.fetchOne(
                    db, sql: "SELECT excerpt_removed FROM ask_source WHERE reply_id = ?", arguments: [reply])
            }
            #expect(removed == !running)
        }
    }

    /// A card that was never pressed cannot write.
    @Test func recordingStepOnAWaitingCardWithoutDoItWritesNothing() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let chat = try await askChat(store, text: "Add two to Plan")
            let reply = try #require(chat.selectedPath().first?.reply?.id)
            let card = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.saveStep(
                card, state: .proposed, itemKind: "note", itemID: note, arguments: "{}", at: askEpoch)
            await #expect(throws: StoreError.conflict) {
                try await LocalStore.recordingStep(card) { try await add(store, "Two", to: note) }
            }
            #expect(try await store.noteBody(id: note) == "One")
            #expect(try await store.steps(replyID: reply).first?.state == .proposed)
        }
    }

    /// A step write that adds no change set but whose own trigger declines the card fails whole.
    @Test func aWriteWithoutAChangeSetThatDeclinesItsCardFails() async throws {
        try await withAskStore { store, _ in
            let target = try await store.createNote(title: "Gone", body: "Soon", at: askEpoch)
            let chat = try await askChat(store, text: "Delete Gone")
            let reply = try #require(chat.selectedPath().first?.reply?.id)
            let card = AskStepWrite(replyID: reply, tool: "trash_note")
            try await store.saveStep(
                card, state: .proposed, itemKind: "note", itemID: target, arguments: "{}", at: askEpoch)
            try await store.beginStep(card, at: askEpoch)
            await #expect(throws: StoreError.conflict) {
                try await LocalStore.recordingStep(card) { try await store.deleteNoteNow(id: target) }
            }
            #expect(try await store.noteBody(id: target) == "Soon")
        }
    }

    // MARK: Races

    /// Many owner writes at once with a step that writes three times: only the step's three sets are Halo's.
    @Test(.timeLimit(.minutes(2))) func ownerWritesDuringAStepAreNeverMarked() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            let owners = (0..<12).map { index in
                Task { try await store.createNote(title: "Owner \(index)", body: "Mine", at: askEpoch) }
            }
            let halo = try await LocalStore.recordingStep(step) {
                var ids: [String] = []
                for index in 0..<3 {
                    ids.append(
                        try await store.createNote(
                            title: "Halo \(index)", body: "Text", author: .agent, at: askEpoch))
                    await Task.yield()
                }
                return ids
            }
            var ownerIDs: [String] = []
            for task in owners { ownerIDs.append(try await task.value) }
            try await store.endStep(id: step.id)
            let sets = try await changeSets(store)
            let marked = sets.filter { $0.turn == step.id }
            #expect(Set(marked.flatMap(\.objects)) == Set(halo))
            #expect(marked.allSatisfy { $0.author == "agent" })
            for id in ownerIDs {
                let set = try #require(sets.first { $0.objects.contains(id) })
                #expect(set.author == "owner" && set.turn == nil)
            }
        }
    }

    /// Undo and an owner edit at the same moment: never an empty untitled note, never lost owner text.
    @Test(.timeLimit(.minutes(2)), arguments: 0..<6)
    func undoStepRacingAnOwnerEditLeavesNoEmptyNote(_ round: Int) async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            let note = try await LocalStore.recordingStep(step) {
                try await store.createNote(
                    title: "Race \(round)", body: "1. Pack",
                    runs: [TaintRun(start: 0, end: 7, label: .mixed)], author: .agent, at: askEpoch)
            }
            try await store.endStep(id: step.id)
            async let undo = store.undoStep(id: step.id, at: askEpoch + 60)
            async let edit: String? = try? await store.commitNote(
                id: note, title: "Race \(round)", body: "Call Jon\n1. Pack", author: .owner, at: askEpoch + 60)
            _ = try await undo
            let edited = await edit
            let record = try #require(try await store.noteRecord(id: note))
            let body = try await store.noteBody(id: note) ?? ""
            if record.isTrashed {
                #expect(body == "1. Pack" || body == "Call Jon\n1. Pack")
            } else {
                #expect(record.title == "Race \(round)")
                #expect(edited == nil || body.contains("Call Jon"))
            }
        }
    }

    /// "Add milk to today's note" when there is none: one step creates the note, then adds to it. Undo of that card
    /// (spec "Undo of a new note") must leave no empty note.
    @Test func undoOfAStepThatCreatedAndThenAddedLeavesNoEmptyNote() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, at: askEpoch)
            let note = try await LocalStore.recordingStep(step) {
                let id = try await store.createNote(
                    title: "Today", body: "", author: .agent, at: askEpoch)
                try await add(store, "Milk", to: id)
                return id
            }
            #expect(try await store.endStep(id: step.id) == .applied)
            #expect(try await changeSets(store).filter { $0.turn == step.id }.count == 2)
            _ = try await store.undoStep(id: step.id, at: askEpoch + 60)
            let record = try #require(try await store.noteRecord(id: note))
            let body = try await store.noteBody(id: note) ?? ""
            #expect(record.isTrashed || !body.isEmpty, "an empty titled note stays after Undo: body=\(body)")
        }
    }

    /// The same with text in the created note: Undo of the whole step should trash it, as nobody else changed it.
    @Test func undoOfAStepThatCreatedAndThenAddedTrashesTheNote() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            let note = try await LocalStore.recordingStep(step) {
                let id = try await store.createNote(
                    title: "Trip", body: "1. Pack", runs: [TaintRun(start: 0, end: 7, label: .mixed)],
                    author: .agent, at: askEpoch)
                try await add(store, "2. Move", to: id)
                return id
            }
            try await store.endStep(id: step.id)
            _ = try await store.undoStep(id: step.id, at: askEpoch + 60)
            let record = try #require(try await store.noteRecord(id: note))
            let body = try await store.noteBody(id: note) ?? ""
            #expect(record.isTrashed, "not trashed: title=\(record.title ?? "nil") body=\(body)")
        }
    }

    /// Delete Now of a note a step created, then Undo: nothing comes back.
    @Test func undoStepAfterDeleteNowOfItsNoteBringsNothingBack() async throws {
        try await withAskStore { store, fixture in
            let token = "auditpurge\(UUID().uuidString.prefix(6).lowercased())"
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            let note = try await LocalStore.recordingStep(step) {
                try await store.createNote(title: "Gone", body: token, author: .agent, at: askEpoch)
            }
            try await store.endStep(id: step.id)
            try await store.deleteNoteNow(id: note)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 60)
            #expect(results.allSatisfy { $0.state != .undone })
            #expect(try await store.noteRecord(id: note) == nil)
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }

    /// Remove History after a step added a line the owner then changed: Undo writes no removed text back.
    @Test func undoStepAfterRemoveHistoryWritesNoRemovedText() async throws {
        try await withAskStore { store, fixture in
            let token = "audithist\(UUID().uuidString.prefix(6).lowercased())"
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
            try await LocalStore.recordingStep(step) { try await add(store, token, to: note) }
            try await store.endStep(id: step.id)
            try await store.commitNote(id: note, title: "Plan", body: "Rewritten", author: .owner, at: askEpoch + 60)
            try await store.removeNoteHistory(id: note)
            _ = try? await store.undoStep(id: step.id, at: askEpoch + 90)
            #expect(try await store.noteBody(id: note)?.contains(token) == false)
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }

    // MARK: Quit

    /// Quit after the write committed, before `endStep`: the card and its Undo are there at the next start.
    @Test func aQuitAfterTheWriteKeepsTheAppliedStep() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let reply = try await runningReply(store).reply
        let step = AskStepWrite(replyID: reply, tool: "create_note")
        try await store.beginStep(step, at: askEpoch)
        let note = try await LocalStore.recordingStep(step) {
            try await store.createNote(title: "Kept", body: "Boxes", author: .agent, at: askEpoch)
        }
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        try await reopened.markInterruptedReplies(at: askEpoch)
        let left = try #require(try await reopened.steps(replyID: reply).first)
        #expect(left.state == .applied && left.undoState == .available && left.itemID == note)
        #expect(try await reopened.undoStep(id: step.id, at: askEpoch + 60).map(\.state) == [.undone])
        #expect(try await reopened.noteRecord(id: note)?.isTrashed == true)
        await reopened.close()
    }

    // MARK: Migration

    /// v44 to v47 on a library that the v44 code built (`AuditV44Seed` at 9fbaa4d93, `AUDIT_V44_DIR`): no row lost,
    /// the schema is sound, and the lineage rules hold for replies without a step.
    @Test(.timeLimit(.minutes(3))) func v47KeepsEveryRowOfALibraryTheV44CodeBuilt() async throws {
        guard let dir = ProcessInfo.processInfo.environment["AUDIT_V44_DIR"] else { return }
        let support = URL(filePath: dir, directoryHint: .isDirectory)
        let seed = try JSONDecoder().decode(
            [String: String].self, from: Data(contentsOf: support.appending(path: "audit-seed.json")))
        let root = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev")
        let keys = MemoryKeyStore()
        await keys.saveDatabaseKey(try #require(Data(base64Encoded: seed["database"] ?? "")))
        await keys.saveAudioKey(try #require(Data(base64Encoded: seed["audio"] ?? "")))
        if let recovery = Data(base64Encoded: seed["recovery"] ?? ""), !recovery.isEmpty {
            await keys.saveRecoverySecret(recovery)
        }
        let old = LocalStore(root: root, keys: keys, migrationTarget: "v44-agent-memory")
        try await old.open()
        #expect(try await old.migrationIdentifiers().last == "v44-agent-memory")
        let before = try await tableCounts(old)
        await old.close()

        let store = LocalStore(root: root, keys: keys, migrationTarget: "v47-ask-steps")
        try await store.open()
        #expect(try await store.migrationIdentifiers().last == "v47-ask-steps")
        let after = try await tableCounts(store)
        for (table, count) in before where table != "grdb_migrations" {
            #expect(after[table] == count, "rows of \(table)")
        }
        #expect(after["grdb_migrations"] == (before["grdb_migrations"] ?? 0) + 2)
        #expect(Set(after.keys).subtracting(before.keys) == ["ask_step", "meeting_speaker"])
        let checks = try await store.withDatabase { db in
            (
                try String.fetchAll(db, sql: "PRAGMA integrity_check"),
                try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").count,
                try String.fetchAll(
                    db, sql: "SELECT name FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'ask_%' ORDER BY name"
                ),
                try Int.fetchOne(db, sql: "SELECT count(*) FROM ask_reply WHERE taint IS NOT NULL") ?? -1
            )
        }
        #expect(checks.0 == ["ok"] && checks.1 == 0 && checks.3 == 0)
        for trigger in [
            "ask_retrieval_chunk_deleted", "ask_retrieval_note_changed", "ask_step_note_deleted",
            "ask_step_reply_erased", "ask_step_source_removed", "ask_step_meeting_deleted",
            "ask_step_dictation_deleted",
            "ask_step_folder_deleted", "ask_step_tag_deleted",
        ] {
            #expect(checks.2.contains(trigger), "\(trigger)")
        }
        let running = try #require(seed["running"])
        let settled = try #require(seed["settled"])
        let note = try #require(seed["note"])
        let meeting = try #require(seed["meeting"])
        #expect(try await replyState(store, running).text == "Partial")
        #expect(try await replyState(store, settled).text == "It says two.")
        // A step on the settled reply works on the migrated library.
        try await store.saveStep(
            AskStepWrite(replyID: settled, tool: "add_to_note"), state: .proposed, itemKind: "note", itemID: note,
            arguments: #"{"text":"auditwren"}"#, at: askEpoch + 30)
        // The meeting reply read before v47 still ends with a Trash of its meeting, no step running.
        try await store.trashMeeting(id: meeting, at: askEpoch + 60)
        #expect(try await replyState(store, running).erased)
        // The settled reply that read an earlier version is erased by Remove History, and its card with it.
        try await store.commitNote(id: note, title: "Plan", body: "auditwren three", author: .owner, at: askEpoch + 70)
        #expect(try await replyState(store, settled).erased == false)
        try await store.removeNoteHistory(id: note)
        #expect(try await replyState(store, settled).erased)
        #expect(try await store.steps(replyID: settled).first?.arguments == nil)
        await store.close()
    }
}

private func tableCounts(_ store: LocalStore) async throws -> [String: Int] {
    try await store.withDatabase { db in
        var counts: [String: Int] = [:]
        for table in try String.fetchAll(
            db,
            sql: """
                SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
                  AND sql NOT LIKE 'CREATE VIRTUAL%' AND name NOT LIKE '%_fts%' AND name NOT LIKE '%vec%'
                """)
        {
            counts[table] = try Int.fetchOne(db, sql: "SELECT count(*) FROM \"\(table)\"") ?? -1
        }
        return counts
    }
}
