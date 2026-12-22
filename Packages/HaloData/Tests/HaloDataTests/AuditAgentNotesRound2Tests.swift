import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Round 2 of the store audit of add-agent-tools 1.8 to 1.12: the fixes for B1 to B3 and the notes.
@Suite struct AuditAgentNotesRound2Tests {
    // MARK: Undo of an addition under owner edits

    private func addition(_ line: String, to note: String, _ store: LocalStore) async throws -> AskStepWrite {
        let reply = try await runningReply(store, "Add \(line)").reply
        let step = AskStepWrite(replyID: reply, tool: "add_to_note")
        try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
        try await LocalStore.recordingStep(step) { try await add(store, line, to: note) }
        try await store.endStep(id: step.id)
        return step
    }

    private func created(_ store: LocalStore, _ title: String, _ body: String) async throws -> (AskStepWrite, String) {
        let reply = try await runningReply(store).reply
        let step = AskStepWrite(replyID: reply, tool: "create_note")
        try await store.beginStep(step, at: askEpoch)
        let note = try await LocalStore.recordingStep(step) {
            try await store.createNote(
                title: title, body: body, runs: [TaintRun(start: 0, end: body.utf16.count, label: .mixed)],
                author: .agent, at: askEpoch)
        }
        try await store.endStep(id: step.id)
        return (step, note)
    }

