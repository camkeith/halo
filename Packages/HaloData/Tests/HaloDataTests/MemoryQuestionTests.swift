import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// What Forget says before is what it does (add-agent-memory D6): random libraries and random boxes, with every number and
/// group of the question compared with the rows before and after.
@Suite struct MemoryQuestionTests {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func roll(_ chance: Double) -> Bool { Double.random(in: 0..<1, using: &self) < chance }
    }

    /// The rows that a Forget can touch, read without any of its code.
    private struct Library {
        var messages: [String: (text: String, turn: String, root: String)] = [:]
        var cleared: Set<String> = []
        var titles: [String: String] = [:]
        var renamed: Set<String> = []
        var memories: [String: String] = [:]
        var dictations: [String: String] = [:]
        var versions: Set<String> = []
        var unread: Set<String> = []
        var files: [String: Int] = [:]
        /// Every wording of a summary line that is not on screen.
        var lines: [String: [String]] = [:]
        /// What the items say now.
        var shown: [String: String] = [:]
        /// The lines on screen that read as the owner's own words.
        var reworded: Set<String> = []
        /// Every journal value of a line, by row and column, and Halo's first sentence of each line.
        var values: [String: String] = [:]
        var written: [String: String] = [:]

        init(_ db: Database) throws {
            for row in try Row.fetchAll(
                db, sql: "SELECT id, text, turn_id, COALESCE(copied_from, id) AS root FROM ask_version")
            {
                messages[row["id"]] = (row["text"], row["turn_id"], row["root"])
            }
            cleared = try String.fetchSet(db, sql: "SELECT id FROM ask_reply WHERE meeting_inputs_erased = 1")
            for row in try Row.fetchAll(db, sql: "SELECT id, title FROM ask_conversation") {
                titles[row["id"]] = row["title"] as String? ?? ""
            }
            renamed = try String.fetchSet(
                db,
                sql: """
                    SELECT object_id FROM change_field WHERE object_kind = 'ask_conversation' AND field_name = 'title'
                      AND COALESCE(before_value, after_value) IS NOT NULL
                    """)
            for row in try Row.fetchAll(db, sql: "SELECT id, words FROM memory") { memories[row["id"]] = row["words"] }
            for row in try Row.fetchAll(db, sql: "SELECT id, raw_text, previous_text FROM dictation") {
                dictations[row["id"]] = row["previous_text"] as String? ?? ""
                shown[row["id"]] = row["raw_text"]
            }
            versions = try String.fetchSet(db, sql: "SELECT id FROM note_version")
            unread = try String.fetchSet(db, sql: "SELECT id FROM note_version WHERE kept_from_ask = 1")
            for row in try Row.fetchAll(
                db, sql: "SELECT blob_hash, count(*) AS count FROM ask_version_attachment GROUP BY blob_hash")
            {
                files[row["blob_hash"]] = row["count"]
            }
            for row in try Row.fetchAll(
                db,
                sql: """
                    SELECT l.id, text, machine_text, is_current = 1 AND removed = 0 AND replaced_by IS NULL
                      AND status IS NOT 'dismissed' AS is_shown
                    FROM meeting_summary_line AS l JOIN meeting_summary ON meeting_summary.id = summary_id
                    """)
            {
                let id: String = row["id"]
                let values = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, before_value, after_value FROM change_field
                        WHERE object_kind = 'summaryLine' AND field_name = 'text' AND object_id = ? ORDER BY id
                        """, arguments: [id]
                ).flatMap { edit in
                    ["before_value", "after_value"].map { column in
                        let value = edit[column] as String? ?? ""
                        self.values["\(edit["id"] as String).\(column)"] = value
                        return value
                    }
                }
                lines[id] = [row["text"], row["machine_text"]] + values
                written[id] = row["machine_text"]
                if row["is_shown"] {
                    shown[id] = row["text"]
                    if row["text"] as String != row["machine_text"] { reworded.insert(id) }
                }
            }
            for row in try Row.fetchAll(db, sql: "SELECT id, COALESCE(title, '') || body AS said FROM note") {
                shown[row["id"]] = row["said"]
            }
        }
    }

    /// Told in two chats with an edit, answered later in one of them, and changed since.
    @Test func theNumbersOfOneMemory() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let first = try await store.ask(toRemember: words)
            let id = try await store.save(words, from: .asked(versionID: first.version.id, range: first.words))
            let edited = AskVersion(
                turnID: first.version.turnID, ordinal: 2, text: "Remember that Jon leads Harbor now", sentAt: askEpoch,
                lookIn: askScope())
            try await store.addVersion(turnID: first.version.turnID, version: edited, attachments: [], select: true)
            let next = try await store.answer("Noted.", after: edited)
            _ = try await store.answer("The weather is fine.", after: next.version)
            #expect(try await store.tell(words) == id)
            let changed = "Cameron leads Harbor"
            try await store.changeMemory(
                id: id, to: changed, marks: typed(changed), on: on("2026-12-01"), at: noon("2026-12-02"))
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.answers([]) == 2, "the later answer read nothing of it and goes too")
            #expect(question.messages.count == 2 && question.messages.haveEdits)
            #expect(question.sentences.map(\.words) == [changed, words])
            #expect(try await store.memoryForgetQuestion(id: nil).messages == question.messages)
        }
    }

    @Test(arguments: 0..<40) func theQuestionSaysWhatForgetDoes(seed: UInt64) async throws {
        try await withAskStore { store, _ in
            var dice = Dice(state: seed)
            let words = "Jon leads \(memoryToken())"
            let id = try await Self.fill(store, words, &dice)
            var version: String?
            if dice.roll(0.2) {
                version = try await store.memoryHistory(id: id).first { !$0.isOpen && $0.words != words }?.id
            }
            let question = try await store.memoryForgetQuestion(
                id: version == nil && dice.roll(0.15) ? nil : id, version: version)
            var choices = question.startingChoices
            for choice in MemoryForgetChoice.allCases where dice.roll(0.5) {
                if choices.contains(choice) { choices.remove(choice) } else { choices.insert(choice) }
            }
            let before = try await store.withDatabase { try Library($0) }
            try await store.forgetMemory(question, choices: choices)
            let after = try await store.withDatabase { try Library($0) }
            try Self.compare(question, choices, before, after)
        }
    }

    private static func compare(
        _ question: MemoryForgetQuestion, _ choices: Set<MemoryForgetChoice>, _ before: Library, _ after: Library
    ) throws {
        // Messages and their titles.
        let gone = before.messages.filter { $0.value.text != after.messages[$0.key]?.text }
        #expect(gone.keys.allSatisfy { after.messages[$0]?.text == "[forgotten]" })
        var groups: [(keys: Set<String>, texts: Set<String>)] = gone.values.map { ([$0.turn, $0.root], [$0.text]) }
        var isJoined = true
        while isJoined {
            isJoined = false
            for first in groups.indices {
                guard
                    let second = groups.indices.first(where: {
                        $0 > first && !groups[$0].keys.isDisjoint(with: groups[first].keys)
                    })
                else { continue }
                groups[first].keys.formUnion(groups[second].keys)
                groups[first].texts.formUnion(groups[second].texts)
                groups.remove(at: second)
                isJoined = true
                break
            }
        }
        #expect(question.messages.count == groups.count)
        #expect(question.messages.haveEdits == groups.contains { $0.texts.count > 1 })
        #expect(question.messages.retitledChats == before.titles.count { after.titles[$0.key] != $0.value })
        #expect(question.messages.chatsWithOldTitles == before.renamed.subtracting(after.renamed).count)

        // Answers, memories and dictations.
        #expect(question.answers(choices) == after.cleared.subtracting(before.cleared).count)
        let erases = choices.contains(.dictations)
        let lost = before.memories.filter { after.memories[$0.key] == nil }
        let others = erases ? Set(question.withDictations.memories.map(\.id)) : []
        #expect(Set(lost.filter { !others.contains($0.key) }.values) == Set(question.sentences.map(\.words)))
        #expect(others.isSubset(of: lost.keys) && question.sentences.allSatisfy { lost[$0.id] != nil })
        #expect(
            Set(before.dictations.keys).subtracting(after.dictations.keys) == (erases ? Set(question.dictationIDs) : [])
        )

        // Earlier text, by form.
        func places(_ form: MemoryForgetQuestion.Earlier.Form) -> [MemoryForgetQuestion.Earlier] {
            question.alsoIn.compactMap(\.earlier).filter { $0.form == form }
        }
        let versions = Set(places(.own).flatMap(\.versions))
        #expect(before.versions.subtracting(after.versions) == (choices.contains(.ownEarlier) ? versions : []))
        #expect(after.unread.subtracting(before.unread) == (choices.contains(.ownEarlier) ? [] : versions))
        let transcripts = question.alsoIn.filter { $0.earlier?.form == .own && $0.earlier?.hasTranscript == true }
        let emptied = before.dictations.filter { after.dictations[$0.key, default: $0.value] != $0.value }
        #expect(Set(emptied.keys) == (choices.contains(.ownEarlier) ? Set(transcripts.map(\.id)) : []))
        let changed = Set(before.lines.filter { after.lines[$0.key] != $0.value }.keys)
        let ticked =
            (choices.contains(.ownEarlier) ? places(.own) : [])
            + (choices.contains(.haloEarlier) ? places(.halo) : [])
        #expect(changed == ticked.reduce(into: Set()) { $0.formUnion($1.lines + $1.originals + $1.edits.map(\.line)) })
        #expect(Set(before.lines.keys).subtracting(after.lines.keys) == Set(ticked.flatMap(\.lines)))
        // What the box that is not ticked names is still there, unless its whole line went with the other.
        let removed = Set(ticked.flatMap(\.lines))
        for place in places(.own) + places(.halo) where !ticked.contains(place) {
            #expect(place.lines.allSatisfy { after.lines[$0] != nil })
            #expect(place.originals.allSatisfy { removed.contains($0) || after.written[$0] == before.written[$0] })
            for edit in place.edits where !removed.contains(edit.line) {
                let key = "\(edit.id).\(edit.column)"
                #expect(after.values[key] == before.values[key])
            }
        }
        #expect(after.reworded == before.reworded, "the owner's words never read as Halo's")

        // Files, and everything that is on screen.
        let files = before.files.filter { after.files[$0.key] != $0.value }
        #expect(Set(files.keys) == (choices.contains(.files) ? Set(question.files.map(\.id)) : []))
        if question.filesAreOnlyHere { #expect(files.keys.allSatisfy { after.files[$0] == nil }) }
        for (item, text) in before.shown where after.dictations[item] != nil || before.dictations[item] == nil {
            #expect(after.shown[item] == text, "nothing that shows may change")
        }
    }

    /// A library where the memory was told, told again, changed, answered from, and said in other places.
    private static func fill(_ store: LocalStore, _ words: String, _ dice: inout Dice) async throws -> String {
        func send(
            _ text: String, origin: AskInputSpan.Origin = .typed, dictation: String? = nil,
            drafts: [AskDraftAttachment] = []
        ) async throws -> AskVersion {
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: text,
                origins: [AskInputSpan(0..<text.utf16.count, origin, dictationID: dictation)], sentAt: askEpoch,
                lookIn: askScope(), attachments: drafts.enumerated().map { askRef($0.element, "\($0.offset).txt") })
            try await store.createConversation(
                title: AskThread.title(from: text), firstVersion: version, attachments: drafts, at: askEpoch)
            return version
        }
        var id = ""
        if dice.roll(0.3) { id = try await store.save(words, from: .typed(typed(words))) }
        for _ in 0..<(id.isEmpty ? Int.random(in: 1...3, using: &dice) : Int.random(in: 0...2, using: &dice)) {
            let text = "Remember that \(words)"
            var dictation: String?
            if dice.roll(0.5) {
                let more = dice.roll(0.5) ? ". The docks open at nine." : ""
                let spoken = try await store.insertDictation(
                    rawText: text + more, cleanedText: dice.roll(0.5) ? text : nil, bundleID: nil, createdAt: askEpoch)
                dictation = spoken
                if !more.isEmpty, dice.roll(0.5) {
                    let other = try await store.save(
                        "The docks open at nine", from: .taken(MemoryItem(.dictation, id: spoken)))
                    if dice.roll(0.5) {
                        _ = try await store.answer("At nine.", reading: [try await store.openVersion(other)])
                    }
                }
            }
            let drafts = dice.roll(0.3) ? [askDraft("Crew \(dice.next())")] : []
            let sent = try await send(
                text, origin: dictation == nil ? .typed : .dictated, dictation: dictation, drafts: drafts)
            if !drafts.isEmpty, dice.roll(0.4) { _ = try await send("Read this", drafts: drafts) }
            if dice.roll(0.5) {
                let next = try await store.answer("Noted.", after: sent)
                if dice.roll(0.5) { _ = try await store.answer("And that.", after: next.version) }
            }
            if dice.roll(0.4) {
                let chat = try await store.chat(of: sent)
                _ = try await store.renameConversation(id: chat, title: "Plans", at: askEpoch)
                if dice.roll(0.5) {
                    _ = try await store.renameConversation(id: chat, title: "About \(words)", at: askEpoch)
                }
            }
            if dice.roll(0.4) { _ = try await store.branchConversation(throughVersionID: sent.id, at: askEpoch) }
            if dice.roll(0.4) {
                let edited = AskVersion(
                    turnID: sent.turnID, ordinal: 2, text: dice.roll(0.5) ? text : "\(text), I think", sentAt: askEpoch,
                    lookIn: askScope())
                try await store.addVersion(turnID: sent.turnID, version: edited, attachments: [], select: true)
                if dice.roll(0.4) { _ = try await store.branchConversation(throughVersionID: edited.id, at: askEpoch) }
            }
            id = try await store.save(
                words, from: .asked(versionID: sent.id, range: "Remember that ".utf16.count..<text.utf16.count))
        }
        if dice.roll(0.6) {
            let read = try await store.answer("It is them.", reading: [try await store.openVersion(id)])
            if dice.roll(0.5) { _ = try await store.answer("Still them.", after: read.version) }
        }
        if dice.roll(0.4) { _ = try await store.answer("As you said: \(words).") }
        _ = try await store.answer("Something else.")

        for count in 0..<Int.random(in: 0...2, using: &dice) {
            let title = "Plan \(count)"
            let note = try await store.createNote(title: title, body: "\(words). Draft", at: askEpoch)
            for day in 1...Int.random(in: 1...3, using: &dice) {
                try await store.commitNote(
                    id: note, title: title, body: "\(dice.roll(0.5) ? words : "The docks"). Draft \(day)",
                    author: .owner, at: askEpoch.addingTimeInterval(Double(day) * 86_400))
            }
        }
        if dice.roll(0.4) {
            let spoken = try await store.insertDictation(
                rawText: words, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            try await store.retryDictation(id: spoken, fields: textFields("Other"))
        }
        if dice.roll(0.7) {
            let call = try await store.call("It is them")
            for _ in 0..<Int.random(in: 1...2, using: &dice) {
                let input = try #require(try await store.meetingSummaryInput(id: call))
                _ = try await store.saveMeetingSummary(
                    MeetingSummaryDraft(
                        template: "general", modelID: "test", milliseconds: 1, droppedLines: 0,
                        lines: [words, "So \(words)", "The docks"].map {
                            .init(kind: .action, text: $0, segmentIDs: input.segments.map(\.id))
                        }), for: input, at: askEpoch)
                for line in try await store.meetingSummary(meetingID: call)?.lines ?? [] {
                    for minute in 0..<Int.random(in: 0...3, using: &dice) {
                        let edit: MeetingSummaryEdit =
                            dice.roll(0.2)
                            ? .remove : .text(dice.roll(0.4) ? "Once more \(words)" : "Edit \(dice.next())")
                        _ = try await store.editMeetingSummaryLine(
                            id: line.id, edit, at: askEpoch.addingTimeInterval(Double(minute + 1) * 60))
                        if case .remove = edit { break }
                    }
                }
            }
        }
        if dice.roll(0.5) {
            let next = "\(words) and the crew"
            try await store.correctMemory(id: id, to: next, marks: typed(next), at: askEpoch)
            if dice.roll(0.5) {
                let last = "Cameron leads the crew"
                try await store.changeMemory(
                    id: id, to: last, marks: typed(last), on: on("2026-12-01"), at: noon("2026-12-02"))
            }
        }
        return id
    }
}
