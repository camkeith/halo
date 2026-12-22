import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The steps that edit, organize, trash and save (add-agent-tools D6 to D8, slices 2 and 3): one Undo each, honest
/// labels, live names on the card, and cards that close for good.
@Suite struct AskCardStoreTests {
    /// Runs one step of `reply` as the app does, and returns its id.
    @discardableResult
    private func step(
        _ store: LocalStore, _ reply: String, _ tool: AgentToolName, item: AgentItem? = nil, count: Int = 1,
        author: ChangeAuthor = .agent, _ body: () async throws -> Void
    ) async throws -> String {
        let step = AskStepWrite(replyID: reply, tool: tool.rawValue, author: author)
        try await store.beginStep(step, itemKind: item?.kind, itemID: item?.id, itemCount: count, at: askEpoch)
        try await LocalStore.recordingStep(step) { try await body() }
        #expect(try await store.endStep(id: step.id) == .applied)
        return step.id
    }

    private func note(_ store: LocalStore, _ title: String, _ body: String = "One") async throws -> String {
        try await store.createNote(title: title, body: body, at: askEpoch)
    }

    private func folder(_ store: LocalStore, _ name: String) async throws -> String {
        try await store.createFolder(name: name, parentID: nil, at: askEpoch)
        return try #require(try await store.folders().first { $0.name == name }).id
    }

    private func card(_ store: LocalStore, _ reply: String, _ id: String) async throws -> AskChangeRecord {
        try #require(try await store.askChanges(replyID: reply).first { $0.id == id })
    }

    private func edit(
        _ store: LocalStore, _ note: String, title: String? = nil, body: String, added: NoteEdit.AgentWords,
        key: String = "edited-note", at time: Date = askEpoch + 30
    ) async throws {
        let record = try requireValue(try await store.noteRecord(id: note))
        try await store.commitNotes(
            [
                NoteEdit(
                    id: note, expectedVersionID: record.versionID, title: title ?? record.title, body: body,
                    added: added)
            ], messageKey: key, refs: .note(id: note), author: .agent, at: time)
    }

    // MARK: Labels

    /// The replaced passage is Halo's whole, also the letters it shares with the old words; the rest stays the owner's.
    @Test func anEditLabelsItsWholePassageAndUndoPutsTheOldWordsBack() async throws {
        try await withAskStore { store, _ in
            let id = try await note(store, "Plan", "Movers on Monday\nBoxes")
            let reply = try await runningReply(store).reply
            let change = try AgentNoteText.replacing("Monday", with: "Sunday", in: "Movers on Monday\nBoxes")
            let edited = try await step(store, reply, .editNote, item: .init(kind: "note", id: id)) {
                try await edit(store, id, body: change.body, added: .init(label: .mixed, range: change.written))
            }
            #expect(try await store.noteTaintRuns(id: id) == [TaintRun(start: 10, end: 16, label: .mixed)])
            let shown = try await card(store, reply, edited)
            #expect(shown.before == "Movers on Monday\nBoxes" && shown.after == "Movers on Sunday\nBoxes")
            #expect(shown.details.items == [.init(kind: "note", name: "Plan")])
            #expect(try await store.undoStep(id: edited, at: askEpoch + 60).map(\.state) == [.undone])
            #expect(try await store.noteBody(id: id) == "Movers on Monday\nBoxes")
            #expect(try await store.noteTaintRuns(id: id).isEmpty)
        }
    }

