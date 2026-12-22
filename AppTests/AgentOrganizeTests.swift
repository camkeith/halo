import AppKit
import Foundation
import HaloCore
import HaloData
import HaloNotes
import Testing

@testable import Halo

/// The tools that edit, rename, move, tag and trash (add-agent-tools 2.3), through the notes coordinator: one step each,
/// one Undo, nothing in the window's Undo menu, and refusals that change nothing.
@Suite(.serialized) @MainActor struct AgentOrganizeTests {
    // MARK: edit_note and rename

    @Test func anEditReplacesOnePassageAndSavesOpenTypingAsTheOwners() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Plan", body: "Movers on Monday\nBoxes", at: rig.instant)
        let view = try await rig.open(note).view
        view.insertText("Mine: ", replacementRange: NSRange(location: 0, length: 0))
        rig.tick()
        let turn = AgentTurn(replyID: try await runningReply(rig))
        var run = AgentRun(passages: [.init(kind: "note", id: note)])
        let outcome = await writer(rig).write(
            .editNote, try call(.editNote, ["item": 1, "find": "Monday", "replace": "Friday"]), turn: turn, run: &run)
        #expect(try outcome.result.get() == "done: edited Plan" && !outcome.waits)
        #expect(try await rig.store.noteBody(id: note) == "Mine: Movers on Friday\nBoxes")
        #expect(view.string == "Mine: Movers on Friday\nBoxes")
        #expect(try await rig.store.noteVersions(id: note).contains { $0.author == .agent })
        #expect(try await rig.store.noteVersions(id: note).contains { $0.author == .owner })
        rig.tick()
        _ = try await rig.coordinator.undoStep(try #require(outcome.stepID))
        #expect(try await rig.store.noteBody(id: note) == "Mine: Movers on Monday\nBoxes")
        #expect(view.string == "Mine: Movers on Monday\nBoxes")
    }

    /// Tasks 1.15a and 2.3a: the model reads the note without the characters nobody sees, and the note keeps them.
    @Test func anEditAcrossCharactersNobodySeesChangesOnlyThePassage() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let body = "Mo\u{AD}vers on Mon\u{200B}day\nbox\u{AD}es"
        let note = try await rig.store.createNote(title: "Plan", body: body, at: rig.instant)
        let turn = AgentTurn(replyID: try await runningReply(rig))
        var run = AgentRun(passages: [.init(kind: "note", id: note)])
        let outcome = await writer(rig).write(
            .editNote, try call(.editNote, ["item": 1, "find": "on Monday", "replace": "on Friday"]), turn: turn,
            run: &run)
        #expect(try outcome.result.get() == "done: edited Plan")
        let saved = try await rig.store.noteBody(id: note)
        #expect(saved?.utf16.elementsEqual("Mo\u{AD}vers on Fri\u{200B}day\nbox\u{AD}es".utf16) == true)
        rig.tick()
        _ = try await rig.coordinator.undoStep(try #require(outcome.stepID))
        #expect(try await rig.store.noteBody(id: note)?.utf16.elementsEqual(body.utf16) == true)
    }

