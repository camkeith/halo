import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The count that ends every kept prompt state rises with each commit that takes text away (speed-up-answers D6).
@Suite struct RemovedTextTests {
    private struct Fixture {
        let files = StoreFixture()
        let removed = RemovedText()
        let store: LocalStore
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        init() async throws {
            store = LocalStore(root: files.root, keys: files.keys, migrationTarget: nil, removedText: removed)
            try await store.open()
            await store.setNoteIndexer(FakeNoteIndexer())
        }

        func note(_ body: String = "The harbor plan", title: String = "Plan") async throws -> String {
            try await store.createNote(title: title, body: body, at: start)
        }

        func edit(_ id: String, _ body: String, title: String = "Plan", after seconds: TimeInterval = 1) async throws {
            try await store.commitNote(
                id: id, title: title, body: body, author: .owner, at: start.addingTimeInterval(seconds))
        }

        func dictation(_ text: String = "Um the pier", cleaned: String? = "The pier") async throws -> String {
            try await store.insertDictation(rawText: text, cleanedText: cleaned, bundleID: nil, createdAt: start)
        }

        func meeting(_ text: String = "We agreed on March") async throws -> String {
            let id = try await finishedMeeting(store, at: start, seconds: 2, title: "Planning")
            try await store.replaceSegments(
                meetingID: id, track: .me, with: [.init(startMs: 100, endMs: 600, text: text)], engine: "ultra", ms: 1)
            return id
        }

        func summary(of id: String, with word: String = "Launch") async throws -> MeetingSummaryRecord {
            let input = try #require(try await store.meetingSummaryInput(id: id))
            let segment = try #require(input.segments.first)
            let draft = MeetingSummaryDraft(
                template: "general", modelID: "test-model", milliseconds: 12, droppedLines: 0,
                lines: [
                    .init(kind: .topic, heading: word, text: "\(word) in March", segmentIDs: [segment.id]),
                    .init(
                        kind: .action, text: "Send \(word)", owner: "Jon \(word)", duePhrase: "after \(word)",
                        dueDay: "2027-01-22", segmentIDs: [segment.id]),
                ])
            _ = try await store.saveMeetingSummary(draft, for: input, at: start)
            return try #require(try await store.meetingSummary(meetingID: id))
        }

        /// Reads notes and meetings for search and names until nothing is left to do.
        func index() async throws {
            while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
            let words = GraphWordIndexer(detects: [("Jon Harbor", .person)])
            while try await store.advanceGraphNoteWork(indexer: words, mayProceed: { true }) != .idle {}
            while try await store.advanceGraphMeetingWork(indexer: words, mayProceed: { true }) != .idle {}
        }

        /// The text is gone for a new reader and the count is up when `body` returns.
        func raises(_ name: String, _ body: () async throws -> Void) async throws {
            let before = removed.count
            try await body()
            #expect(removed.count > before, "\(name)")
        }

        func isQuiet(_ name: String, _ body: () async throws -> Void) async throws {
            let before = removed.count
            try await body()
            #expect(removed.count == before, "\(name)")
        }

        func close() async {
            await store.close()
            files.remove()
        }
    }