    /// A passage beside a clipping that begins with the same letters: the clipping keeps its label to the letter, and the
    /// new words get theirs. A passage inside the clipping gives the new words the clipping's label.
    @Test func anEditNeverLowersALabel() async throws {
        try await withAskStore { store, _ in
            let clipping = "abab from the web"
            let id = try await store.createNote(
                title: "Plan", body: "ab" + clipping, runs: [TaintRun(start: 2, end: 19, label: .thirdParty)],
                at: askEpoch)
            let reply = try await runningReply(store).reply
            try await step(store, reply, .editNote, item: .init(kind: "note", id: id)) {
                try await edit(store, id, body: "abab" + clipping, added: .init(label: .mixed, range: 0..<4))
            }
            #expect(
                try await store.noteTaintRuns(id: id) == [
                    TaintRun(start: 0, end: 4, label: .mixed), TaintRun(start: 4, end: 21, label: .thirdParty),
                ])
            try await step(store, reply, .editNote, item: .init(kind: "note", id: id)) {
                try await edit(
                    store, id, body: "abababab from a web", added: .init(label: .mixed, range: 14..<15),
                    at: askEpoch + 40)
            }
            #expect(
                try await store.noteTaintRuns(id: id) == [
                    TaintRun(start: 0, end: 4, label: .mixed), TaintRun(start: 4, end: 19, label: .thirdParty),
                ])
        }
    }

    /// The new name in the links of other notes is the owner's word or was approved, so it does not make those notes
    /// outside text (D7). One Undo takes the title and every link back.
    @Test func aRenameKeepsTheLinksFirstPartyAndIsOneUndo() async throws {
        try await withAskStore { store, _ in
            let id = try await note(store, "Test plan", "Boxes")
            let clip = "See [[Test plan]] and this clipping"
            let link = try await store.createNote(
                title: "Links", body: clip, runs: [TaintRun(start: 18, end: 35, label: .thirdParty)], at: askEpoch)
            let reply = try await runningReply(store).reply
            let renamed = try await step(store, reply, .rename, item: .init(kind: "note", id: id)) {
                let (a, b) = (try await store.noteVersionID(id: id), try await store.noteVersionID(id: link))
                try await store.commitNotes(
                    [
                        NoteEdit(
                            id: id, expectedVersionID: a, title: "Moving plan", body: "Boxes",
                            added: .init(label: .firstParty)),
                        NoteEdit(
                            id: link, expectedVersionID: b, title: "Links",
                            body: "See [[Moving plan]] and this clipping", added: .init(label: .firstParty)),
                    ], messageKey: "renamed-note", refs: .note(id: id), author: .agent, at: askEpoch + 30)
            }
            #expect(try await store.noteTaintRuns(id: link) == [TaintRun(start: 20, end: 37, label: .thirdParty)])
            let shown = try await card(store, reply, renamed)
            #expect(shown.details.renamedFrom == "Test plan" && shown.details.renamedTo == "Moving plan")
            #expect(shown.before == nil && shown.after == nil)
            #expect(Set(try await store.askStepItems(id: renamed).map(\.id)) == [id, link])
            #expect(try await store.undoStep(id: renamed, at: askEpoch + 60).map(\.state) == [.undone])
            #expect(try await store.noteRecord(id: id)?.title == "Test plan")
            #expect(try await store.noteBody(id: link) == clip)
        }
    }

    /// Without the owner's word, first-party text from Halo is refused, and so is Halo's label on the owner's save.
    @Test func onlyAskUsesItsOwnWayToLabel() async throws {
        try await withAskStore { store, _ in
            let id = try await note(store, "Plan")
            let version = try await store.noteVersionID(id: id)
            func commit(_ author: ChangeAuthor, _ added: NoteEdit.AgentWords, runs: [TaintRun]? = nil) async throws {
                try await store.commitNotes(
                    [
                        NoteEdit(
                            id: id, expectedVersionID: version, title: "Plan", body: "One two", runs: runs,
                            added: added)
                    ], messageKey: "edited-note", refs: .note(id: id), author: author, at: askEpoch + 1)
            }
            await #expect(throws: StoreError.invalidJournal) { try await commit(.owner, .init(label: .mixed)) }
            await #expect(throws: StoreError.invalidJournal) {
                try await commit(.agent, .init(label: .mixed), runs: [TaintRun(start: 3, end: 7, label: .mixed)])
            }
            // A range past the end, and one that leaves out a part that changed.
            for range in [0..<8, 0..<3, 4..<5] {
                await #expect(throws: StoreError.invalidJournal) {
                    try await commit(.agent, .init(label: .mixed, range: range))
                }
            }
            #expect(try await store.noteBody(id: id) == "One")
        }
    }

    // MARK: Folders, tags and Trash

    /// A folder made and filled by one call goes with one Undo (task 2.3).
    @Test func aFolderMadeAndFilledIsOneUndo() async throws {
        try await withAskStore { store, _ in
            let old = try await folder(store, "Old")
            let first = try await store.createNote(title: "First", body: "One", folderID: old, at: askEpoch)
            let second = try await note(store, "Second")
            let reply = try await runningReply(store).reply
            let moved = try await step(store, reply, .moveNotes, item: .init(kind: "note", id: first), count: 2) {
                try await store.createFolder(name: "Moving", parentID: nil, at: askEpoch + 10)
                let new = try #require(try await store.folders().first { $0.name == "Moving" }).id
                try await store.fileNotes(ids: [first, second], folderID: new, at: askEpoch + 11)
            }
            let shown = try await card(store, reply, moved)
            #expect(shown.details.folder == "Moving" && shown.step.itemCount == 2)
            #expect(Set(shown.details.items.map(\.name)) == ["First", "Second"])
            let sets = try await changeSets(store).filter { $0.turn == moved }
            #expect(sets.map(\.key) == ["created-folder", "filed-notes"] && sets.allSatisfy { $0.author == "agent" })
            #expect(try await store.undoStep(id: moved, at: askEpoch + 60).map(\.state) == [.undone, .undone])
            #expect(try await store.folders().map(\.name) == ["Old"])
            #expect(try await store.noteRecord(id: first)?.folderID == old)
            #expect(try await store.noteRecord(id: second)?.folderID == nil)
        }
    }

    /// The owner filed another note there since, so the folder stays; the moved notes go back.
    @Test func aFolderTheOwnerUsedSinceStays() async throws {
        try await withAskStore { store, _ in
            let first = try await note(store, "First")
            let mine = try await note(store, "Mine")
            let reply = try await runningReply(store).reply
            let moved = try await step(store, reply, .moveNotes, item: .init(kind: "note", id: first)) {
                try await store.createFolder(name: "Moving", parentID: nil, at: askEpoch + 10)
                let new = try #require(try await store.folders().first).id
                try await store.fileNotes(ids: [first], folderID: new, at: askEpoch + 11)
            }
            let new = try #require(try await store.folders().first).id
            try await store.fileNotes(ids: [mine], folderID: new, at: askEpoch + 20)
            _ = try await store.undoStep(id: moved, at: askEpoch + 60)
            #expect(try await store.noteRecord(id: first)?.folderID == nil)
            #expect(try await store.noteRecord(id: mine)?.folderID == new)
        }
    }

    @Test func everyKindGoesToTrashAndComesBackWithOneUndo() async throws {
        try await withIndexedStore { store, _ in
            let id = try await note(store, "Plan")
            let meeting = try await store.call("Pier review")
            let dictation = try await store.insertDictation(
                rawText: "Buy lamps\nand rope", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let other = try await runningReply(store, "Another chat").chat
            let reply = try await runningReply(store).reply
            let trashed = try await step(store, reply, .moveToTrash, item: .init(kind: "note", id: id), count: 4) {
                try await store.trashNote(id: id, at: askEpoch + 10)
                try await store.trashMeeting(id: meeting, at: askEpoch + 10)
                _ = try await store.trashDictations(ids: [dictation], at: askEpoch + 10)
                try await store.trashConversation(id: other, at: askEpoch + 10)
            }
            let shown = try await card(store, reply, trashed)
            #expect(shown.isTrashed && shown.details.items.map(\.kind) == ["note", "meeting", "dictation", "chat"])
            #expect(shown.details.items[0].name == "Plan" && shown.details.items[2].name == "Buy lamps")
            #expect(try await store.undoStep(id: trashed, at: askEpoch + 60).allSatisfy { $0.state == .undone })
            #expect(try await store.noteRecord(id: id)?.isTrashed == false)
            #expect(try await store.meeting(id: meeting)?.trashedAt == nil)
            #expect(try await store.trashRows().isEmpty)
        }
    }

    /// Several tags are several sets of one step, and one Undo.
    @Test func severalTagsAreOneUndo() async throws {
        try await withIndexedStore { store, _ in
            let id = try await note(store, "Plan", "#old text")
            let reply = try await runningReply(store).reply
            func tagged(_ body: String, _ key: String, _ path: String, at time: Date) async throws {
                let version = try await store.noteVersionID(id: id)
                try await store.commitNotes(
                    [
                        NoteEdit(
                            id: id, expectedVersionID: version, title: "Plan", body: body, added: .init(label: .mixed))
                    ], messageKey: key, refs: .tag(path: path, count: 1), author: .agent, at: time)
            }
            let step = try await step(store, reply, .tagNotes, item: .init(kind: "note", id: id)) {
                try await tagged("#old #house text", "tagged-notes", "house", at: askEpoch + 10)
                try await tagged("#old #house #moving text", "tagged-notes", "moving", at: askEpoch + 11)
            }
            let shown = try await card(store, reply, step)
            #expect(shown.details.addedTags == ["house", "moving"] && shown.details.removedTags.isEmpty)
            #expect(shown.before == "#old text" && shown.after == "#old #house #moving text")
            #expect(try await store.undoStep(id: step, at: askEpoch + 60).allSatisfy { $0.state == .undone })
            #expect(try await store.noteBody(id: id) == "#old text")
        }
    }

    /// The owner changed the line that two sets of the step wrote: nothing is undone. An edit of another line does not
    /// matter.
    @Test(arguments: [true, false]) func severalTagsFollowTheOwnersLaterEdit(sameLine: Bool) async throws {
        try await withIndexedStore { store, _ in
            let id = try await note(store, "Plan", "#old text\nMine")
            let reply = try await runningReply(store).reply
            let step = try await step(store, reply, .tagNotes, item: .init(kind: "note", id: id)) {
                for (body, path, second) in [
                    ("#old #house text\nMine", "house", 10.0), ("#old #house #moving text\nMine", "moving", 11),
                ] {
                    let version = try await store.noteVersionID(id: id)
                    try await store.commitNotes(
                        [
                            NoteEdit(
                                id: id, expectedVersionID: version, title: "Plan", body: body,
                                added: .init(label: .mixed))
                        ], messageKey: "tagged-notes", refs: .tag(path: path, count: 1), author: .agent,
                        at: askEpoch + second)
                }
            }
            let edited = sameLine ? "#old #house #boxes text\nMine" : "#old #house #moving text\nMine too"
            try await store.commitNote(id: id, title: "Plan", body: edited, author: .owner, at: askEpoch + 20)
            let results = try await store.undoStep(id: step, at: askEpoch + 60)
            #expect(results.allSatisfy { $0.state == (sameLine ? .available : .undone) } && results.count == 2)
            #expect(try await store.noteBody(id: id) == (sameLine ? edited : "#old text\nMine too"))
        }
    }

    // MARK: Waiting cards

    private func propose(
        _ store: LocalStore, _ reply: String, _ change: AgentChange, since: Int? = nil
    ) async throws -> AskStepWrite {
        let step = AskStepWrite(replyID: reply, tool: change.tool.rawValue)
        let position = try await store.journalPosition()
        let proposal = AgentProposal(change: change, since: since ?? position, hasReadOutsideText: true)
        try await store.saveStep(
            step, state: .proposed, itemKind: change.stepItem?.kind, itemID: change.stepItem?.id,
            itemCount: max(1, change.items.count), arguments: try proposal.encoded(), at: askEpoch)
        return step
    }

    @Test func aWaitingCardNamesItsItemsAsTheyAreNow() async throws {
        try await withAskStore { store, _ in
            let first = try await note(store, "First", "Movers on Monday")
            let second = try await note(store, "Second")
            let old = try await folder(store, "Old")
            let reply = try await runningReply(store).reply
            let edit = try await propose(store, reply, .edit(note: first, find: "Monday", replace: "Friday"))
            let move = try await propose(store, reply, .move(notes: [first, second], to: .existing(old)))
            let rename = try await propose(store, reply, .renameFolder(old, to: "New"))
            // The owner renames the note while the cards wait: they show the name it has now.
            try await store.commitNote(id: second, title: "Renamed", body: "One", author: .owner, at: askEpoch + 5)
            let shown = try await card(store, reply, edit.id)
            #expect(shown.before == "Movers on Monday" && shown.after == "Movers on Friday")
            let moving = try await card(store, reply, move.id).details
            #expect(moving.items.map(\.name) == ["First", "Renamed"] && moving.folder == "Old")
            let renaming = try await card(store, reply, rename.id).details
            #expect(renaming.renamedFrom == "Old" && renaming.renamedTo == "New")
            #expect(renaming.items == [.init(kind: "folder", name: "Old")])
        }
    }

    /// A purged item of a bulk card leaves none of its words: the card holds ids only.
    @Test func aCardOfSeveralItemsKeepsNoNameOfAPurgedOne() async throws {
        try await withAskStore { store, _ in
            let first = try await note(store, "First")
            let secret = try await note(store, "Zanzibar secret")
            let reply = try await runningReply(store).reply
            let trash = try await propose(
                store, reply, .trash([.init(kind: "note", id: first), .init(kind: "note", id: secret)]))
            try await store.deleteNoteNow(id: secret)
            let waiting = try await card(store, reply, trash.id)
            #expect(waiting.step.state == .proposed && waiting.step.arguments?.contains("Zanzibar") == false)
            #expect(waiting.details.items.map(\.name) == ["First", nil])
            #expect(
                try await store.askItemsChanged(
                    [.init(kind: "note", id: first), .init(kind: "note", id: secret)],
                    since: try await store.journalPosition(), stepID: trash.id))
        }
    }

    @Test func anItemChangedSinceIsFoundAndTheSameAnswersOwnChangesAreNot() async throws {
        try await withAskStore { store, _ in
            let id = try await note(store, "Plan")
            let reply = try await runningReply(store).reply
            let item = AgentItem(kind: "note", id: id)
            let waiting = try await propose(store, reply, .trash([item]))
            let position = try await store.journalPosition()
            let changed = { try await store.askItemsChanged([item], since: position, stepID: waiting.id) }
            #expect(try await changed() == false)
            // Another card of the same answer, done first.
            let old = try await folder(store, "Old")
            try await step(store, reply, .moveNotes, item: item) {
                try await store.fileNotes(ids: [id], folderID: old, at: askEpoch + 10)
            }
            #expect(try await changed() == false)
            // In Trash it is gone, also when the same answer put it there.
            let trashed = try await step(store, reply, .moveToTrash, item: item) {
                try await store.trashNote(id: id, at: askEpoch + 12)
            }
            #expect(try await changed())
            _ = try await store.undoStep(id: trashed, at: askEpoch + 13)
            #expect(try await store.noteRecord(id: id)?.isTrashed == false)
            // Another answer's change, and then the owner's.
            let other = try await runningReply(store, "Another").reply
            let before = try await store.journalPosition()
            #expect(try await store.askItemsChanged([item], since: before, stepID: waiting.id) == false)
            let undoable = try await step(store, other, .addToNote, item: item) {
                try await add(store, "Two", to: id, at: askEpoch + 20)
            }
            #expect(try await store.askItemsChanged([item], since: before, stepID: waiting.id))
            let after = try await store.journalPosition()
            #expect(try await store.askItemsChanged([item], since: after, stepID: waiting.id) == false)
            _ = try await store.undoStep(id: undoable, at: askEpoch + 30)
            #expect(try await store.askItemsChanged([item], since: after, stepID: waiting.id))
        }
    }

    enum Gone: CaseIterable, Sendable { case note, meeting, dictation, folder, chat, person, unknown }

    /// An item that is gone or in Trash is a changed one, for every kind a card can hold.
    @Test(arguments: Gone.allCases) func anItemThatIsGoneIsChanged(_ gone: Gone) async throws {
        try await withIndexedStore { store, _ in
            let item: AgentItem
            switch gone {
            case .note: item = .init(kind: "note", id: try await note(store, "Plan"))
            case .meeting: item = .init(kind: "meeting", id: try await store.call("Pier review"))
            case .dictation:
                item = .init(
                    kind: "dictation",
                    id: try await store.insertDictation(
                        rawText: "Pier", cleanedText: nil, bundleID: nil, createdAt: askEpoch))
            case .folder: item = .init(kind: "folder", id: try await folder(store, "Old"))
            case .chat: item = .init(kind: "chat", id: try await runningReply(store, "Another").chat)
            case .person:
                item = .init(
                    kind: "person",
                    id: try await store.createGraphIdentity(kind: .person, displayName: "Jon Bell", at: askEpoch)
                        .identity.id)
            case .unknown: item = .init(kind: "calendar", id: "1")
            }
            let reply = try await runningReply(store).reply
            let waiting = try await propose(store, reply, .trash([item]))
            let position = try await store.journalPosition()
            func changed() async throws -> Bool {
                try await store.askItemsChanged([item], since: position, stepID: waiting.id)
            }
            #expect(try await changed() == (gone == .unknown))
            switch gone {
            case .note: try await store.deleteNoteNow(id: item.id)
            case .meeting: try await store.trashMeeting(id: item.id, at: askEpoch + 9)
            case .dictation: _ = try await store.trashDictations(ids: [item.id], at: askEpoch + 9)
            case .folder: try await store.deleteFolder(id: item.id, at: askEpoch + 9)
            case .chat: try await store.trashConversation(id: item.id, at: askEpoch + 9)
            case .person:
                let person = try #require(try await store.ownerGraphIdentity(id: item.id))
                _ = try await store.trashGraphIdentity(
                    id: person.id, expectedRevision: person.revision, at: askEpoch + 9)
            case .unknown: return
            }
            #expect(try await changed())
        }
    }

    /// Not Now and a stale Do It end the card: its call is gone and it never runs.
    @Test func aClosedCardDropsItsCallForGood() async throws {
        try await withAskStore { store, _ in
            let id = try await note(store, "Plan")
            let reply = try await runningReply(store).reply
            let trash = AgentChange.trash([.init(kind: "note", id: id)])
            let declined = try await propose(store, reply, trash)
            await #expect(throws: StoreError.conflict) { try await store.closeCard(id: declined.id, as: .failed) }
            try await store.closeCard(id: declined.id, as: .declined)
            await #expect(throws: StoreError.conflict) { try await store.closeCard(id: declined.id, as: .declined) }
            await #expect(throws: StoreError.conflict) { try await store.beginStep(declined, at: askEpoch) }

            let stale = try await propose(store, reply, trash)
            try await store.beginStep(stale, at: askEpoch)
            await #expect(throws: StoreError.conflict) { try await store.closeCard(id: stale.id, as: .declined) }
            try await store.closeCard(id: stale.id, as: .failed)
            #expect(try await store.endStep(id: stale.id) == .failed)
            await #expect(throws: StoreError.invalidChat) { try await store.closeCard(id: stale.id, as: .applied) }
            let steps = try await store.steps(replyID: reply)
            #expect(steps.map(\.state) == [.declined, .failed] && steps.allSatisfy { $0.arguments == nil })
            #expect(try await store.askStep(id: stale.id)?.state == .failed)
            #expect(try await store.askStep(id: "none") == nil)
            // The closed card still says which note it was about.
            #expect(try await card(store, reply, declined.id).details.items == [.init(kind: "note", name: "Plan")])
        }
    }

    // MARK: Action items, people and words

    @Test func anActionItemIsOneUndoOverItsFields() async throws {
        try await withAskStore { store, _ in
            let meeting = try await store.call("I will send the deck")
            let input = try #require(try await store.meetingSummaryInput(id: meeting))
            _ = try await store.saveMeetingSummary(
                MeetingSummaryDraft(
                    template: "general", modelID: "test-model", milliseconds: 1, droppedLines: 0,
                    lines: [
                        .init(
                            kind: .action, text: "Send the deck", owner: "Jon", dueDay: "2026-12-21",
                            segmentIDs: [input.segments[0].id])
                    ]), for: input, at: askEpoch)
            #expect(try await store.actionItems().isEmpty)
            let line = try #require(try await store.actionItems(includingSuggested: true).first).line.id
            let reply = try await runningReply(store).reply
            let step = try await step(store, reply, .changeActionItem, item: .init(kind: "meeting", id: meeting)) {
                try await store.editMeetingSummaryLine(id: line, .owner(nil), at: askEpoch + 10)
                try await store.editMeetingSummaryLine(id: line, .status(.done), at: askEpoch + 11)
            }
            #expect(try await store.actionItems().map(\.line.status) == [.done])
            let details = try await card(store, reply, step).details
            #expect(details.items == [.init(kind: "action", name: "Send the deck")])
            #expect(details.action == .init(owner: "", status: "done"))
            #expect(try await store.undoStep(id: step, at: askEpoch + 60).map(\.state) == [.undone, .undone])
            let back = try #require(try await store.actionItems(includingSuggested: true).first).line
            #expect(back.status == .suggested && back.owner == "Jon")
            #expect(try await store.actionItems().isEmpty)
        }
    }

    /// People keep the owner as author, or nothing would show them (D7). One Undo takes the person, the other name and
    /// the workplace back.
    @Test func aPersonWithAWorkplaceIsVisibleAndOneUndo() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = try await step(store, reply, .savePerson, author: .owner) {
                let person = try await store.createGraphIdentity(
                    kind: .person, displayName: "Jon Bell", at: askEpoch + 10
                ).identity
                _ = try await store.confirmGraphAlias("JB", for: person, at: askEpoch + 10)
                let company = try await store.createGraphIdentity(
                    kind: .company, displayName: "Harbor Labs", at: askEpoch + 10
                ).identity
                _ = try await store.createWorksAt(
                    person: person, company: company,
                    start: .init(instant: askEpoch, zone: "UTC", precision: .instant), at: askEpoch + 10)
            }
            #expect(try await store.ownerGraphDirectory(kind: .person).entries.map(\.displayName) == ["Jon Bell"])
            guard case .confirmed(let company) = try await store.confirmedCompany(name: "harbor labs") else {
                Issue.record("the company is not visible")
                return
            }
            #expect(company.displayName == "Harbor Labs")
            #expect(try await store.confirmedCompany(name: "Jon Bell") == .unavailable)
            let shown = try await card(store, reply, step)
            #expect(shown.details.person == "Jon Bell" && shown.details.otherName == "JB")
            #expect(shown.details.company == "Harbor Labs" && !shown.details.isCompany)
            #expect(shown.step.itemKind == "graph_identity")
            let sets = try await changeSets(store).filter { $0.turn == step }
            #expect(sets.count == 4 && sets.allSatisfy { $0.author == "owner" && $0.pin == nil })
            #expect(try await store.undoStep(id: step, at: askEpoch + 60).allSatisfy { $0.state == .undone })
            #expect(try await store.ownerGraphDirectory(kind: .person).entries.isEmpty)
            #expect(try await store.ownerGraphDirectory(kind: .company).entries.isEmpty)
            #expect(try await card(store, reply, step).details.person == "Jon Bell")
        }
    }

    @Test func wordsAndSnippetsAreNamedOnTheirCards() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let word = try await step(store, reply, .saveWord) {
                _ = try await store.addWord(term: "Kestrel", aliases: ["Castrol"], author: .agent, at: askEpoch + 10)
            }
            let again = try await step(store, reply, .saveWord) {
                _ = try await store.teach(term: "Kestrel", alias: "Kestral", author: .agent, at: askEpoch + 11)
            }
            let snippet = try await step(store, reply, .saveWord) {
                _ = try await store.addSnippet(
                    trigger: "my address", expansion: "12 Harbor Street", author: .agent, at: askEpoch + 12)
            }
            let first = try await card(store, reply, word).details
            #expect(first.word == "Kestrel" && first.heardAs == "Castrol" && first.snippet == nil)
            let second = try await card(store, reply, again).details
            #expect(second.word == "Kestrel" && second.heardAs == "Kestral")
            #expect(try await card(store, reply, snippet).details.snippet == "my address")
            for step in [snippet, again, word] {
                #expect(try await store.undoStep(id: step, at: askEpoch + 60).map(\.state) == [.undone])
            }
            #expect(try await store.dictionaryEntries().isEmpty)
            #expect(try await store.snippets().isEmpty)
            // Undo deleted the word, and the journal's copy of it with it, so the undone card has no name to show.
            #expect(try await card(store, reply, word).details.word == nil)
        }
    }

    // MARK: Sources that a step moved away

    @Test func aSourceThatWentToTrashIsLeftOutBeforeTheAnswerIsSaved() async throws {
        try await withAskStore { store, _ in
            let cited = try await note(store, "Cited", "lineagetern")
            let opened = try await note(store, "Opened")
            let (chat, reply) = try await readingReply(store, "lineagetern")
            let bound = try #require(try await store.askRetrievalCitation(replyID: reply, number: 1)).source
            let whole = AskSourceRecord(number: 2, kind: "note", itemID: opened, excerpt: "One")
            #expect(try await store.askSourcesStillFound(replyID: reply, sources: [bound, whole]).count == 2)
            try await step(store, reply, .moveToTrash, item: .init(kind: "note", id: cited), count: 2) {
                try await store.trashNote(id: cited, at: askEpoch + 60)
                try await store.trashNote(id: opened, at: askEpoch + 60)
            }
            await #expect(throws: StoreError.conflict) {
                try await store.finishReply(
                    id: reply, state: .done, text: "Moved it [1].", modelID: nil, durationMs: 1, sources: [bound],
                    at: askEpoch + 61)
            }
            #expect(try await store.askSourcesStillFound(replyID: reply, sources: [bound, whole]).isEmpty)
            try await store.finishReply(
                id: reply, state: .done, text: "Moved it [1].", modelID: nil, durationMs: 1, sources: [],
                at: askEpoch + 61)
            #expect(try await store.conversation(id: chat)?.selectedPath().first?.reply?.text == "Moved it [1].")
        }
    }
}
