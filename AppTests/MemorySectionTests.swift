import AppKit
import HaloCore
import HaloPlatform
import SwiftUI
import Testing

@testable import Halo
@testable import HaloData
@testable import HaloUI

/// The Memory section over a temporary library (add-agent-memory D6, D7). `MemoryFixture` is also what
/// `make snapshots` draws.
@Suite(.serialized) @MainActor struct MemorySectionTests {
    private func fixture(_ scene: MemoryFixtures.Scene = .full) async throws -> MemoryFixture {
        let fixture = MemoryFixture(scene: scene)
        try await fixture.prepare()
        return fixture
    }

    private func wait(
        at location: SourceLocation = #_sourceLocation, _ condition: () async throws -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while try await !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try await condition(), sourceLocation: location)
    }

    private func words(_ fixture: MemoryFixture) async throws -> Set<String> {
        Set(try await fixture.store.memories().map(\.words))
    }

    @Test func memoryIsNotInTheShippedWindow() {
        #expect(!LibrarySectionRegistry.shipping.shipped.contains(.memory))
        #expect(!MemoryOffer.isEnabled && MemorySwitch().isOn == false)
        #expect(LibrarySectionRegistry(shipped: [.memory]).shipped.contains(.memory))
    }

    @Test func theListHasItsGroupsItsNotesAndItsSearch() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let state = memories.state(query: "")
        #expect(state.groups.map(\.title) == ["How Halo answers", "Facts"] && state.notices.isEmpty)
        #expect(state.groups[0].rows.map(\.words) == ["Write dates as day, then month", "Keep answers short"])
        let rows = state.groups[1].rows
        let venue = try #require(rows.first { $0.words == "The venue holds 80 people." })
        #expect(venue.isGrey && venue.note == "Its call is in Trash, so Ask does not use it.")
        #expect(venue.line == "From a call, November 3.")
        let launch = try #require(rows.first { $0.words == "The launch is on January 15." })
        #expect(!launch.isGrey && launch.note == "The note has changed since.")
        #expect(
            rows.first { $0.words.contains("Boston") }?.line == "You wrote it, October 2. True since March 2024.")
        #expect(MemoryModel.subtitle(state) == "9 memories")

        let found = memories.state(query: "PROJECT harbor")
        #expect(
            Set(found.groups.flatMap(\.rows).map(\.words)) == [
                "Jon leads the Harbor project", "Jon leads the Harbor project until spring",
            ])
        #expect(MemoryModel.subtitle(found) == "2 results")
        #expect(MemoryModel.subtitle(memories.state(query: "harbor SPRING")) == "1 result")
        #expect(MemoryModel.subtitle(memories.state(query: "greenhouse")) == "No matches")

        memories.showsPast = true
        let past = try #require(memories.state(query: "").groups.last)
        #expect(past.title == "No longer true" && past.rows.map(\.words) == ["The office closes at 6"])
        #expect(past.rows[0].isPast && past.rows[0].line.hasSuffix("no longer true since October 20."))

        fixture.use = .off
        #expect(memories.state(query: "").notices.map(\.turnsOn) == [true])
        fixture.use = .modelNotPassed
        #expect(memories.state(query: "").notices.map(\.turnsOn) == [false])
    }

    @Test func thePageNamesItsSourcesAndItsEarlierVersions() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let harbor = try #require(try await memories.detail(fixture.ids["harbor"] ?? ""))
        #expect(harbor.state.sources.map(\.canOpen) == [true, true] && harbor.state.goesWith == nil)
        #expect(harbor.state.alsoIn.map(\.title) == ["Harbor notes", "Old Harbor list", "Harbor weekly"])
        #expect(harbor.state.alsoIn.map(\.canOpen) == [true, false, true])
        #expect(harbor.routes.count == 4)
        let floor = try #require(try await memories.detail(fixture.ids["floor"] ?? ""))
        #expect(floor.state.earlier.map(\.words) == ["Jon sits on floor 3", "Jon sits on floor 2"])
        #expect(
            floor.state.earlier.map(\.line) == [
                "Already true on November 4, no longer true since November 20.", "Corrected on November 5.",
            ])
        let venue = try #require(try await memories.detail(fixture.ids["venue"] ?? ""))
        #expect(venue.state.goesWith == "Halo forgets this when Trash erases its call.")
        #expect(try await memories.detail("gone") == nil)
    }

    @Test func replaceAndKeepHaveAnUndo() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let floor = try #require(memories.version(fixture.ids["floor"] ?? ""))
        await memories.replace(floor, with: fixture.ids["harbor"] ?? "")
        #expect(try await !words(fixture).contains("Jon sits on floor 4"))
        let replaced = try #require(fixture.toasts.last)
        #expect(replaced.title == "Replaced." && replaced.primary?.title == "Undo")
        _ = replaced.primary?.perform()
        try await wait { try await words(fixture).contains("Jon sits on floor 4") }

        let launch = fixture.ids["launch"] ?? ""
        let note = try #require(fixture.ids["launch-note"])
        func goes() async throws -> Bool {
            try await !fixture.store.memoryLoss(from: [.notes([note])]).memories.isEmpty
        }
        #expect(try await goes())
        await memories.keep(launch)
        #expect(try await !goes())
        _ = fixture.toasts.last?.primary?.perform()
        try await wait { try await goes() }
    }

    /// The first words were told again after a correction, so its Undo says why it does nothing.
    @Test func anUndoThatWouldSayItTwiceSaysWhy() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        var outcomes: [NoticeCatalog.LibraryOutcome] = []
        fixture.library.host.postOutcome = { outcomes.append($0) }
        let floor = try #require(try await fixture.store.memories().first { $0.words == "Jon sits on floor 4" })
        let next = "Jon sits on floor 5"
        let change = try await fixture.store.correctMemory(
            version: floor.id, to: next, marks: [AskInputSpan(0..<next.utf16.count, .typed)], at: .now)
        _ = try await fixture.store.saveMemory(
            floor.words, kind: .fact, from: .typed([AskInputSpan(0..<floor.words.utf16.count, .typed)]),
            confirmed: true, at: .now)
        fixture.library.registerMemoryUndo(changeSetID: change, name: "Edit Memory") {}()
        try await wait { outcomes == [.revertUnavailable(.undo, .inMemory, partial: false)] }
        let notice = try #require(outcomes.map(NoticeCatalog.library).first)
        #expect(notice.title == "Nothing was undone")
        #expect(notice.detail == "This change can't be undone because another memory already says it.")
        #expect(try await words(fixture).filter { $0 == floor.words }.count == 1)
    }

    /// The question counts everything, follows the box, and asks again when the library changed under it (D6).
    @Test func forgetAsksOnceWithEverythingAndErasesIt() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let id = try #require(fixture.ids["harbor"])
        let question = try await MemoryForgetModel(id: id, version: nil, memories: memories)
        #expect(question.state.title == "Forget “Jon leads the Harbor project”?")
        #expect(
            question.chosen.isEmpty, "the owner's own text and files and a dictation with more in it start unticked")
        #expect(
            question.state.goes.map(\.text) == [
                "The whole message where you said it, in every copy of the chat. "
                    + "A chat title that says it becomes a date.",
                "1 answer will be cleared.",
            ])
        let kept = "The dictation you don’t tick. Halo may answer from it."
        let unticked = "The earlier text you don’t tick. Ask does not read it."
        let stays = [
            "1 note and 1 call say it too. Halo may answer from them, so change or delete them first if you don’t want that.",
            kept, "Earlier text of 1 note that comes close. Halo may answer from it.", "A similar memory.",
            "1 note in Trash. Putting it back brings the words back.", unticked,
            "The file you don’t tick. It stays in its chat.",
        ]
        #expect(question.state.stays.map(\.text) == stays)
        #expect(
            question.state.boxes.map(\.title) == [
                "The dictation where you said it, with its audio.",
                "1 earlier version of 1 note, with everything else in it.",
                "Halo’s copy of the file in that message.",
            ])
        #expect(
            question.state.boxes.map(\.detail) == [
                "This also deletes everything else you said in it and 1 other fact that came only from it.",
                "You named it “First crew”.", "Your own file stays.",
            ])
        #expect(question.state.boxes.map { $0.items.map(\.text) }.suffix(2) == [["Note: Harbor crew"], ["Crew.txt"]])
        #expect(question.state.boxes[0].items.map(\.text).last == "Fact: The Harbor demo is on Thursday.")
        question.chosen.formUnion([.dictations, .ownEarlier])
        #expect(question.state.stays.map(\.text) == stays.filter { $0 != kept && $0 != unticked })

        // A fact that stands nowhere else is one sentence.
        let alone = try await MemoryForgetModel(id: fixture.ids["boston"], version: nil, memories: memories)
        #expect(alone.state.goes.isEmpty && alone.state.boxes.isEmpty && alone.state.stays.isEmpty)
        #expect(
            alone.state.end
                == "This can’t be undone. Earlier backups, exports and answers in other words can still hold it.")

        _ = try await fixture.store.createNote(title: "New", body: "Jon leads the Harbor project.", at: .now)
        let launch = try #require(fixture.ids["launch"])
        let answered = try await fixture.store.memoryForgetQuestion(id: launch)
        #expect(answered.dictationIDs.isEmpty)
        #expect(await question.confirm())
        #expect(
            try await words(fixture).isDisjoint(with: [
                "Jon leads the Harbor project", "The Harbor demo is on Thursday.",
            ]))
        #expect(fixture.toasts.last?.title == "Forgotten." && fixture.toasts.last?.primary == nil)
    }

    /// A tick counts for the box that the owner read. One that appears or grows while the question is open starts
    /// unticked, also Halo's, and a file they keep is named.
    @Test func aNewBoxNeverStartsTicked() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let question = try await MemoryForgetModel(id: fixture.ids["harbor"], version: nil, memories: memories)
        question.chosen = [.ownEarlier]
        #expect(question.state.stays.map(\.text).contains("The file you don’t tick. It stays in its chat."))
        #expect(await !question.askAgain() && question.chosen == [.ownEarlier], "nothing changed")
        let note = try await fixture.store.createNote(title: "New", body: "Jon leads the Harbor project.", at: .now)
        try await fixture.store.commitNote(
            id: note, title: "New", body: "The docks", author: .owner, at: .now.addingTimeInterval(86_400))
        #expect(await !question.askAgain() && question.chosen.isEmpty)
        #expect(
            question.state.boxes.map(\.title).contains("2 earlier versions of 2 notes, with everything else in them."))
    }

    /// Every version of a changed memory goes, and the question lists them (D6).
    @Test func theEarlierVersionsOfAMemoryAreNamed() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let question = try await MemoryForgetModel(id: fixture.ids["floor"], version: nil, memories: memories)
        #expect(question.state.goes.map(\.text) == ["2 earlier versions of this memory."])
        #expect(Set(question.state.goes[0].items.map(\.text)) == ["Jon sits on floor 2", "Jon sits on floor 3"])
    }

    /// The sentence for the messages, and the box for Halo's own old lines.
    @Test func theMessagesAreCounted() {
        func said(_ count: Int, edits: Bool = false, titles: Int = 0, old: Int = 0, isAll: Bool = false) -> String? {
            MemoryWords.messages(
                .init(count: count, haveEdits: edits, retitledChats: titles, chatsWithOldTitles: old), isAll: isAll)
        }
        #expect(said(0) == nil)
        // An earlier Forget took the messages. The titles can still say it.
        #expect(
            said(0, titles: 1, old: 1)
                == "A chat title that says it becomes a date. The old titles of 1 chat go too.")
        #expect(said(1) == "The whole message where you said it, in every copy of the chat.")
        #expect(
            said(2, edits: true, titles: 2, old: 1)
                == "The 2 whole messages where you said it, with every edit, in every copy of their chats. "
                + "2 chat titles that say it become dates. The old titles of 1 chat go too.")
        #expect(said(3, isAll: true) == "The 3 whole messages where you said these, in every copy of their chats.")
        func halo(_ lines: [String], _ originals: [String]) -> String {
            var earlier = MemoryForgetQuestion.Earlier(form: .halo)
            earlier.lines = lines
            earlier.originals = originals
            return MemoryWords.haloEarlier([earlier])
        }
        #expect(halo(["a", "b"], []) == "2 old lines that Halo wrote in the summary of 1 call.")
        #expect(halo([], ["c"]) == "Halo’s first sentence of 1 line you changed in the summary of 1 call.")
        #expect(
            halo(["a"], ["c"])
                == "1 old line that Halo wrote, and its first sentence of 1 line you changed, in the summary of 1 call."
        )
    }

    @Test func aChangedMemoryIsAskedAgainAndNothingIsForgotten() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let id = try #require(fixture.ids["floor"])
        let question = try await MemoryForgetModel(id: id, version: nil, memories: memories)
        let open = try #require(memories.version(id))
        _ = try await fixture.store.endMemory(version: open.id, on: MemoryDate(.now), at: .now)
        #expect(await !question.confirm())
        #expect(question.state.problem == "This changed while you read it. Check it again." && !question.isBusy)
        #expect(await question.confirm())
        #expect(try await fixture.store.memoryHistory(id: id).isEmpty)
    }

    /// A quick question opens whole. A slow one shows that Halo is looking, and one that fails says so.
    @Test func theQuestionIsLookedFor() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let id = try #require(fixture.ids["harbor"])
        let (gate, open) = AsyncStream<Void>.makeStream()
        let slow = MemoryForgetSearch {
            for await _ in gate { break }
            return try await MemoryForgetModel(id: id, version: nil, memories: memories)
        }
        await slow.waitAMoment()
        #expect(slow.model == nil && slow.error == nil)
        open.yield()
        try await wait { slow.model != nil }
        let missing = MemoryForgetSearch {
            try await MemoryForgetModel(id: "missing", version: nil, memories: memories)
        }
        try await wait { missing.error != nil }
        #expect(missing.model == nil)
    }

    /// Another sheet that opened while Halo looked keeps the window, and Halo says that nothing was forgotten (D6).
    @Test func aForgetBehindAnotherSheetIsNotLostSilently() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let id = try #require(fixture.ids["harbor"])
        memories.newMemory()
        let sheet = try #require(fixture.controller.window.attachedSheet)
        memories.forget(id)
        try await wait { fixture.toasts.last?.title == MemoryModel.nothingForgotten }
        #expect(fixture.controller.window.attachedSheet === sheet)
        #expect(try await !fixture.store.memoryHistory(id: id).isEmpty)
    }

    /// The box for files says whose copies go (D6).
    @Test func theBoxSaysWhoseFileGoes() {
        func box(_ files: Int, _ pasted: Int, areOnlyHere: Bool = true) -> [String] {
            let said = MemoryWords.files(files, pasted: pasted, in: "that message", areOnlyHere: areOnlyHere)
            return [said.title, said.detail]
        }
        #expect(box(1, 0) == ["Halo’s copy of the file in that message.", "Your own file stays."])
        #expect(
            box(0, 1) == [
                "The pasted text in that message.", "Halo may have the only copy of the pasted text.",
            ])
        #expect(
            box(2, 1, areOnlyHere: false) == [
                "Halo’s copies of the 2 files and the pasted text in that message.",
                "Your own files stay. Halo may have the only copy of the pasted text. "
                    + "Halo keeps what is also in another message.",
            ])
    }

    /// What is not ticked is named as its box names it.
    @Test func theLineForKeptFilesNamesPastedText() {
        #expect(MemoryWords.keptFiles(1, pasted: 0) == "The file you don’t tick. It stays in its chat.")
        #expect(MemoryWords.keptFiles(0, pasted: 1) == "The pasted text you don’t tick. It stays in its chat.")
        #expect(
            MemoryWords.keptFiles(2, pasted: 1) == "The files and pasted text you don’t tick. They stay in their chat.")
    }

    /// Forget Source names only what there is.
    @Test func forgetSourceCountsWhatGoes() {
        let end = " Your original files stay where they are."
        #expect(
            VaultForgetSheet.message(notes: 1, earlierVersions: 0, otherFiles: 0)
                == "Halo will permanently remove 1 imported note with any later edits." + end)
        #expect(
            VaultForgetSheet.message(notes: 3, earlierVersions: 1, otherFiles: 2)
                == "Halo will permanently remove 3 imported notes with any later edits, 1 earlier version, "
                + "and 2 Canvas or Base files." + end)
        #expect(
            VaultForgetSheet.message(notes: 0, earlierVersions: 0, otherFiles: 0)
                == "Halo will permanently remove this source." + end)
    }

    /// The sentences of the box that deletes the owner's own text (D6).
    @Test func theBoxCountsWhatGoes() {
        func earlier(_ change: (inout MemoryForgetQuestion.Earlier) -> Void) -> MemoryForgetQuestion.Earlier {
            var earlier = MemoryForgetQuestion.Earlier(form: .own)
            change(&earlier)
            return earlier
        }
        let picture = MemoryForgetQuestion.Attachment(id: "a", name: "a.png", isPicture: true)
        let file = MemoryForgetQuestion.Attachment(id: "b", name: "b.pdf", isPicture: false)
        let versions = earlier { $0.versions = (0..<12).map(String.init) }
        #expect(
            MemoryWords.ownEarlier([(.note, versions)], [])
                == "12 earlier versions of 1 note, with everything else in them.")
        #expect(
            MemoryWords.ownEarlier([(.note, versions)], [picture, picture, file])
                == "12 earlier versions of 1 note, with everything else in them and 2 pictures and 1 file that only they show."
        )
        #expect(
            MemoryWords.ownEarlier(
                [(.dictation, earlier { $0.hasTranscript = true }), (.meeting, earlier { $0.titles = ["t"] })], [])
                == "What 1 dictation said before you transcribed again and old titles of 1 call, with everything else in them."
        )
        #expect(
            MemoryWords.ownEarlier([(.meeting, earlier { $0.speakerNames = ["n"] })], [])
                == "Old speaker names in 1 call, with everything else in them.")
        #expect(
            MemoryWords.ownEarlier([(.meeting, earlier { $0.hiddenCallLabel = true })], [])
                == "The hidden call audio name of 1 call, with everything else in them.")
        #expect(
            MemoryWords.ownEarlier(
                [
                    (.meeting, earlier { $0.hiddenCallLabel = true }),
                    (.meeting, earlier { ($0.hiddenCallLabel, $0.speakerNames) = (true, ["n"]) }),
                ], [])
                == "Old speaker names in 1 call and the hidden call audio names of 2 calls, with everything else in them."
        )
        #expect(MemoryWords.named([], of: 1) == nil)
        #expect(MemoryWords.named(["A", "B"], of: 3) == "You named 2 of them: “A” and “B”.")
    }

    /// Another memory's past opens as Remove This Version, and one choice on a changed question stays (D6).
    @Test func aSentenceThatAnotherMemoryHeldBefore() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let words = "Jon sits on floor 2"
        guard
            case .saved(let id, _) = try await fixture.store.saveMemory(
                words, kind: .fact, from: .typed([AskInputSpan(0..<words.utf16.count, .typed)]), confirmed: true,
                at: .now)
        else { return #expect(Bool(false)) }
        let question = try await MemoryForgetModel(id: id, version: nil, memories: memories)
        let item = try #require(question.state.stays.flatMap(\.items).first { $0.text == "Before: \(words)" })
        #expect(item.action == "Remove…")
        #expect(question.state.stays.map(\.text) == ["A similar memory."])
        #expect(question.state.stays[0].items.map(\.text) == ["Before: \(words)"], "floor 4 is not close to floor 2")
        #expect(await !question.open(item.id))
        #expect(question.state.title == "Remove “\(words)”?" && question.state.goes.isEmpty)
        #expect(await question.confirm())
        let floor = try #require(fixture.ids["floor"])
        let left = try await fixture.store.memoryHistory(id: floor).map(\.words)
        #expect(Set(left) == ["Jon sits on floor 3", "Jon sits on floor 4"])
    }

    @Test func aRefusedForgetSaysWhy() async throws {
        #expect(AskMemory.notForgotten(StoreError.diskFull) == "Not forgotten. Try again.")
        #expect(AskMemory.notForgotten(MemoryError.changed) == "Not forgotten. Try again.")
        #expect(
            AskMemory.notForgotten(MemoryError.stillSaving)
                == "Not forgotten. Its dictation is still being saved. Try again in a moment.")

        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        memories.forget("missing")
        try await wait { fixture.toasts.last?.title == "It is not in Memory any more." }
        await fixture.store.close()
        memories.forget(fixture.ids["harbor"])
        try await wait { fixture.toasts.last?.title == "Not forgotten. Try again." }
    }

    @Test func forgetAllNamesNoSingleMemory() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let question = try await MemoryForgetModel(id: nil, version: nil, memories: try #require(fixture.memories))
        #expect(question.state.title == "Forget all memories?")
        #expect(
            question.state.stays.first?.text
                == "Notes, calls, dictations and messages that say the same, or said it before. "
                + "Halo may answer from them.")
        #expect(await question.confirm())
        #expect(try await fixture.store.memories(includingPast: true).isEmpty)
        #expect(try await fixture.store.noteRecord(id: fixture.ids["launch-note"] ?? "") != nil)
    }

    /// The line and the box in a deletion's question, and the line after Move to Trash (D6).
    @Test func aDeletionSaysWhichMemoriesGo() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let library = fixture.library
        let note = try #require(fixture.ids["launch-note"])
        let row = LibraryWindowState.rowID(.note, note)
        let extra = try #require(library.memories(goingWith: .deleteImmediately(rowIDs: [row])))
        #expect(await extra.load() == .init(text: "1 memory came only from this note.", box: "Delete it too"))
        library.makeActions().moveToTrash([row])
        try await wait { library.state.trashNotice?.detail != nil }
        #expect(library.state.trashNotice?.detail?.text == "1 memory goes too when Trash erases this note")
        library.state.trashNotice?.detail?.show()
        #expect(library.state.path.last == .memory(fixture.ids["launch"] ?? ""))

        #expect(await extra.keep())
        #expect(await extra.load() == nil)
        try await fixture.store.deleteNoteNow(id: note)
        #expect(try await words(fixture).contains("The launch is on January 15."))
    }

    @Test func whileMemoryIsNotOfferedNoQuestionNamesIt() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let row = LibraryWindowState.rowID(.note, fixture.ids["launch-note"] ?? "")
        #expect(library.memories(goingWith: .deleteImmediately(rowIDs: [row])) == nil)
        #expect(DeletionExtra.memories(from: "your chats", in: fixture.store) { _ in fatalError() } == nil)
    }

    /// "By" a day would read like a deadline.
    @Test func aDateThatNobodySaidIsADayItWasTrue() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let harbor = try #require(fixture.ids["harbor"])
        #expect(try await memories.detail(harbor)?.state.dates == "Already true on November 12.")
        let open = try #require(memories.version(harbor))
        let day = try #require(LibraryFixtures.calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        _ = try await fixture.store.endMemory(version: open.id, on: MemoryDate(day, .by), at: day)
        #expect(
            try await memories.detail(harbor)?.state.dates
                == "Already true on November 12, no longer true on December 1.")
    }

    /// Return twice, in New Memory and in Edit…: the second one answers nothing.
    @Test(arguments: [true, false]) func returnTwiceChangesNothingUnread(isNew: Bool) async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let floor = try #require(fixture.ids["floor"])
        if isNew { memories.newMemory() } else { memories.edit(floor) }
        try await wait { fixture.controller.window.attachedSheet?.contentView?.firstComposerField != nil }
        let sheet = try #require(fixture.controller.window.attachedSheet)
        let field = try #require(sheet.contentView?.firstComposerField)
        sheet.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: field.string.utf16.count, length: 0))
        for letter in isNew ? "Cameron sits on floor 4" : "5" { field.press(String(letter)) }
        let history = try await fixture.store.memoryHistory(id: floor)
        field.press("\r", code: 36)
        try await wait { sheet.contentView?.firstComposerField == nil }
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        if !sheet.performKeyEquivalent(with: event) { sheet.firstResponder?.keyDown(with: event) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(fixture.controller.window.attachedSheet === sheet, "the question waits for an answer")
        #expect(try await fixture.store.memoryHistory(id: floor) == history)
        #expect(try await words(fixture).contains("Cameron sits on floor 4") == isNew)
    }

    /// An open page follows the items that say the memory, and a source in Trash cannot be opened from it.
    @Test func anOpenPageFollowsItsItems() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let harbor = try #require(fixture.ids["harbor"])
        var page: MemoryModel.Detail?
        let reading = Task { try await memories.follow(harbor) { page = $0 } }
        defer { reading.cancel() }
        try await wait { page?.state.alsoIn.count == 3 }
        _ = try await fixture.store.createNote(title: "Third", body: "Jon leads the Harbor project.", at: .now)
        try await wait { page?.state.alsoIn.count == 4 }

        let launch = try #require(fixture.ids["launch"])
        let note = try #require(fixture.ids["launch-note"])
        #expect(try await memories.detail(launch)?.state.sources.map(\.canOpen) == [true])
        // The store knows before the window's own list does.
        _ = try await fixture.store.trashNote(id: note, at: .now)
        let source = try #require(try await memories.detail(launch)?.state.sources.first)
        #expect(source.line.hasSuffix(", in Trash") && !source.canOpen)
        let before = memories.pageKey
        await fixture.library.reload()
        #expect(memories.pageKey != before, "the rows that name and open items changed")
    }

    /// Remove This Version changes no row of the list, and the sentence still leaves the page that shows it.
    @Test func aRemovedVersionLeavesTheOpenPage() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let floor = try #require(fixture.ids["floor"])
        var page: MemoryModel.Detail?
        let reading = Task { try await memories.follow(floor) { page = $0 } }
        defer { reading.cancel() }
        try await wait { page?.state.earlier.count == 2 }
        let corrected = try #require(page?.state.earlier.first { $0.words == "Jon sits on floor 2" })
        let question = try await MemoryForgetModel(id: floor, version: corrected.id, memories: memories)
        #expect(await question.confirm())
        try await wait { page?.state.earlier.map(\.words) == ["Jon sits on floor 3"] }
    }

    /// A sheet that shows a sentence closes when the sentence is forgotten somewhere else.
    @Test(arguments: ["edit", "end", "forget"]) func aSheetClosesWithItsMemory(_ kind: String) async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let memories = try #require(fixture.memories)
        let floor = try #require(fixture.ids["floor"])
        switch kind {
        case "edit": memories.edit(floor)
        case "end": memories.end(floor)
        default: memories.forget(floor)
        }
        let window = fixture.controller.window
        try await wait { window.attachedSheet?.isVisible == true }
        try await Task.sleep(for: .milliseconds(500))
        let boston = try await fixture.store.memoryForgetQuestion(id: fixture.ids["boston"])
        _ = try await fixture.store.forgetMemory(boston, choices: [])
        try await Task.sleep(for: .milliseconds(500))
        #expect(window.attachedSheet != nil, "another memory changes nothing here")
        let question = try await fixture.store.memoryForgetQuestion(id: floor)
        _ = try await fixture.store.forgetMemory(question, choices: [])
        try await wait { window.attachedSheet == nil }
    }

    /// Forget Source erases the facts that came only from the imported notes, so its question says so.
    @Test(arguments: [true, false]) func forgetSourceSaysWhichMemoriesGo(keeps: Bool) async throws {
        let fixture = try await fixture(.forgetSource)
        defer { fixture.remove() }
        let store = fixture.store
        #expect(fixture.controller.window.attachedSheet != nil)
        let preview = try #require(try await store.vaultForgetPreview(sourceID: "source"))
        #expect(VaultForgetSheet.memories(goingWith: preview, in: store, isOffered: false) == nil)
        let extra = try #require(VaultForgetSheet.memories(goingWith: preview, in: store, isOffered: true))
        #expect(await extra.load() == .init(text: "1 memory came only from this note.", box: "Delete it too"))
        if keeps { #expect(await extra.keep()) }
        #expect(
            try await store.forgetVaultSource(confirming: preview)
                == .forgotten(noteIDs: ["gate"], cleanupPending: false))
        #expect(try await words(fixture).contains("The harbor gate opens at seven.") == keeps)
    }

    /// Redact on a line of a call counts only what came from that line, and an unticked box keeps it.
    @Test func redactSaysWhichMemoriesGo() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let call = try #require(fixture.ids["venue-call"])
        _ = try await fixture.store.restoreMeeting(id: call, at: .now)
        let lines = try await fixture.store.meetingSegments(id: call).map(\.id)
        try #require(lines.count == 2)
        let other = try #require(fixture.library.memories(goingWithLine: lines[1], ofMeeting: call))
        #expect(await other.load() == nil)
        let extra = try #require(fixture.library.memories(goingWithLine: lines[0], ofMeeting: call))
        let line = try #require(await extra.load())
        #expect(line.text.hasPrefix("1 memory came only from this part of the call") && line.box == "Delete it too")
        #expect(await extra.keep())
        try await fixture.store.redactMeetingSegment(meetingID: call, segmentID: lines[0])
        #expect(try await words(fixture).contains("The venue holds 80 people."))
    }

    /// Templates has its own Move to Trash, and it says the same as the others.
    @Test func aTemplateInTrashSaysWhichMemoriesGo() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let defaults = LibraryTestStore.defaults()
        let settings = NotesSettings(defaults: defaults, history: DictationHistorySettings(defaults: defaults))
        let context = NoteViewContext.live(
            coordinator: NotesCoordinator(store: fixture.store, settings: settings, gate: NotesWorkGate()),
            settings: settings)
        let controller = MainWindowController(model: fixture.library, notes: { context })
        controller.window.setFrameAutosaveName("")
        defer { controller.window.close() }
        var toasts: [String] = []
        fixture.library.host.postToast = { toasts.append($0.title) }
        controller.presentTemplates(.manage)
        let sheet = try #require(controller.window.contentViewController?.presentedViewControllers?.first)
        let templates = try #require(sheet.representedObject as? TemplatesSheetPresenter)
        let note = try #require(fixture.ids["launch-note"])
        templates.actions.moveToTrash(note)
        try await wait { toasts == ["1 memory goes too when Trash erases this note."] }
        templates.close()
    }
}