    /// The rule the card relies on: a result that says `undone` leaves none of Halo's words; a step that undid nothing
    /// leaves the note as it was. The owner's own lines always stay.
    private func checkUndo(
        _ store: LocalStore, step: AskStepWrite, note: String, halo: [String], owner: [String], edited: String,
        _ comment: Comment
    ) async throws {
        let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
        let body = try await store.noteBody(id: note) ?? ""
        for line in owner where !line.isEmpty {
            #expect(body.contains(line), "owner text lost: \(comment)")
        }
        if results.contains(where: { $0.state == .undone }) {
            for word in halo {
                #expect(
                    !body.lowercased().contains(word.lowercased()),
                    "Undone while Halo's \(word) stands: \(comment) -> \(body.debugDescription)")
            }
        } else {
            #expect(body == edited, "nothing undone but the note changed: \(comment)")
        }
    }

    /// Owner edits above, below and between Halo's lines, and line-break changes.
    @Test(arguments: [
        ("above", "Zero\nOne\nTwo\nZQXmilk\nZQXeggs", ["Zero"]),
        ("below", "One\nTwo\nZQXmilk\nZQXeggs\nCall Jon", ["Call Jon"]),
        ("below blank", "One\nTwo\nZQXmilk\nZQXeggs\n\nCall Jon", ["Call Jon"]),
        ("trailing newline", "One\nTwo\nZQXmilk\nZQXeggs\n", []),
        ("between", "One\nTwo\nZQXmilk\nBread\nZQXeggs", ["Bread"]),
        ("CRLF", "One\nTwo\r\nZQXmilk\r\nZQXeggs", []),
        ("Halo line moved up", "ZQXmilk\nOne\nTwo\nZQXeggs", []),
        ("owner deletes one Halo line", "One\nTwo\nZQXmilk", []),
        ("owner deletes both", "One\nTwo\nCall Jon", ["Call Jon"]),
        ("joined to the line above", "One\nTwoZQXmilk\nZQXeggs", []),
    ])
    func undoOfAnAdditionUnderOwnerEdits(_ name: String, _ edited: String, _ owner: [String]) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("ZQXmilk\nZQXeggs", to: note, store)
            try await store.commitNote(id: note, title: "Plan", body: edited, author: .owner, at: askEpoch + 60)
            try await checkUndo(
                store, step: step, note: note, halo: ["ZQXmilk", "ZQXeggs"], owner: owner + ["One"], edited: edited,
                "\(name)")
        }
    }

    /// The owner rewrote words inside Halo's line (spec "The owner rewrote Halo's lines"): Undo must not say Undone
    /// while those words stand.
    @Test(arguments: [
        ("word inserted", "One\nTwo\nZQXmilk and two ZQXeggs"),
        ("word removed", "One\nTwo\nZQXmilk ZQXeggs"),
        ("line split", "One\nTwo\nZQXmilk and\nZQXeggs"),
        ("appended", "One\nTwo\nZQXmilk and ZQXeggs today"),
        ("case changed", "One\nTwo\nzqxmilk and zqxeggs"),
    ])
    func undoOfAnAdditionTheOwnerRewroteInsideTheLine(_ name: String, _ edited: String) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("ZQXmilk and ZQXeggs", to: note, store)
            try await store.commitNote(id: note, title: "Plan", body: edited, author: .owner, at: askEpoch + 60)
            try await checkUndo(
                store, step: step, note: note, halo: ["ZQXmilk", "ZQXeggs"], owner: ["One"], edited: edited, "\(name)")
            if try await store.noteBody(id: note) == edited {
                #expect(try await store.steps(replyID: step.replyID).first?.undoState == .available, "\(name)")
            }
        }
    }

    /// A created note the owner edited: their lines stay, Halo's go, or nothing is undone.
    @Test(arguments: [
        ("line above", "Call Jon\nZQXpack\nZQXmove", ["Call Jon"]),
        ("line below", "ZQXpack\nZQXmove\nCall Jon", ["Call Jon"]),
        ("rewrote Halo's line", "ZQXpack two bags\nZQXmove", []),
        ("word inside Halo's line", "ZQXpack my ZQXbags\nZQXmove", []),
        ("appended on Halo's line", "ZQXpack\nZQXmove today", []),
        ("deleted one Halo line", "ZQXpack", []),
    ])
    func undoOfACreatedNoteTheOwnerEdited(_ name: String, _ edited: String, _ owner: [String]) async throws {
        try await withAskStore { store, _ in
            let (step, note) = try await created(
                store, "Trip", name.hasPrefix("word inside") ? "ZQXpack ZQXbags\nZQXmove" : "ZQXpack\nZQXmove")
            try await store.commitNote(id: note, title: "Trip", body: edited, author: .owner, at: askEpoch + 60)
            try await checkUndo(
                store, step: step, note: note, halo: ["ZQXpack", "ZQXmove"], owner: owner, edited: edited, "\(name)")
            let record = try #require(try await store.noteRecord(id: note))
            #expect(!record.isTrashed && record.title == "Trip", "\(name): an edited note stays with its title")
        }
    }

    /// Create then add in one step, then the owner adds a line: the owner's line and title stay, Halo's lines go.
    @Test func createdThenAddedThenEditedKeepsOnlyTheOwnersLine() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, at: askEpoch)
            let note = try await LocalStore.recordingStep(step) {
                let id = try await store.createNote(title: "Trip", body: "", author: .agent, at: askEpoch)
                try await add(store, "ZQXmilk", to: id)
                return id
            }
            try await store.endStep(id: step.id)
            let body = try #require(try await store.noteBody(id: note))
            let edited = "Call Jon\n" + body
            try await store.commitNote(id: note, title: "Trip", body: edited, author: .owner, at: askEpoch + 60)
            try await checkUndo(
                store, step: step, note: note, halo: ["ZQXmilk"], owner: ["Call Jon"], edited: edited, "create+add")
        }
    }

    /// Create then add, unchanged, then Undo, then the owner restores it from Trash: it comes back whole.
    @Test func createdThenAddedGoesToTrashOnceAndComesBackWhole() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, at: askEpoch)
            let note = try await LocalStore.recordingStep(step) {
                let id = try await store.createNote(title: "Trip", body: "ZQXpack", author: .agent, at: askEpoch)
                try await add(store, "ZQXmilk", to: id)
                try await add(store, "ZQXeggs", to: id, at: askEpoch + 31)
                return id
            }
            try await store.endStep(id: step.id)
            let body = try #require(try await store.noteBody(id: note))
            let results = try await store.undoStep(id: step.id, at: askEpoch + 90)
            #expect(results.count == 3 && results.allSatisfy { $0.state == .undone })
            #expect(results.compactMap(\.recordedChangeSetID).count == 1, "one Trash set")
            let record = try #require(try await store.noteRecord(id: note))
            #expect(record.isTrashed && record.title == "Trip")
            #expect(try await store.noteBody(id: note) == body)
            #expect(try await store.steps(replyID: reply).first?.undoState == .undone)
            // A second Undo does nothing.
            #expect(try await store.undoStep(id: step.id, at: askEpoch + 100).isEmpty)
        }
    }

    // MARK: Forget with escaped and split words

    @Test(arguments: [
        ("space escaped", #"{"text":"Answer\u0020in TOKEN words"}"#, true),
        ("newline between", #"{"text":"Answer in\nTOKEN words"}"#, true),
        ("upper case", #"{"text":"ANSWER IN TOKEN WORDS"}"#, true),
        ("in a list", #"{"items":["x",{"text":"Answer in TOKEN words"}]}"#, true),
        ("split over two fields", #"{"title":"Answer in","text":"TOKEN words"}"#, true),
        ("not valid JSON", #"{"text":"Answer in TOKEN words""#, true),
        ("another wish", #"{"text":"Answer in plain words"}"#, false),
    ])
    func forgetOfAWishReadsEveryForm(_ name: String, _ template: String, _ declines: Bool) async throws {
        try await withAskStore { store, _ in
            let token = memoryToken()
            let words = "Answer in \(token) words"
            let wish = try await store.save(words, kind: .preference, from: .typed(typed(words)))
            let read = try await store.openVersion(wish)
            let done = try await store.answer("Shall I save that?", reading: [read])
            let waiting = AskStepWrite(replyID: done.replyID, tool: "create_note")
            let call = template.replacingOccurrences(of: "TOKEN", with: token)
            try await store.saveStep(waiting, state: .proposed, arguments: call, at: askEpoch)
            try await store.forget(wish)
            let left = try #require(try await store.steps(replyID: done.replyID).first)
            if declines {
                #expect(left.arguments == nil && left.state == .declined, "\(name)")
            } else {
                #expect(left.arguments == call && left.state == .proposed, "\(name)")
            }
        }
    }

    // MARK: Delete Now of each target under a running card

    enum Target: CaseIterable, Sendable { case note, meeting, dictation, folder }

    @Test(arguments: Target.allCases)
    func deletingTheTargetUnderARunningCardDeclinesItAndFailsItsWrite(_ target: Target) async throws {
        try await withIndexedStore { store, _ in
            let (kind, id): (String, String)
            switch target {
            case .note: (kind, id) = ("note", try await store.createNote(title: "Pier", body: "One", at: askEpoch))
            case .meeting: (kind, id) = ("meeting", try await store.call("Pier review"))
            case .dictation:
                (kind, id) = (
                    "dictation",
                    try await store.insertDictation(
                        rawText: "Pier review", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
                )
            case .folder:
                try await store.createFolder(name: "Old", parentID: nil, at: askEpoch)
                (kind, id) = ("folder", try #require(try await store.folders().first { $0.name == "Old" }).id)
            }
            let reply = try await runningReply(store).reply
            let card = AskStepWrite(replyID: reply, tool: "rename")
            try await store.saveStep(
                card, state: .proposed, itemKind: kind, itemID: id, arguments: #"{"name":"Pier secret"}"#, at: askEpoch)
            try await store.beginStep(card, at: askEpoch)
            #expect(try await store.steps(replyID: reply).first?.state == .running)
            switch target {
            case .note: try await store.deleteNoteNow(id: id)
            case .meeting: try await store.deleteMeetingNow(id: id)
            case .dictation: try await store.deleteDictation(id: id)
            case .folder: _ = try await store.deleteFolder(id: id, at: askEpoch + 10)
            }
            let after = try #require(try await store.steps(replyID: reply).first)
            #expect(after.state == .declined && after.arguments == nil, "\(target)")
            let before = try await changeSets(store).count
            await #expect(throws: (any Error).self) {
                try await LocalStore.recordingStep(card) {
                    try await store.createFolder(name: "Pier", parentID: nil, at: askEpoch + 20)
                }
            }
            #expect(try await changeSets(store).count == before, "\(target): a declined card wrote")
            #expect(try await store.endStep(id: card.id) == .declined)
        }
    }

    // MARK: Step ids

    @Test func aStepIdIsNeverReused() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let reply = try await runningReply(store).reply
            let step = try await addition("Milk", to: note, store)
            _ = reply
            // Same reply, same id, after it applied.
            let again = AskStepWrite(id: step.id, replyID: step.replyID, tool: "add_to_note")
            await #expect(throws: StoreError.conflict) { try await store.beginStep(again, at: askEpoch) }
            await #expect(throws: StoreError.conflict) {
                try await store.saveStep(again, state: .proposed, arguments: "{}", at: askEpoch)
            }
            // A closed step object cannot write again.
            await #expect(throws: StoreError.invalidChat) {
                try await LocalStore.recordingStep(step) { try await add(store, "Eggs", to: note) }
            }
            #expect(try await store.noteBody(id: note) == "One\nMilk")
            // A running step under one id: a second begin is a conflict, not a second row.
            let running = AskStepWrite(replyID: step.replyID, tool: "create_note")
            try await store.beginStep(running, at: askEpoch)
            await #expect(throws: StoreError.conflict) { try await store.beginStep(running, at: askEpoch) }
            #expect(try await store.steps(replyID: step.replyID).count == 2)
        }
    }

    // MARK: Writes outside a step during a step

    /// Another task's owner writes during a step are allowed and never marked; the step's own raw writes refuse.
    @Test func rawWritesOfAnotherTaskDuringAStepAreTheOwners() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            try await LocalStore.recordingStep(step) {
                let outside = try await Task.detached { try await store.durableWrite { _ in 7 } }.value
                #expect(outside == 7, "a detached task does not inherit the step")
                // A child task inherits the step: its raw write refuses.
                await #expect(throws: StoreError.invalidChat) {
                    _ = try await Task { try await store.durableWrite { _ in 1 } }.value
                }
            }
        }
    }
}

/// Fuzz of the loose line merge: Halo inserts a block of lines, the owner writes lines only outside that block and
/// may add or drop the final line break. Undo must take out every Halo line, keep every owner line in order, and never
/// report the change as kept.
@Suite struct AuditLineMergeFuzzTests {
    struct Rng {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
    }

    static func join(_ lines: [String], trailing: Bool) -> String {
        lines.joined(separator: "\n") + (trailing && !lines.isEmpty ? "\n" : "")
    }

    @Test func undoOfABlockWithOwnerLinesOutsideIt() throws {
        var rng = Rng(state: 0x5eed)
        var kept = 0
        var wrong: [String] = []
        var blankOnly = 0
        var keptExamples: [String] = []
        for round in 0..<3000 {
            let words = ["a", "b", "", "a", "- [ ] c", "## H"]
            let count = rng.next(5)
            let base = (0..<count).map { _ in words[rng.next(words.count)] }
            let baseTrailing = rng.next(3) == 0
            let before = Self.join(base, trailing: baseTrailing)
            let halo = (0..<(1 + rng.next(3))).map { "H\(round)x\($0)" }
            // Halo appends as `add` does, or inserts under a heading in the middle.
            let at = rng.next(2) == 0 ? base.count : rng.next(base.count + 1)
            var afterLines = base
            afterLines.insert(contentsOf: halo, at: at)
            let after: String
            if at == base.count {
                // As `AgentNoteText.adding` does: no separator after a final line break.
                let separator = before.isEmpty || before.hasSuffix("\n") ? "" : "\n"
                after = before + separator + halo.joined(separator: "\n")
            } else {
                after = Self.join(afterLines, trailing: baseTrailing)
            }
            // The owner writes lines outside Halo's block, in the lines of `after`.
            var current = after.components(separatedBy: "\n")
            var blockStart = current.firstIndex(of: halo[0])!
            var owner: [String] = []
            for index in 0..<(1 + rng.next(3)) {
                let line = "O\(round)y\(index)"
                owner.append(line)
                let blockEnd = blockStart + halo.count
                var choices = Array(0...blockStart) + Array(blockEnd...current.count)
                if rng.next(4) == 0 { choices = [blockEnd] }  // directly below
                let position = choices[rng.next(choices.count)]
                current.insert(line, at: position)
                if position <= blockStart { blockStart += 1 }
            }
            if rng.next(3) == 0 {
                if current.last == "" { current.removeLast() } else { current.append("") }
            }
            let currentBody = current.joined(separator: "\n")
            let result = try LineMerge.revert(
                beforeBody: before, beforeRuns: [], afterBody: after, currentBody: currentBody, currentRuns: [])
            if result.kept {
                kept += 1
                if keptExamples.count < 5 {
                    keptExamples.append(
                        "before=\(before.debugDescription) after=\(after.debugDescription) current=\(currentBody.debugDescription)"
                    )
                }
                continue
            }
            let lines = result.body.components(separatedBy: "\n")
            let expected = current.filter { !$0.hasPrefix("H\(round)x") }
            if lines.contains(where: { $0.contains("H\(round)x") })
                || lines.filter({ !$0.isEmpty }) != expected.filter({ !$0.isEmpty })
            {
                wrong.append(
                    "before=\(before.debugDescription) after=\(after.debugDescription) current=\(currentBody.debugDescription) -> \(result.body.debugDescription) kept=\(result.kept)"
                )
            } else if lines != expected && lines != expected.dropLast() + []
                && result.body + "\n" != expected.joined(separator: "\n")
            {
                blankOnly += 1
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) wrong: \(wrong.prefix(5).joined(separator: "\n"))")
        #expect(kept == 0, "\(kept) of 3000 left Halo's block in place: \(keptExamples.joined(separator: "\n"))")
        print("AUDIT fuzz kept=\(kept) wrong=\(wrong.count) blankOnly=\(blankOnly)")
    }
}

extension AuditLineMergeFuzzTests {
    /// The loose merge runs for every Undo of a note, not only Ask's: a change that replaced or deleted lines, with
    /// later lines written outside it, must still come out whole and keep every later line.
    @Test func undoOfAnyBlockChangeWithLaterLinesOutsideIt() throws {
        var rng = Rng(state: 0xbeef)
        var kept = 0
        var wrong: [String] = []
        for round in 0..<3000 {
            let count = 1 + rng.next(5)
            let base = (0..<count).map { "b\(round)x\($0)" }
            let trailing = rng.next(3) == 0
            let before = Self.join(base, trailing: trailing)
            let start = rng.next(count + 1)
            let removed = start == count ? 0 : rng.next(count - start + 1)
            let inserted = (0..<rng.next(3)).map { "c\(round)x\($0)" }
            guard removed > 0 || !inserted.isEmpty else { continue }
            var afterLines = base
            afterLines.replaceSubrange(start..<(start + removed), with: inserted)
            let after = Self.join(afterLines, trailing: trailing)
            var current = after.components(separatedBy: "\n")
            if trailing, current.last == "" { current.removeLast() }
            var blockStart = start
            let blockEnd0 = start + inserted.count
            var later: [String] = []
            for index in 0..<(1 + rng.next(2)) {
                let line = "o\(round)y\(index)"
                later.append(line)
                let blockEnd = blockStart + (blockEnd0 - start)
                let choices = Array(0...blockStart) + Array(blockEnd...current.count)
                let position = choices[rng.next(choices.count)]
                current.insert(line, at: position)
                if position <= blockStart { blockStart += 1 }
            }
            let currentTrailing = rng.next(3) == 0 ? !trailing : trailing
            let currentBody = Self.join(current, trailing: currentTrailing)
            let result = try LineMerge.revert(
                beforeBody: before, beforeRuns: [], afterBody: after, currentBody: currentBody, currentRuns: [])
            if result.kept {
                kept += 1
                continue
            }
            let lines = result.body.components(separatedBy: "\n").filter { !$0.isEmpty }
            var expected = current.filter { !$0.hasPrefix("c\(round)x") }
            // Put the removed base lines back where the block was.
            let anchor =
                expected.firstIndex(of: base.indices.contains(start + removed) ? base[start + removed] : "") ?? -1
            _ = anchor
            expected = expected.filter { !$0.isEmpty }
            let missingLater = later.filter { !lines.contains($0) }
            let leftInserted = lines.filter { $0.hasPrefix("c\(round)x") }
            let missingBase = base.filter { !lines.contains($0) }
            if !missingLater.isEmpty || !leftInserted.isEmpty || !missingBase.isEmpty {
                wrong.append(
                    "before=\(before.debugDescription) after=\(after.debugDescription) current=\(currentBody.debugDescription) -> \(result.body.debugDescription)"
                )
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) wrong: \(wrong.prefix(5).joined(separator: "\n"))")
        print("AUDIT general fuzz kept=\(kept) wrong=\(wrong.count)")
    }
}

extension AuditAgentNotesRound2Tests {
    /// `add_to_note` with item "today" when there is no daily note, in the order the writer runs it after round 2:
    /// `beginStep`, then `NotesCoordinator.createAgentDailyNote` creates the daily note inside `recordingStep` as
    /// Ask's, holding the line. Undo must leave no empty note (spec "Undo of a new note that Ask added to"; design D7).
    @Test func addToTodayWhenThereIsNoneLeavesNoEmptyNoteAfterUndo() async throws {
        try await withAskStore { store, _ in
            let reply = try await runningReply(store).reply
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, at: askEpoch)
            let today = try await LocalStore.recordingStep(step) {
                try await store.createNote(
                    title: "December 20, 2026", body: "ZQXmilk", runs: [TaintRun(start: 0, end: 7, label: .mixed)],
                    dailyDate: "2026-12-20", author: .agent, at: askEpoch)
            }
            #expect(try await store.endStep(id: step.id) == .applied)
            let creation = try await changeSets(store).first { $0.key == "created-note" && $0.objects.contains(today) }
            #expect(creation?.author == "agent", "today's note is recorded as created by \(creation?.author ?? "?")")
            _ = try await store.undoStep(id: step.id, at: askEpoch + 60)
            let record = try #require(try await store.noteRecord(id: today))
            let body = try await store.noteBody(id: today) ?? ""
            #expect(record.isTrashed && body == "ZQXmilk", "Undo takes the whole daily note to Trash")
        }
    }
}