    private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
        let fixture = try await Fixture()
        do {
            try await body(fixture)
        } catch {
            await fixture.close()
            throw error
        }
        await fixture.close()
    }

    // MARK: Removing

    @Test func notes() async throws {
        try await withFixture { f in
            let store = f.store
            let note = try await f.note()
            try await f.raises("edit a word away") { try await f.edit(note, "The plan") }
            try await f.raises("rename") { try await f.edit(note, "The plan", title: "Pier", after: 2) }
            try await f.raises("trash") { try await store.trashNote(id: note, at: f.start) }
            _ = try await store.restoreNote(id: note, at: f.start)
            try await f.raises("remove history") { try await store.removeNoteHistory(id: note) }
            try await f.raises("delete now") { try await store.deleteNoteNow(id: note) }

            let trashed = try await f.note()
            _ = try await store.trashNote(id: trashed, at: f.start)
            try await f.raises("delete from Trash") { try await store.deleteTrashedNoteNow(id: trashed) }
            let item = try await f.note()
            _ = try await store.trashNote(id: item, at: f.start)
            try await f.raises("delete an item of Trash") {
                let erased = try await store.deleteTrashedItem(id: item, kind: .note)
                #expect(erased)
            }
            let emptied = try await f.note()
            _ = try await store.trashNote(id: emptied, at: f.start)
            try await f.raises("empty Trash") { _ = try await store.emptyTrash() }

            let name = try await store.addAttachment(
                noteID: try await f.note(), name: "pier.png", contentType: "image/png", data: Data([1, 2, 3]),
                taint: .firstParty, at: f.start)
            let owner = try #require(try await store.libraryRows(.note).first)
            try await f.raises("discard an attachment") {
                try await store.discardUnreferencedAttachment(noteID: owner.id, name: name)
            }
        }
    }

    @Test func undo() async throws {
        try await withFixture { f in
            let store = f.store
            let edited = try await f.note()
            let added = try await store.commitNote(
                id: edited, title: "Plan", body: "The harbor plan and more", author: .owner,
                at: f.start.addingTimeInterval(1))
            try await f.raises("undo of added words") {
                let result = try await store.undoChangeSet(id: added, at: f.start.addingTimeInterval(2))
                #expect(result.state == .undone)
            }
            let created = try await f.note("A new note", title: "New")
            let set = try await store.withDatabase { db in
                try String.fetchOne(
                    db, sql: "SELECT change_set_id FROM change_field WHERE object_id = ?", arguments: [created])
            }
            try await f.raises("undo of a created note") {
                let result = try await store.undoChangeSet(
                    id: try #require(set), at: f.start.addingTimeInterval(1))
                #expect(result.state == .undone)
            }
        }
    }

    @Test func dictations() async throws {
        try await withFixture { f in
            let store = f.store
            let id = try await f.dictation()
            try await f.raises("correct") { try await store.setCorrectedText(id: id, text: "The old pier") }
            try await f.raises("correct again") { try await store.setCorrectedText(id: id, text: "The new pier") }
            try await f.raises("undo the AI edit") { try await store.setAIEditUndone(id: id, true) }
            try await f.raises("retry") { try await store.retryDictation(id: id, fields: textFields("A peer")) }
            try await f.raises("trash") { _ = try await store.trashDictations(ids: [id], at: f.start) }
            _ = try await store.restoreDictations(ids: [id], at: f.start)
            try await f.raises("delete") { try await store.deleteDictation(id: id) }
            _ = try await f.dictation()
            try await f.raises("trash all") { _ = try await store.trashAllDictations(at: f.start) }
            try await f.raises("delete all") { _ = try await store.deleteAllDictations() }
            _ = try await f.dictation()
            try await f.raises("retention") {
                try await store.applyDictationRetention(
                    keepSeconds: 60, audioSeconds: nil, untilTranscribed: false, at: f.start.addingTimeInterval(120))
            }
            #expect(try await store.libraryRows(.dictation).isEmpty)
        }
    }

    @Test func meetings() async throws {
        try await withFixture { f in
            let store = f.store
            let id = try await f.meeting()
            let summary = try await f.summary(of: id)
            let line = try #require(summary.lines.first)
            try await f.raises("edit a summary line") {
                _ = try await store.editMeetingSummaryLine(id: line.id, .text("In March"), at: f.start)
            }
            let action = try #require(summary.lines.last)
            try await f.raises("dismiss an action item") {
                _ = try await store.editMeetingSummaryLine(id: action.id, .status(.dismissed), at: f.start)
            }
            try await f.raises("remove a summary line") {
                _ = try await store.editMeetingSummaryLine(id: action.id, .remove, at: f.start)
            }
            try await store.replaceSegments(
                meetingID: id, track: .others, with: [.init(startMs: 700, endMs: 900, text: "Yes", speaker: 0)],
                engine: "ultra", ms: 1)
            let speaker = try #require(try await store.meetingSpeakers(id: id).first)
            // A label counts at every change, also one that keeps the old name as its beginning.
            try await f.raises("name a speaker") {
                _ = try await store.nameMeetingSpeakers(meetingID: id, names: [speaker.id: "Jon"], at: f.start)
            }
            try await f.raises("rename a speaker, keeping the old name") {
                _ = try await store.nameMeetingSpeakers(meetingID: id, names: [speaker.id: "Jonas"], at: f.start)
            }
            try await f.raises("rename a speaker") {
                _ = try await store.nameMeetingSpeakers(meetingID: id, names: [speaker.id: "Cameron"], at: f.start)
            }
            try await f.raises("name the other side") {
                _ = try await store.renameOthersSpeaker(id: id, label: "Jon", at: f.start)
            }
            try await f.raises("rename the other side, keeping the old name") {
                _ = try await store.renameOthersSpeaker(id: id, label: "Jonas", at: f.start)
            }
            try await f.raises("in person") { _ = try await store.setInPerson(id: id, true, at: f.start) }
            try await f.raises("not in person") { _ = try await store.setInPerson(id: id, false, at: f.start) }
            try await f.raises("another final pass") {
                try await store.replaceSegments(
                    meetingID: id, track: .me, with: [.init(startMs: 100, endMs: 600, text: "We agreed on May")],
                    engine: "ultra", ms: 1)
            }
            let segment = try #require(try await store.meetingSegments(id: id).first)
            try await f.raises("redact") {
                try await store.redactMeetingSegment(meetingID: id, segmentID: segment.id)
            }
            try await f.raises("trash") { _ = try await store.trashMeeting(id: id, at: f.start) }
            _ = try await store.restoreMeeting(id: id, at: f.start)
            try await f.raises("delete now") { try await store.deleteMeetingNow(id: id) }
        }
    }

    /// A speaker's typed name, which labels lines, so its first value counts too, and the links that show another name
    /// in its place (add-meeting-speakers D8).
    @Test func speakers() async throws {
        try await withFixture { f in
            let store = f.store
            let id = try await f.meeting()
            try await store.replaceSegments(
                meetingID: id, track: .others,
                with: [
                    .init(startMs: 700, endMs: 900, text: "Yes", speaker: 0),
                    .init(startMs: 900, endMs: 1_200, text: "No", speaker: 1),
                ], engine: "ultra", ms: 1)
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            try #require(speakers.count == 2)
            func name(_ name: String?) async throws {
                _ = try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: name], at: f.start)
            }
            try await f.raises("a first name") { try await name("Jon") }
            try await f.raises("another name") { try await name("Cameron") }
            try await f.raises("a cleared name") { try await name(nil) }
            try await f.raises("a line of another speaker") {
                try await store.withWrite { db in
                    try db.execute(
                        sql: "UPDATE transcript_segment SET speaker_id = ? WHERE text = 'No'", arguments: [speakers[0]])
                }
            }
            try await f.raises("two speakers joined") {
                try await store.withWrite { db in
                    try db.execute(
                        sql: "UPDATE meeting_speaker SET merged_into = ? WHERE id = ?",
                        arguments: [speakers[0], speakers[1]])
                }
            }
        }
    }

    /// Ask labels a linked speaker's lines with the person's name in People, so every edit there that shows another
    /// label counts, also one that writes the same name again (add-meeting-speakers task 3.3a).
    @Test func thePersonASpeakerIsLinkedTo() async throws {
        try await withFixture { f in
            let store = f.store
            let id = try await f.meeting()
            try await store.replaceSegments(
                meetingID: id, track: .others, with: [.init(startMs: 700, endMs: 900, text: "Yes", speaker: 0)],
                engine: "ultra", ms: 1)
            let speaker = try #require(try await store.meetingSpeakers(id: id).first).id
            func label() async throws -> String {
                let text = try #require(try await store.askMeetingTranscript(id: id)?.labelledText)
                return String(try #require(text.split(separator: "\n").last).prefix { $0 != ":" })
            }
            /// The count is up, and Ask reads another label than before.
            func raises(_ name: String, _ shown: String, _ body: () async throws -> Void) async throws {
                let old = try await label()
                try await f.raises(name, body)
                let new = try await label()
                #expect(new == shown && new != old, "\(name)")
            }

            var jon: GraphOwnerIdentity?
            try await f.isQuiet("add a person") {
                jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: f.start).identity
            }
            var person = try #require(jon)
            try await raises("link", "Jon") {
                try await store.linkMeetingSpeaker(meetingID: id, speakerID: speaker, person: person.id, at: f.start)
            }
            try await raises("rename, keeping the old name", "Jon Park") {
                person = try #require(
                    try await store.renameGraphIdentity(
                        id: person.id, expectedRevision: person.revision, to: "Jon Park", at: f.start)
                ).identity
            }
            var trash = ""
            try await raises("trash", "Others") {
                let edit = try await store.trashGraphIdentity(
                    id: person.id, expectedRevision: person.revision, at: f.start)
                (person, trash) = (edit.identity, edit.changeSetID)
            }
            try await raises("undo of the trash", "Jon Park") {
                _ = try await store.undoChangeSet(id: trash, at: f.start)
            }
            person = try #require(try await store.ownerGraphIdentity(id: person.id))
            try await raises("trash again", "Others") {
                person = try await store.trashGraphIdentity(
                    id: person.id, expectedRevision: person.revision, at: f.start
                ).identity
            }
            try await raises("restore", "Jon Park") {
                person = try await store.restoreGraphIdentity(
                    id: person.id, expectedRevision: person.revision, at: f.start
                ).identity
            }
            let cameron = try await store.createGraphIdentity(kind: .person, displayName: "Cameron", at: f.start)
                .identity
            var merge = ""
            try await raises("merge", "Cameron") {
                merge = try await store.mergeGraphIdentity(person, into: cameron, at: f.start)
            }
            try await raises("undo of the merge", "Jon Park") {
                _ = try await store.undoChangeSet(id: merge, at: f.start)
            }
            person = try #require(try await store.ownerGraphIdentity(id: person.id))
            try await raises("forget", "Others") {
                try await store.forgetGraphIdentity(id: person.id, expectedRevision: person.revision, at: f.start)
            }
            // The name counts by itself too, also one that keeps the old name as its beginning.
            try await f.raises("a longer name") {
                try await store.withWrite { db in
                    try db.execute(sql: "UPDATE entity SET display_name = display_name || ' Park'")
                }
            }
        }
    }

    @Test func chats() async throws {
        try await withFixture { f in
            let store = f.store
            let kept = try await askChat(store, text: "First", drafts: [(askDraft("a pasted page"), "page.txt")])
            try await f.raises("trash") { _ = try await store.trashConversation(id: kept.id, at: f.start) }
            _ = try await store.restoreConversation(id: kept.id, at: f.start)
            try await f.raises("delete now") { try await store.deleteConversationNow(id: kept.id) }
            try await askChat(store, text: "Second")
            try await f.raises("trash all") { _ = try await store.trashAllConversations(at: f.start) }
            try await askChat(store, text: "Third")
            try await f.raises("delete all") { _ = try await store.deleteAllConversationsNow() }
            try await askChat(store, text: "Fourth")
            try await f.raises("retention") {
                _ = try await store.applyAskRetention(keepDays: 1, at: askEpoch.addingTimeInterval(3 * 86_400))
            }
            #expect(try await askCount(store, "ask_conversation") == 0)
        }
    }

    @Test func trashAfterThirtyDays() async throws {
        try await withFixture { f in
            let note = try await f.note()
            _ = try await f.store.trashNote(id: note, at: f.start)
            try await f.raises("retention") {
                try await f.store.runRetention(at: f.start.addingTimeInterval(31 * 86_400))
            }
            #expect(try await f.store.noteBody(id: note) == nil)
        }
    }

    @Test func forgetting() async throws {
        try await withFixture { f in
            let store = f.store
            let person = try await store.createGraphIdentity(
                kind: .person, displayName: "Jon Harbor", at: f.start
            ).identity
            try await f.raises("forget a person") {
                try await store.forgetGraphIdentity(id: person.id, expectedRevision: person.revision, at: f.start)
            }
            try await store.beginVaultImport(sourceID: "source", at: f.start)
            try await store.importVaultNote(
                VaultImportNote(
                    sourceID: "source", entryID: "one", noteID: "one", title: "Imported", body: "imported words",
                    folders: [], clipping: false, occurrences: []), at: f.start)
            try await store.finishVaultImport(sourceID: "source")
            let preview = try #require(try await store.vaultForgetPreview(sourceID: "source"))
            try await f.raises("forget an import") {
                _ = try await store.forgetVaultSource(confirming: preview)
            }
            _ = try await store.addWord(term: "Harborline", at: f.start)
            let word = try #require(try await store.dictionaryEntries().first)
            try await f.raises("remove a word") { _ = try await store.removeWords(ids: [word.id], at: f.start) }
        }
    }

    /// Every way a memory stops being read (add-agent-memory). Saving one takes nothing away.
    @Test func memories() async throws {
        try await withFixture { f in
            let store = f.store
            let later = f.start.addingTimeInterval(10 * 86_400)
            let id = try await store.tell("Jon leads the harbor", at: f.start)
            try await f.isQuiet("save") { try await store.tell("The pier is red", at: f.start) }
            let changed = "Cameron leads the harbor"
            try await f.raises("replace") {
                try await store.changeMemory(id: id, to: changed, marks: typed(changed), on: nil, at: later)
            }
            let corrected = "Cameron leads the pier"
            try await f.raises("correct") {
                try await store.correctMemory(id: id, to: corrected, marks: typed(corrected), at: later)
            }
            try await f.raises("end") { try await store.endMemory(id: id, on: on("2027-01-25"), at: later) }

            let sent = try await store.ask(toRemember: "Jon sails", at: f.start)
            let copy = try await store.branchConversation(throughVersionID: sent.version.id, at: f.start)
            let saved = try await store.saveMemory(
                "Jon sails", kind: .fact, from: .asked(versionID: sent.version.id, range: sent.words), confirmed: false,
                at: f.start)
            guard case .saved(_, let changeSet) = saved else {
                Issue.record("not saved")
                return
            }
            try await f.raises("undo of a new memory") {
                let result = try await store.undoChangeSet(id: changeSet, at: f.start)
                #expect(result.state == .undone)
            }
            let again = try await store.save(
                "Jon sails", from: .asked(versionID: sent.version.id, range: sent.words), at: f.start)
            try await f.raises("forget") { try await store.forget(again) }
            let copied = try #require(try await store.conversation(id: copy)?.selectedPath().first)
            #expect(copied.text == "[forgotten]")

            try await f.raises("a chat that expires, whose memory stays") {
                _ = try await store.applyAskRetention(keepDays: 1, at: later)
            }
            #expect(try await store.memories(includingPast: true).isEmpty == false)
            try await f.raises("forget all") {
                try await store.forgetMemory(try await store.memoryForgetQuestion(id: nil), eraseDictation: true)
            }
            #expect(try await store.memories(includingPast: true).isEmpty)
        }
    }

    // MARK: The commit

    /// Not earlier: a request could take the new count and still read the old text.
    @Test func theCountRisesWithTheCommitAndOnlyThen() async throws {
        try await withFixture { f in
            let note = try await f.note()
            let removed = f.removed
            let before = removed.count
            try await f.store.withWrite { db in
                try db.execute(sql: "DELETE FROM note WHERE id = ?", arguments: [note])
                #expect(removed.count == before)
            }
            #expect(removed.count == before + 1)

            let kept = try await f.note()
            struct Stop: Error {}
            let count = removed.count
            await #expect(throws: Stop.self) {
                try await f.store.withWrite { db in
                    try db.execute(sql: "DELETE FROM note WHERE id = ?", arguments: [kept])
                    throw Stop()
                }
            }
            // The next commit does not count what was rolled back.
            _ = try await f.note("Another note", title: "Another")
            #expect(removed.count == count)
            try await f.raises("after a rollback") { try await f.store.deleteNoteNow(id: kept) }
        }
    }

    /// A second library in the same process, or the same one opened again, goes on from the same count.
    @Test func theCountOutlivesTheLibrary() async throws {
        let files = StoreFixture()
        defer { files.remove() }
        #expect(files.store().removedText === files.store().removedText)
        let f = try await Fixture()
        try await f.store.deleteNoteNow(id: try await f.note())
        let count = f.removed.count
        #expect(count > 0)
        await f.store.close()
        try await f.store.open()
        #expect(f.removed.count >= count)
        try await f.raises("after opening again") { try await f.store.deleteNoteNow(id: try await f.note()) }
        await f.close()
    }

    // MARK: Who hears of it

    /// The model service is told of every rise. One that was busy hears the newest count, not a list.
    @Test(.timeLimit(.minutes(2))) func aListenerHearsTheCountOfEveryCommitThatRemovedText() async throws {
        try await withFixture { f in
            let kept = try await f.note()
            let gone = try await f.note(title: "Pier")
            f.removed.raise()
            var counts = f.removed.counts.makeAsyncIterator()
            #expect(await counts.next() == f.removed.count)
            try await f.store.deleteNoteNow(id: gone)
            #expect(await counts.next() == f.removed.count)
            let before = f.removed.count
            try await f.edit(kept, "The plan")
            try await f.edit(kept, "The harbor", after: 2)
            #expect(f.removed.count >= before + 2)
            #expect(await counts.next() == f.removed.count)
        }
    }

    /// Two threads can raise the count at once, a commit and a switch in Settings. A listener that ended on the older
    /// of the two would tell the service a count that a question from before the newer one also carries.
    @Test(.timeLimit(.minutes(2))) func aListenerEndsOnTheNewestCountWhenManyRaiseIt() async {
        let removed = RemovedText()
        for round in 1...50 {
            var counts = removed.counts.makeAsyncIterator()
            _ = await counts.next()
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<8 {
                    group.addTask { for _ in 0..<50 { removed.raise() } }
                }
            }
            #expect(removed.count == round * 400)
            #expect(await counts.next() == removed.count)
        }
    }

    // MARK: What removes nothing

    @Test func addingAndReadingIsQuiet() async throws {
        try await withFixture { f in
            let store = f.store
            let note = try await f.note("One")
            try await f.isQuiet("more text at the end") { try await f.edit(note, "One\nTwo") }
            let indexed = "---\naliases: Pier\nstatus: [[Plan]]\n---\n#harbor [[Plan]] [[Later]]"
            let linked = try await f.note(indexed, title: "Linked")
            try await f.isQuiet("more text in a note with names and links") {
                try await f.edit(linked, indexed + "\nTwo", title: "Linked")
            }
            try await f.raises("a name of the note goes") {
                let shorter = indexed.replacingOccurrences(of: "aliases: Pier\n", with: "")
                try await f.edit(linked, shorter + "\nTwo", title: "Linked", after: 2)
            }
            // SQLite's length of a text ends at a NUL, so such a text counts with every change.
            let odd = try await f.note("One\0two", title: "Odd")
            try await f.raises("words behind a NUL go") { try await f.edit(odd, "One\0", title: "Odd", after: 2) }
            // Words put between others count too: the store cannot tell them from words that were replaced.
            try await f.raises("more text in the middle") { try await f.edit(note, "One and\nTwo", after: 2) }
            try await f.isQuiet("new items") {
                _ = try await f.note("#harbor [[Plan]]", title: "Second")
                let dictated = UUID()
                try await beginJournal(store, id: dictated, at: f.start)
                try await store.appendJournal(id: dictated, samples: [Float](repeating: 0.1, count: 16_000))
                try await store.finishDictationJournal(id: dictated, text: textFields("The pier"))
                _ = try await store.createFolder(name: "Projects", parentID: nil, at: f.start)
                _ = try await store.addWord(term: "Harborline", at: f.start)
            }
            let meeting = try await f.meeting()
            _ = try await f.summary(of: meeting)
            try await f.isQuiet("reading for search and names") { try await f.index() }
        }
    }

    /// Else no answer could ever keep its prompt for the next one.
    @Test func aWholeQuestionAndAnswerIsQuiet() async throws {
        try await withFixture { f in
            let store = f.store
            let note = try await f.note("The harbor opens in March")
            try await f.index()
            let source = AskSourceRecord(
                number: 1, kind: "note", itemID: note, excerpt: "opens in March", title: "Plan")
            let thread = try await askChat(store, text: "First", drafts: [(askDraft("a pasted page"), "page.txt")])
            let before = try #require(thread.selectedPath().last)
            try await f.isQuiet("a second question") {
                let version = AskVersion(
                    id: UUID().uuidString, turnID: UUID().uuidString, ordinal: 1, text: "When does it open?",
                    sentAt: askEpoch, lookIn: askScope(), attachments: [], reply: nil)
                try await store.appendTurn(
                    conversationID: thread.id, parentVersionID: before.id, version: version, attachments: [])
                let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
                try await store.setReplyEvidence(id: reply, evidence: .init(kinds: ["note"], passages: 1, items: 1))
                try await store.updateReplyText(id: reply, text: "")
                try await store.registerAskMeetingInputs(
                    replyID: reply, sources: [source], previousReplies: [try #require(before.reply)])
                // The last draft is not the text that is kept.
                for text in ["It opens", "It opens in March ", "It opens in March [1][2].\n"] {
                    try await store.updateReplyText(id: reply, text: text)
                }
                try await store.finishReply(
                    id: reply, state: .done, text: "It opens in March [1].", modelID: "test-model", durationMs: 1,
                    sources: [source], at: askEpoch)
            }
            try await f.raises("an answer that was finished") {
                try await store.withWrite { db in
                    try db.execute(sql: "UPDATE ask_reply SET text = 'It opens' WHERE state = 'done'")
                }
            }
        }
    }

    /// A draft is in no prompt of its own chat (`AskRunnerTests.aReplyStillBeingWrittenIsInNoPrompt`). A branch made
    /// while it is written holds a finished copy, and that one counts like any answer.
    @Test func aDraftIsQuietAndItsCopyInABranchCounts() async throws {
        try await withFixture { f in
            let store = f.store
            let thread = try await askChat(store, text: "First")
            let question = try #require(thread.selectedPath().last)
            let version = AskVersion(
                id: UUID().uuidString, turnID: UUID().uuidString, ordinal: 1, text: "When does it open?",
                sentAt: askEpoch, lookIn: askScope(), attachments: [], reply: nil)
            try await store.appendTurn(
                conversationID: thread.id, parentVersionID: question.id, version: version, attachments: [])
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
            try await store.updateReplyText(id: reply, text: "It opens in March, or maybe")
            let branch = try await store.branchConversation(throughVersionID: version.id, at: askEpoch)
            try await f.isQuiet("a shorter answer, and one that is stopped") {
                try await store.updateReplyText(id: reply, text: "It opens")
                try await store.finishReply(
                    id: reply, state: .stopped, text: "", modelID: nil, durationMs: nil, sources: [], at: askEpoch)
            }
            let copy = try #require(try await store.conversation(id: branch)?.selectedPath().last?.reply)
            #expect(copy.state == .stopped && copy.text == "It opens in March, or maybe")
            try await f.raises("the copy") { try await store.deleteConversationNow(id: branch) }
        }
    }

    // MARK: Every column

    /// Text that cannot go without a watched column losing it in the same commit, or that no prompt can hold.
    private static let copies: [String: (columns: Set<String>, reason: String)] = [
        "note_alias": (["alias", "alias_key"], "read from the note's body, and written with it"),
        "note_property": (["name_key"], "read from the note's body, and written with it"),
        "edge": (
            ["src_key", "dst_key", "type"], "the keys of two graph nodes, and a property's name from the note's body"
        ),
        "graph_layout": (["node_key"], "the key of a graph node"),
        "activity_day": (["node_key"], "the key of a graph node"),
        "entity": (["node_key"], "the key of a graph node"),
        "semantic_passage": (["embedding"], "numbers from a passage or a dictation; nothing puts them in a prompt"),
    ]

    /// Ids, codes, times, numbers, hashes and keys. `noOtherColumnHoldsWords` looks into each.
    private static let wordless = """
        activity_day: source_kind day evidence_count lineage_id
        ask_blob: hash file_id wrapped_file_key kind uti byte_count page_count line_count created_at
        ask_conversation: id created_at updated_at last_model_id
        ask_reply: id version_id state started_at finished_at model_id duration_ms evidence_kinds \
          evidence_passages evidence_items failure evidence_dates taint
        ask_reply_meeting_input: reply_id meeting_id generation
        ask_reply_memory: reply_id version_id
        ask_reply_retrieval_input: reply_id chunk_id
        ask_retrieval_citation: reply_id number chunk_id span_offsets folder_scope
        ask_source: reply_id number kind item_id span_start span_end item_date meeting_generation
        ask_step: id reply_id ordinal turn_id tool server_id state item_kind item_id item_count created_at
        ask_turn: id conversation_id parent_version_id created_at
        agent_input_span: version_id ordinal start_utf16 end_utf16 origin taint source_kind source_id source_revision
        ask_version: id turn_id ordinal sent_at selected copied_from
        ask_version_attachment: version_id ordinal blob_hash own_writing
        attachment: id note_id content_type byte_count sha256 file_key relative_path taint created_at
        calendar_graph_cursor: generation source_id calendar_id next_start
        calendar_graph_grant: id revision start_at end_at time_zone
        calendar_graph_grant_scope: grant_id source_id calendar_id
        calendar_graph_invitee: occurrence_id position
        calendar_graph_occurrence: id generation source_id calendar_id item_id original start_at end_at \
          time_zone
        change_field: id change_set_id object_kind field_name before_version_id after_version_id
        change_set: id seq created_at author turn_id message_key message_refs undo_state pin_until
        contacts_graph_grant: id revision
        contacts_graph_name: generation position
        cooccur_event: kind episode revision lhs rhs lhs_mention rhs_mention lhs_member rhs_member resolved
        dictation: id created_at expires_at bundle_id state language mode engine audio_ms decode_ms outcome \
          cleanup_model cleanup_ms recovered previous_engine previous_decode_ms previous_cleanup_model \
          previous_cleanup_ms previous_ai_edit_undone speech_ms word_count tz_offset_min previous_speech_ms \
          previous_word_count field_group_id created_at_fraction
        dictation_previous_replacement: dictation_id ordinal occurrence kind source note undone
        dictation_publication: dictation_id recording_id
        dictation_replacement: dictation_id ordinal occurrence kind source note undone
        dictionary_alias: id entry_id source learned_via count last_seen_at
        dictionary_entry: id source starred created_at last_used_at hit_count
        distinct_pair: lhs rhs lineage_id
        edge: id layer valid_from valid_from_zone valid_to valid_to_zone recorded_at \
          expired_at status confidence author change_set_id scope_key
        edge_evidence: id edge_id episode_kind episode_id chunk_id span_start span_end observed_at quote_hash \
          taint
        entity: id kind lineage_id
        entity_alias: id entity_id kind scope confirmed lineage_id
        entity_email: id entity_id lineage_id member_id source_kind taint confirmed grounding
        export_receipt: export_id phase kind proof
        folder: id parent_id created_at
        graph_alias_revision: change_id logical_revision alias_id entity_id lineage_id active
        graph_dependency: lineage_id member_id
        graph_edge_lineage: evidence_id lineage_id
        graph_identity_revision: change_id ordinal operation entity_id other_id status lineage_id
        graph_layout: layout version id pin_revision x y pinned
        graph_lineage: id primary_member generation
        graph_meeting_seed: id after_id
        graph_membership: id kind source_id revision scope occurrence block_id start_utf16 end_utf16 \
          observed_at taint note_id
        graph_name_candidate: source_key block_id name_hash revision kind full_name occurrences start_utf16 \
          end_utf16
        graph_name_choice: source_key name_hash entity_id decision
        graph_name_dismissal: name_hash dismissed
        graph_name_dismissal_source: name_hash source_key
        graph_name_scan: source_key revision
        graph_named_view: id revision
        graph_named_view_change_tag: change_id tag_id
        graph_named_view_tag: view_id tag_id
        graph_node: kind note_id created_at
        graph_note_seed: id after_id
        graph_review: dedup_key kind lineage_id
        graph_source_generation: id source revision state remaining contact_count
        graph_work: kind source_id revision generation cursor block_id priority
        learn_candidate: id count first_seen_at last_seen_at dismissed
        learned_source: object_kind object_id dictation_id forgotten_at
        mcp_server: id kind created_at connected_at
        mcp_tool: server_id digest
        meeting: id created_at started_at ended_at state calendar_series_key occurrence_date \
          others_captured auto_stop_reason language duration_ms final_engine final_ms final_stopped_ms \
          retrieval_revision compares_voices
        meeting_calendar_proof: meeting_id grant_id revision source_id calendar_id item_id original
        meeting_purge_pending: relative_path
        meeting_redaction_span: meeting_id start_ms end_ms
        meeting_span: id meeting_id track start_ms end_ms reason
        meeting_speaker: id meeting_id track ordinal named_by
        meeting_summary: id meeting_id created_at template model_id model_ms transcript_key \
          redaction_generation dropped_lines
        meeting_summary_evidence: line_id ordinal block_id
        meeting_summary_line: id summary_id kind position due_day taint touched written_in
        memory: id memory_id kind made taint valid_from from_precision from_zone valid_to to_precision to_zone \
          recorded_at replace_answered
        memory_source: version_id ordinal kind source_id revision block_id start_utf16 end_utf16 observed_at taint
        mention: id lineage_id member_id source_kind taint entity_id resolved
        note: id created_at current_version_id folder_id daily_date indexed_at retrieval_revision
        note_alias: note_id
        note_property: note_id
        note_tag: note_id tag_id
        note_version: id note_id created_at taint_runs
        note_version_section: version_id note_id ordinal section_hash
        property_type: type
        recording: id subject_kind subject_id created_at audio_expires_at sample_rate channel_count \
          frame_count byte_count relative_path wrapped_file_key track start_offset_ms
        retrieval_chunk: id kind source_id revision generation ordinal note_id meeting_id taint observed_at \
          valid_from valid_until
        retrieval_projection: kind source_id revision version_id piece_offset
        retrieval_seed: kind after_id
        retrieval_span: chunk_id window_start source_start utf16_length section_ordinal section_hash block_id \
          track provenance start_at end_at
        retrieval_work: kind source_id revision generation operation queued_at
        section_blob: hash stored_bytes ref_count
        section_seen: note_id section_hash first_written_at
        semantic_passage: id space_id chunk_id dictation_id start_offset utf16_length
        semantic_space: id identity dimensions
        snippet: id created_at updated_at use_count
        source: id kind created_at status
        source_asset: id source_id entry_id kind byte_count sha256 file_key
        source_attachment: note_id attachment_id sidecar
        source_item: source_id note_id entry_id clipping
        source_occurrence: version_id ordinal utf16_start utf16_length syntax pending_note_id target_note_id \
          target_attachment_id
        source_version: version_id note_id provenance
        suppression: scope rule_key lineage_id
        tag: id created_at
        transcript_block: id meeting_id track start_ms end_ms byte_start byte_count
        transcript_block_part: block_id ordinal segment_id
        transcript_segment: id meeting_id track pass start_ms end_ms taint gated speaker_moved
        vault_recovery_confirmation: singleton envelope_digest proof
        vocabulary_tombstone: id created_at
        writing_sign: id kind trait value source dictation_id day
        """

    /// Every watched column alone, on a copy of its table (audit run-1): text that only grows is quiet, also after white
    /// space at its end; text that shrinks, changes or goes, and a row deleted for any one of its word columns, count.
    /// A label column counts at every change. A hide counts when set, changed and set back to NULL.
    @Test func everyWatchedColumnCountsAlone() throws {
        let queue = try DatabaseQueue()
        let removed = RemovedText()
        try queue.writeWithoutTransaction { db in
            for (table, columns) in RemovedText.tables {
                let names = Set(columns.words + columns.hides + (columns.settled == nil ? [] : ["state"]))
                try db.execute(sql: "CREATE TABLE \(table) (\(names.sorted().joined(separator: ", ")))")
            }
            try removed.watch(db)
        }
        func expect(_ label: String, _ sql: String, raises: Bool) throws {
            let before = removed.count
            try queue.write { db in try db.execute(sql: sql) }
            #expect(removed.count == before + (raises ? 1 : 0), "\(label)")
        }
        for (table, columns) in RemovedText.tables {
            let (state, done) = columns.settled == nil ? ("", "") : (", state", ", 'done'")
            for word in columns.words {
                // Only a lost word counts, unless the column is a label.
                let label = columns.hides.contains(word)
                let name = "\(table).\(word)"
                try queue.write { db in
                    try db.execute(sql: "DELETE FROM \(table)")
                    try db.execute(sql: "INSERT INTO \(table) (\(word)\(state)) VALUES ('abc  '\(done))")
                }
                try expect(
                    "\(name) grows after white space", "UPDATE \(table) SET \(word) = 'abc\nmore'", raises: label)
                try expect("\(name) grows", "UPDATE \(table) SET \(word) = 'abc\nmore words'", raises: label)
                try expect("\(name) shrinks", "UPDATE \(table) SET \(word) = 'abc'", raises: true)
                try expect("\(name) changes case", "UPDATE \(table) SET \(word) = 'ABC'", raises: true)
                try expect("\(name) goes", "UPDATE \(table) SET \(word) = NULL", raises: true)
                try expect("\(name) comes", "UPDATE \(table) SET \(word) = 'x'", raises: label)
                try expect("\(name) row deleted", "DELETE FROM \(table)", raises: true)
                if columns.settled != nil {
                    try queue.write { db in
                        try db.execute(sql: "INSERT INTO \(table) (\(word), state) VALUES ('abc', 'writing')")
                    }
                    try expect("\(name) draft shrinks", "UPDATE \(table) SET \(word) = 'a'", raises: label)
                    try expect("\(name) draft deleted", "DELETE FROM \(table)", raises: true)
                }
            }
            for hide in columns.hides where !columns.words.contains(hide) {
                let name = "\(table).\(hide)"
                try queue.write { db in
                    try db.execute(sql: "DELETE FROM \(table)")
                    try db.execute(sql: "INSERT INTO \(table) (\(hide)) VALUES (NULL)")
                }
                try expect("\(name) set", "UPDATE \(table) SET \(hide) = 1", raises: true)
                try expect("\(name) same", "UPDATE \(table) SET \(hide) = 1", raises: false)
                try expect("\(name) changed", "UPDATE \(table) SET \(hide) = 2", raises: true)
                try expect("\(name) back to NULL", "UPDATE \(table) SET \(hide) = NULL", raises: true)
                try expect("\(name) row without words deleted", "DELETE FROM \(table)", raises: false)
            }
        }
    }

    /// A new table or column fails here until it is watched or named above.
    @Test func everyColumnIsSorted() async throws {
        var sorted: [String: Set<String>] = [:]
        for line in Self.wordless.split(separator: "\n") {
            let parts = line.split(separator: ":")
            sorted[String(parts[0])] = Set(parts.count > 1 ? parts[1].split(separator: " ").map(String.init) : [])
        }
        for (table, copy) in Self.copies { sorted[table, default: []].formUnion(copy.columns) }
        for (table, columns) in RemovedText.tables {
            let watched = Set(columns.words + columns.hides)
            #expect(sorted[table, default: []].isDisjoint(with: watched), "\(table)")
            sorted[table, default: []].formUnion(watched)
        }
        try await withFixture { f in
            let schema = try await Self.schema(f.store)
            #expect(schema.mapValues { Set($0) } == sorted)
        }
    }

    /// A search index is a virtual table over a watched one, and SQLite keeps its own tables for it.
    private static func schema(_ store: LocalStore) async throws -> [String: [String]] {
        try await store.withDatabase { db in
            let tables = try String.fetchAll(
                db, sql: "SELECT name FROM pragma_table_list WHERE schema = 'main' AND type = 'table'")
            return try Dictionary(
                uniqueKeysWithValues: tables.filter { !$0.hasPrefix("sqlite_") && $0 != "grdb_migrations" }.map {
                    ($0, try db.columns(in: $0).map(\.name))
                })
        }
    }

    /// The triggers do not fire for a row that REPLACE removes: a statement, a conflict clause of a table or column in a
    /// migration, or GRDB's conflict policies.
    @Test func theStoreNeverReplacesARow() throws {
        let replaces =
            #"(?i)\bOR\s+REPLACE\b|\bREPLACE\s+INTO\b|\bON\s+CONFLICT\s+REPLACE\b|"#
            + #"(onConflict|insert|update|conflictResolution):\s*\.replace\b|ConflictResolution\s*\.\s*replace\b"#
        for sample in [
            "INSERT OR REPLACE INTO t", "replace into t", "id TEXT PRIMARY KEY ON CONFLICT REPLACE",
            "UNIQUE (a, b) on conflict replace", "onConflict: .replace", "PersistenceConflictPolicy(insert: .replace)",
            "Database.ConflictResolution.replace",
        ] {
            #expect(sample.range(of: replaces, options: .regularExpression) != nil, "\(sample)")
        }
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/HaloData")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var read = 0
        for case let file as URL in files where ["swift", "sql"].contains(file.pathExtension) {
            let comment = file.pathExtension == "sql" ? "--" : "//"
            let text = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(comment) }.joined(separator: "\n")
            #expect(text.range(of: replaces, options: .regularExpression) == nil, "\(file.lastPathComponent)")
            read += 1
        }
        #expect(read > 50)
    }

    /// Tables that `fill` leaves empty.
    private static let notFilled: [String: String] = [
        "activity_day": "nothing writes it yet", "cooccur_event": "nothing writes it yet",
        "distinct_pair": "nothing writes it yet", "entity_email": "nothing writes it yet",
        "suppression": "nothing writes it yet",
        "meeting_purge_pending": "a file name made of ids, gone when the purge ends",
        "dictation_publication": "two ids, gone when the dictation is published",
        "retrieval_work": "a queue of ids and revisions",
        "vault_recovery_confirmation": "a digest and a proof of the recovery key",
    ]

    @Test func noOtherColumnHoldsWords() async throws {
        try await withFixture { f in
            let schema = try await Self.schema(f.store)
            var filled: Set<String> = []
            var held: Set<String> = []
            try await Self.fill(f, with: "zqharbor") {
                let found = try await f.store.withDatabase { db in
                    var tables: Set<String> = []
                    var columns: Set<String> = []
                    for (table, names) in schema {
                        guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM \(table))") == true else {
                            continue
                        }
                        tables.insert(table)
                        for name in names
                        where try Bool.fetchOne(
                            db,
                            sql: """
                                SELECT EXISTS(SELECT 1 FROM \(table)
                                WHERE instr(lower(CAST(\(name) AS TEXT)), ?1)
                                  OR instr(CAST(\(name) AS BLOB), CAST(?1 AS BLOB)))
                                """, arguments: ["zqharbor"]) == true
                        {
                            columns.insert("\(table).\(name)")
                        }
                    }
                    return (tables, columns)
                }
                filled.formUnion(found.0)
                held.formUnion(found.1)
            }
            let watched = RemovedText.tables.flatMap { table, columns in columns.words.map { "\(table).\($0)" } }
            let copied = Self.copies.flatMap { table, copy in copy.columns.map { "\(table).\($0)" } }
            #expect(held.subtracting(watched).subtracting(copied).sorted() == [])
            #expect(Set(schema.keys).subtracting(filled) == Set(Self.notFilled.keys))
            // The probe finds what is there.
            #expect(held.isSuperset(of: ["note.body", "ask_source.excerpt", "calendar_graph_occurrence.title"]))
        }
    }

    /// Puts `word` into every text that the store takes. `look` runs while the queues are full and at the end.
    private static func fill(_ f: Fixture, with word: String, look: () async throws -> Void) async throws {
        let store = f.store
        let start = f.start
        // Notes.
        _ = try await store.createFolder(name: "\(word) folder", parentID: nil, at: start)
        let text =
            "---\naliases: \(word) alias\n\(word): [[\(word) value]]\ntags: \(word)\n---\n# \(word)\n"
            + "\(word) Jon Harbor [[\(word) ghost#\(word)|\(word)]] #\(word)/tag ![[\(word).png]]"
        let note = try await f.note(text, title: "\(word) plan")
        try await store.setPropertyType(name: word, type: .text, at: start)
        try await store.addAttachment(
            noteID: note, name: "\(word).png", contentType: "image/png", data: Data([1]), taint: .firstParty, at: start)
        try await f.edit(note, text + "\nmore \(word)", title: "\(word) new")
        // Dictations and personalization.
        let id = UUID()
        try await store.beginDictationJournal(
            id: id, createdAt: start, language: "en", mode: "pushToTalk", appName: word, bundleID: "com.example",
            expiresAt: start.addingTimeInterval(400 * 86_400), audioExpiresAt: nil)
        func fields(_ text: String) -> DictationTextFields {
            DictationTextFields(
                rawText: text, cleanedText: "\(text) cleaned", cleanupModel: "rules", cleanupMilliseconds: 1,
                engine: "ultra", language: "en", audioMilliseconds: 1, decodeMilliseconds: 1,
                replacements: [
                    StoredReplacement(
                        original: "\(word) one", replacement: word, occurrence: 0, kind: .fuzzy, source: .dictionary)
                ])
        }
        try await store.appendJournal(id: id, samples: [Float](repeating: 0.1, count: 16_000))
        try await store.finishDictationJournal(id: id, text: fields("\(word) dictated"))
        let dictation = id.uuidString.lowercased()
        try await store.setCorrectedText(id: dictation, text: "\(word) corrected")
        try await store.retryDictation(id: dictation, fields: fields("\(word) again"))
        _ = try await store.undoReplacement(dictationID: dictation, ordinal: 0, at: start)
        _ = try await store.addWord(term: "\(word) term", aliases: ["\(word) spoken"], at: start)
        _ = try await store.addSnippet(trigger: "\(word) sign", expansion: "\(word) regards", at: start)
        _ = try await store.recordCandidate(
            wrong: "\(word)a", right: "\(word)b", from: .dictation(dictation), at: start)
        try await store.recordWritingSigns(
            [StyleSign(trait: .finalPeriod, value: .keep)], kind: .email, source: .correction,
            from: .dictation(dictation), at: start)
        // Meetings.
        let meeting = try await f.meeting("\(word) agreed with Jon Harbor")
        _ = try await f.summary(of: meeting, with: word)
        try await store.addSpan(meetingID: meeting, MeetingSpan(track: .me, startMs: 0, endMs: 50, reason: .rebuild))
        let other = try await f.meeting("\(word) secret")
        try await store.replaceSegments(
            meetingID: other, track: .others, with: [.init(startMs: 700, endMs: 900, text: "Yes", speaker: 0)],
            engine: "ultra", ms: 1)
        let speaker = try #require(try await store.meetingSpeakers(id: other).first)
        try await store.nameMeetingSpeakers(meetingID: other, names: [speaker.id: "\(word) Jon"], at: start)
        let segment = try #require(try await store.meetingSegments(id: other).first)
        try await store.redactMeetingSegment(meetingID: other, segmentID: segment.id)
        try await look()
        try await f.index()
        // Ask.
        let passage = try #require(
            try await store.retrievalLexicalPage(
                .init(query: .init(terms: [.init(text: word)]), notes: .all, meetings: false)
            ).passages.first)
        let thread = try await askChat(
            store, text: "\(word) asked", drafts: [(askDraft("\(word) page"), "\(word).txt")])
        let first = try #require(thread.selectedPath().last)
        var scope = askScope()
        scope.choose(item: AskScope.Item(id: "folder", name: "\(word) folder"))
        let version = AskVersion(
            id: UUID().uuidString, turnID: UUID().uuidString, ordinal: 1, text: "\(word) more", sentAt: start,
            lookIn: scope, attachments: [], reply: nil)
        try await store.appendTurn(
            conversationID: thread.id, parentVersionID: first.id, version: version, attachments: [])
        // Memory (add-agent-memory): a fact the owner typed in Ask, which the reply reads.
        let memory = try await store.tell("\(word) leads the harbor", at: start)
        let remembered = try #require(try await store.memories().first { $0.memoryID == memory })
        let reply = try await store.beginReply(versionID: version.id, at: start)
        let transcript = AskSourceRecord(
            number: 2, kind: "meeting", itemID: meeting, excerpt: word, title: word, meetingGeneration: 0)
        try await store.registerAskMeetingInputs(
            replyID: reply, sources: [transcript], previousReplies: [], memories: [remembered.id])
        try await store.registerAskRetrievalInputs(replyID: reply, citations: [1: passage.citation])
        try await store.finishReply(
            id: reply, state: .done, text: word, modelID: "test-model", durationMs: 1,
            sources: [AskSourceRecord(number: 1, kind: "note", itemID: note, excerpt: word, title: word), transcript],
            at: start)
        // A card that waits holds its frozen call (add-agent-tools D8).
        try await store.saveStep(
            AskStepWrite(replyID: reply, tool: "add_to_note"), state: .proposed, itemKind: "note", itemID: note,
            arguments: #"{"item":1,"text":"\#(word) step"}"#, at: start)
        // Names.
        func person(_ name: String) async throws -> GraphOwnerIdentity {
            try await store.createGraphIdentity(kind: .person, displayName: name, at: start).identity
        }
        let scopeOfNames = GraphEvidenceScope(
            notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true)
        let found = try #require(try await store.graphNameSuggestions(scope: scopeOfNames).first)
        _ = try await store.dismissGraphNameSuggestion(found, at: start)
        let pat = try await person("\(word) person")
        let company = try await store.createGraphIdentity(
            kind: .company, displayName: "\(word) firm", at: start
        ).identity
        _ = try await store.createWorksAt(
            person: pat, company: company, start: .init(instant: start, zone: "UTC", precision: .instant), at: start)
        let jon = try await person("\(word) else")
        for owner in [pat, jon] { _ = try await store.confirmGraphAlias("\(word) coach", for: owner, at: start) }
        _ = try await f.note("\(word) coach called \(word) person.", title: "\(word) call")
        try await f.index()
        let item = try #require(try await store.graphInbox(scope: scopeOfNames).first)
        _ = try await store.answerGraphInboxItem(item, with: pat, scope: scopeOfNames, at: start)
        let layout = GraphLayoutAccess(
            scope: scopeOfNames, time: .during(nil), generation: try await store.vaultExportGeneration(),
            presentationID: try #require(await store.graphPresentationFence.presentationID))
        _ = try await store.setGraphPin(
            .web, position: GraphLayoutPosition(id: pat.id, x: 1, y: 1, pinned: true), access: layout, at: start)
        _ = try await store.saveGraphNamedView(
            GraphNamedViewSettings(
                name: "\(word) view", range: .relative(.last7Days), asOf: start, tagPaths: ["\(word)/tag"],
                layout: .strata, mode: .list), generation: try await store.vaultExportGeneration(), at: start)
        let contacts = try await store.grantContactsGraphAccess()
        let names = try await store.beginContactsGraphRefresh(revision: contacts) { true }
        try await store.stageContactsGraph(["\(word) contact"], startingAt: 0, refresh: names) { true }
        try await store.publishGraphSource(names, completedContactCount: 1) { true }
        // A calendar, looked at while its pages are coming in.
        let calendar = CalendarGraphScope(sourceID: "A", calendarID: "1")
        let grant = try await store.grantCalendarGraphAccess(scopes: [calendar], endingAt: start, calendar: .current)
        let permit = try #require(try await store.meetingCalendarPermit())
        _ = try await store.createMeeting(
            createdAt: start, title: word, sourceApp: word, inPerson: false, language: nil,
            calendarSeriesKey: "series", occurrenceDate: start,
            calendarProof: MeetingCalendarProof(permit: permit, scope: calendar, itemID: "item", original: start))
        let refresh = try await store.beginCalendarGraphRefresh(grant: grant, endingAt: start, calendar: .current) {
            true
        }
        let page = try await store.admitCalendarGraphPage(
            refresh: refresh, scope: calendar, interval: DateInterval(start: grant.interval.start, duration: 86_400))
        let event = CalendarGraphOccurrence(
            itemID: "item", original: nil, title: "\(word) review",
            interval: DateInterval(start: grant.interval.start.addingTimeInterval(60), duration: 60), timeZone: nil,
            inviteeNames: ["\(word) guest"])
        try await store.stageCalendarGraph([event], page: page, refresh: refresh) { true }
        // A connected tool.
        try await store.addMCPServer(
            MCPServerRecord(
                id: "mcp", name: word, kind: .http, address: "https://\(word).example/mcp", arguments: [word],
                createdAt: start),
            tools: [
                MCPToolRecord(
                    serverID: "mcp", name: "\(word)_tool", description: word, schema: #"{"title":"\#(word)"}"#,
                    digest: "d")
            ])
        // An export.
        _ = try await store.prepareVaultExport(
            VaultExportReceipt(
                exportID: UUID(), kind: .markdown, managedIdentity: Data(word.utf8),
                relativeManifest: Data("\(word).md".utf8)), replacing: nil,
            generation: try await store.vaultExportGeneration())
        // An import.
        try await store.beginVaultImport(sourceID: "source", displayLabel: word, at: start)
        let asset = UUID()
        try await store.importVaultSourceAsset(
            VaultSourceAsset(
                id: asset, sourceID: "source", entryID: "board", originalRelativeName: "\(word).canvas", kind: .canvas),
            bytes: Data([1]))
        try await store.importVaultNote(
            VaultImportNote(
                sourceID: "source", entryID: "one", noteID: "one", title: "\(word) import",
                body: "see [[\(word) ghost]] \(word)", folders: [word], clipping: false, occurrences: []),
            attachments: [
                VaultImportAttachment(
                    id: UUID(), name: "\(word) map.png", contentType: "image/png", bytes: Data([1]))
            ], at: start)
        try await indexEverything(store, FakePassageEmbedder())
        try await look()
    }
}