    @Test func aPassageThatIsNotThereOnceChangesNothing() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Plan", body: "a b a", at: rig.instant)
        let turn = AgentTurn(replyID: try await runningReply(rig))
        // Also in a run that read outside text, where the call would become a card.
        for outside in [false, true] {
            var run = AgentRun(passages: [.init(kind: "note", id: note)], outside: outside)
            for (find, words) in [("a", "2 times"), ("z", "does not have those words"), ("", "find is empty")] {
                let outcome = await writer(rig).write(
                    .editNote, try call(.editNote, ["item": 1, "find": find, "replace": "x"]), turn: turn, run: &run)
                #expect(message(outcome)?.contains(words) == true && outcome.stepID == nil)
            }
        }
        #expect(try await rig.store.askChanges(replyID: turn.replyID).isEmpty)
        #expect(try await rig.store.noteBody(id: note) == "a b a")
    }

    /// Links in other notes follow, the open ones included, and one Undo takes all of it back.
    @Test func aRenameTakesItsLinksAlongWithoutAWindowUndo() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Test plan", body: "Boxes", at: rig.instant)
        let link = try await rig.store.createNote(title: "Links", body: "See [[Test plan]]", at: rig.instant)
        let view = try await rig.open(link).view
        rig.tick()
        let turn = AgentTurn(replyID: try await runningReply(rig), ownWords: AgentOwnWords(parts: ["Moving plan"]))
        var run = AgentRun(passages: [.init(kind: "note", id: note)])
        let outcome = await writer(rig).write(
            .rename, try call(.rename, ["item": 1, "name": "Moving plan"]), turn: turn, run: &run)
        #expect(try outcome.result.get() == "done: renamed it to Moving plan")
        #expect(try await rig.store.noteBody(id: link) == "See [[Moving plan]]" && view.string == "See [[Moving plan]]")
        // The owner said the new name, so the link is still their own text (D7).
        #expect(try await rig.store.noteTaintRuns(id: link).isEmpty)
        #expect(rig.undo.undoActionName != "Rename")
        rig.tick()
        _ = try await rig.coordinator.undoStep(try #require(outcome.stepID))
        #expect(try await rig.store.noteRecord(id: note)?.title == "Test plan")
        #expect(view.string == "See [[Test plan]]")
    }

    @Test func aNameOfTheModelsOwnIsLabelledInTheLinks() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Test plan", body: "Boxes", at: rig.instant)
        let link = try await rig.store.createNote(title: "Links", body: "See [[Test plan]]", at: rig.instant)
        rig.tick()
        let turn = AgentTurn(replyID: try await runningReply(rig))
        var run = AgentRun(passages: [.init(kind: "note", id: note)])
        _ = try await writer(rig).write(
            .rename, try call(.rename, ["item": 1, "name": "Dock list"]), turn: turn, run: &run
        ).result.get()
        #expect(try await rig.store.noteTaintRuns(id: link).allSatisfy { $0.label == .mixed })
        #expect(try await !rig.store.noteTaintRuns(id: link).isEmpty)
    }

    @Test func aFolderIsRenamedByItsNameOrNumber() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let folder = try await makeFolder(rig, "Old")
        let other = try await makeFolder(rig, "Taken")
        let turn = AgentTurn(replyID: try await runningReply(rig))
        var run = AgentRun(passages: [.init(kind: "folder", id: folder)])
        let w = writer(rig)
        let taken = await w.write(
            .rename, try call(.rename, ["folder": "old", "name": "Taken"]), turn: turn, run: &run)
        #expect(message(taken)?.contains("taken") == true && taken.stepID == nil)
        let slash = await w.write(.rename, try call(.rename, ["item": 1, "name": "A/B"]), turn: turn, run: &run)
        #expect(message(slash)?.contains("no /") == true)
        let both = await w.write(
            .rename, try call(.rename, ["item": 1, "folder": "Old", "name": "New"]), turn: turn, run: &run)
        #expect(message(both) == "give either item or folder")
        // Look In set to another folder hides this one.
        var scope = AskScope(shipped: [.notes])
        scope.choose(item: .init(id: other, name: "Taken"))
        let hidden = await w.write(
            .rename, try call(.rename, ["folder": "Old", "name": "New"]),
            turn: AgentTurn(replyID: turn.replyID, scope: scope), run: &run)
        #expect(message(hidden)?.contains("outside Look In") == true)
        let done = await w.write(.rename, try call(.rename, ["item": 1, "name": "New"]), turn: turn, run: &run)
        #expect(try done.result.get() == "done: renamed it to New")
        #expect(try await rig.store.folders().map(\.name).sorted() == ["New", "Taken"])
        _ = try await rig.coordinator.undoStep(try #require(done.stepID))
        #expect(try await rig.store.folders().map(\.name).sorted() == ["Old", "Taken"])
    }

    // MARK: move_notes and tag_notes

    @Test func notesMoveIntoANewFolderAndOneUndoTakesBoth() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let first = try await rig.store.createNote(title: "First", body: "One", at: rig.instant)
        let second = try await rig.store.createNote(title: "Second", body: "Two", at: rig.instant)
        var changed: [[AgentItem]] = []
        let turn = AgentTurn(replyID: try await runningReply(rig))
        var run = AgentRun(passages: [.init(kind: "note", id: first), .init(kind: "note", id: second)])
        let outcome = await writer(rig, host: AgentHost(changed: { _, items in changed.append(items) })).write(
            .moveNotes, try call(.moveNotes, ["items": [1, 2, 1], "folder": "Moving"]), turn: turn, run: &run)
        #expect(try outcome.result.get() == "done: made the folder Moving and moved 2 notes there")
        let folder = try #require(try await rig.store.folders().first)
        #expect(folder.name == "Moving" && folder.noteCount == 2)
        #expect(Set(changed.first?.map(\.kind) ?? []) == ["folder", "note"])
        // The same folder by its name the second time, not another one.
        let again = await writer(rig).write(
            .moveNotes, try call(.moveNotes, ["items": [1], "folder": "moving"]), turn: turn, run: &run)
        #expect(message(again) == "nothing changed" && again.stepID == nil)
        let out = await writer(rig).write(
            .moveNotes, try call(.moveNotes, ["items": [2], "folder": ""]), turn: turn, run: &run)
        #expect(try out.result.get() == "done: took 1 note out of the folder")
        _ = try await rig.coordinator.undoStep(try #require(out.stepID))
        _ = try await rig.coordinator.undoStep(try #require(outcome.stepID))
        #expect(try await rig.store.folders().isEmpty)
        #expect(!rig.undo.canUndo)
    }

    @Test func fiftyItemsAreOneCardAndFiftyOneAreRefused() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        var sources: [AgentRun.Source] = []
        for index in 1...51 {
            sources.append(
                .init(
                    kind: "note",
                    id: try await rig.store.createNote(title: "Note \(index)", body: "x", at: rig.instant)))
        }
        let turn = AgentTurn(replyID: try await runningReply(rig))
        var run = AgentRun(passages: sources)
        let w = writer(rig)
        let tooMany = await w.write(
            .moveToTrash, try call(.moveToTrash, ["items": Array(1...51)]), turn: turn, run: &run)
        #expect(tooMany.refusal == .tooManyItems && message(tooMany)?.contains("51 items") == true)
        let fifty = await w.write(
            .moveToTrash, try call(.moveToTrash, ["items": Array(1...50)]), turn: turn, run: &run)
        #expect(try fifty.result.get().hasPrefix("done: moved 50 items to Trash"))
        let card = try #require(try await rig.store.askChanges(replyID: turn.replyID).first)
        #expect(card.step.itemCount == 50 && card.details.items.count == 50)
        let shown = AskViewInputs.changeCard(card, canOpen: true, isBusy: false, problem: nil)
        #expect(shown.sentence == "Moved 50 notes to Trash" && shown.nameList?.hasSuffix("and 45 more") == true)
        #expect(!shown.canOpen)
        _ = try await rig.coordinator.undoStep(card.id)
        #expect(try await rig.store.trashRows().isEmpty)
    }

    @Test func tagsAreAddedAndRemovedInOneStep() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let first = try await rig.store.createNote(title: "First", body: "One #old", at: rig.instant)
        let second = try await rig.store.createNote(title: "Second", body: "Two", at: rig.instant)
        let turn = AgentTurn(replyID: try await runningReply(rig), ownWords: AgentOwnWords(parts: ["tag them house"]))
        var run = AgentRun(passages: [.init(kind: "note", id: first), .init(kind: "note", id: second)])
        rig.tick()
        let outcome = await writer(rig).write(
            .tagNotes, try call(.tagNotes, ["items": [1, 2], "add": ["#house", "house/moving"], "remove": ["old"]]),
            turn: turn, run: &run)
        #expect(try outcome.result.get() == "done: added #house, added #house/moving, removed #old for 2 notes")
        #expect(try await rig.store.tags().map(\.path).sorted() == ["house", "house/moving"])
        let card = try #require(try await rig.store.askChanges(replyID: turn.replyID).first)
        #expect(card.details.addedTags == ["house", "house/moving"] && card.before == nil)
        // The owner said one tag and the model chose the other.
        let labels = Set(try await rig.store.noteTaintRuns(id: second).map(\.label))
        #expect(labels == [.mixed])
        #expect(!rig.undo.canUndo)
        rig.tick()
        _ = try await rig.coordinator.undoStep(card.id)
        #expect(try await rig.store.noteBody(id: first) == "One #old")
        #expect(try await rig.store.noteBody(id: second) == "Two")

        let bad = await writer(rig).write(
            .tagNotes, try call(.tagNotes, ["items": [1], "add": ["two words"]]), turn: turn, run: &run)
        #expect(message(bad)?.contains("cannot be a tag") == true)
        let none = await writer(rig).write(
            .tagNotes, try call(.tagNotes, ["items": [1], "add": []]), turn: turn, run: &run)
        #expect(message(none) == "give at least one tag in add or remove")
    }

    // MARK: move_to_trash

    @Test func everyKindGoesToTrashThroughTheHostAndNeverTheAskingChat() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let store = rig.store
        let note = try await store.createNote(title: "Plan", body: "One", at: rig.instant)
        let dictation = try await store.insertDictation(
            rawText: "Buy lamps", cleanedText: nil, bundleID: nil, createdAt: rig.instant)
        let mine = try await chat(rig, "Clean up")
        let other = try await chat(rig, "Old chat")
        var left: [AgentItem] = []
        var trashedChats: [(String, String?)] = []
        let host = AgentHost(
            movedToTrash: { left = $0 },
            trashChat: { id, asking, time in
                trashedChats.append((id, asking))
                try await store.trashConversation(id: id, at: time)
            })
        let turn = AgentTurn(replyID: mine.reply, chatID: mine.chat)
        var run = AgentRun(passages: [
            .init(kind: "note", id: note), .init(kind: "dictation", id: dictation), .init(kind: "chat", id: other.chat),
            .init(kind: "chat", id: mine.chat),
        ])
        let own = await writer(rig, host: host).write(
            .moveToTrash, try call(.moveToTrash, ["items": [1, 4]]), turn: turn, run: &run)
        #expect(message(own)?.contains("is this chat") == true)
        #expect(try await store.noteRecord(id: note)?.isTrashed == false)
        let outcome = await writer(rig, host: host).write(
            .moveToTrash, try call(.moveToTrash, ["items": [1, 2, 3]]), turn: turn, run: &run)
        #expect(try outcome.result.get().hasPrefix("done: moved 3 items to Trash"))
        #expect(left.map(\.kind) == ["note", "dictation", "chat"])
        #expect(trashedChats.count == 1 && trashedChats[0].0 == other.chat && trashedChats[0].1 == mine.chat)
        #expect(try await store.trashRows().count == 3)
        let gone = await writer(rig, host: host).write(
            .moveToTrash, try call(.moveToTrash, ["items": [1]]), turn: turn, run: &run)
        #expect(message(gone)?.contains("in Trash") == true)
        _ = try await rig.coordinator.undoStep(try #require(outcome.stepID))
        #expect(try await store.trashRows().isEmpty)
    }

    /// The second item cannot go, so the first is in Trash with a card, and the model hears that only a part was done.
    @Test func aPartOfACallThatWasDoneKeepsItsCard() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let note = try await rig.store.createNote(title: "Plan", body: "One", at: rig.instant)
        let mine = try await chat(rig, "Clean up")
        let other = try await chat(rig, "Old chat")
        let host = AgentHost(trashChat: { _, _, _ in throw StoreError.fileSystem })
        var run = AgentRun(passages: [.init(kind: "note", id: note), .init(kind: "chat", id: other.chat)])
        let outcome = await writer(rig, host: host).write(
            .moveToTrash, try call(.moveToTrash, ["items": [1, 2]]), turn: AgentTurn(replyID: mine.reply), run: &run)
        #expect(message(outcome)?.hasPrefix("only a part of that was done") == true)
        let card = try #require(try await rig.store.askChanges(replyID: mine.reply).first)
        #expect(card.id == outcome.stepID && card.step.undoState == .available)
        #expect(try await rig.store.noteRecord(id: note)?.isTrashed == true)
    }

    @Test func templatesTrashedNotesAndOtherKindsAreRefused() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let template = try await rig.store.createNote(
            title: "Weekly", body: "One", isTemplate: true, at: rig.instant)
        let trashed = try await rig.store.createNote(title: "Gone", body: "One", at: rig.instant)
        _ = try await rig.store.trashNote(id: trashed, at: rig.instant)
        let folder = try await makeFolder(rig, "Work")
        let turn = AgentTurn(replyID: try await runningReply(rig))
        var run = AgentRun(passages: [
            .init(kind: "note", id: template), .init(kind: "note", id: trashed), .init(kind: "folder", id: folder),
        ])
        for item in 1...2 {
            for (tool, arguments): (AgentToolName, [String: Any]) in [
                (.editNote, ["item": item, "find": "One", "replace": "Two"]),
                (.rename, ["item": item, "name": "New"]), (.moveNotes, ["items": [item], "folder": "Work"]),
                (.tagNotes, ["items": [item], "add": ["a"]]), (.moveToTrash, ["items": [item]]),
            ] {
                let outcome = await writer(rig).write(tool, try call(tool, arguments), turn: turn, run: &run)
                #expect(message(outcome)?.contains("in Trash or a template") == true, "\(tool.rawValue) \(item)")
            }
        }
        let folderToTrash = await writer(rig).write(
            .moveToTrash, try call(.moveToTrash, ["items": [3]]), turn: turn, run: &run)
        #expect(message(folderToTrash)?.contains("is a folder") == true)
        let unknown = await writer(rig).write(
            .moveToTrash, try call(.moveToTrash, ["items": [9]]), turn: turn, run: &run)
        #expect(message(unknown)?.contains("there is no item 9") == true)
        #expect(try await rig.store.askChanges(replyID: turn.replyID).isEmpty)
    }

    /// What an answer added to a note does not name it: an order in a transcript could add a line and then trash the
    /// note (D6). What the answer created itself is Halo's own.
    @Test func anAddInTheSameAnswerDoesNotNameTheNote() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let budget = try await rig.store.createNote(title: "Budget", body: "One", at: rig.instant)
        let turn = AgentTurn(
            replyID: try await runningReply(rig), ownWords: AgentOwnWords(parts: ["what was said in the call"]))
        var run = AgentRun(passages: [.init(kind: "note", id: budget)], outside: true)
        let w = writer(rig)
        _ = try await w.write(
            .addToNote, try call(.addToNote, ["item": "1", "text": "More"]), turn: turn, run: &run
        ).result.get()
        let trash = await w.write(.moveToTrash, try call(.moveToTrash, ["items": [1]]), turn: turn, run: &run)
        #expect(trash.waits)
        #expect(try await rig.store.noteRecord(id: budget)?.isTrashed == false)
        _ = try await w.write(
            .createNote, try call(.createNote, ["title": "Recap", "text": "x"]), turn: turn, run: &run
        ).result.get()
        let edit = await w.write(
            .editNote, try call(.editNote, ["item": 2, "find": "x", "replace": "y"]), turn: turn, run: &run)
        #expect(!edit.waits && (try? edit.result.get()) == "done: edited Recap")
    }

    // MARK: Support

    private func writer(_ rig: NotesRig, host: AgentHost = AgentHost()) -> AgentWriter {
        AgentWriter(store: rig.store, notes: rig.coordinator, host: host, now: { rig.instant })
    }

    private func message(_ outcome: AgentWriter.Outcome) -> String? {
        if case .failure(let error) = outcome.result { error.message } else { nil }
    }

    private func makeFolder(_ rig: NotesRig, _ name: String) async throws -> String {
        try await rig.store.createFolder(name: name, parentID: nil, at: rig.instant)
        return try #require(try await rig.store.folders().first { $0.name == name }).id
    }

    private func call(_ tool: AgentToolName, _ values: [String: Any]) throws -> AgentArguments {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
        return try AgentArguments(
            LLMToolCall(name: tool.rawValue, arguments: json), offered: AgentTools.offered(changes: true))
    }

    private func chat(_ rig: NotesRig, _ text: String) async throws -> (chat: String, reply: String) {
        let thread = AskThread.start(text: text, lookIn: AskScope(shipped: [.dictations]), at: rig.instant)
        let version = try #require(thread.selectedPath().first)
        try await rig.store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: rig.instant)
        return (thread.id, try await rig.store.beginReply(versionID: version.id, at: rig.instant))
    }

    private func runningReply(_ rig: NotesRig) async throws -> String { try await chat(rig, "Tidy up").reply }
}
