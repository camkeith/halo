import Foundation
import Testing

@testable import HaloData

/// Undo of an Ask step judged by provenance (add-agent-tools D7, store audit round 3): a line comes out as moved only
/// with the labels the step wrote, and only units carried from the step's own text keep its Undo open. The cases are
/// the auditors' probes; `editorEdit` and `editorMove` save as the editor does.
@Suite struct AgentNoteUndoProvenanceTests {
    private struct Outcome: CustomStringConvertible {
        var states: [UndoState]
        var body: String
        var description: String { "\(states) \(body.debugDescription)" }
    }

    private func addition(
        _ line: String, to note: String, _ store: LocalStore, label: TaintLabel = .mixed
    ) async throws -> AskStepWrite {
        let reply = try await runningReply(store, "Add \(line)").reply
        let step = AskStepWrite(replyID: reply, tool: "add_to_note")
        try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
        try await LocalStore.recordingStep(step) { _ = try await add(store, line, to: note, label: label) }
        _ = try await store.endStep(id: step.id)
        return step
    }

    private func undo(_ store: LocalStore, _ step: AskStepWrite, _ note: String) async throws -> Outcome {
        let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
        return Outcome(states: results.map(\.state), body: try await store.noteBody(id: note) ?? "")
    }

    private func range(_ body: String, _ part: String) throws -> Range<Int> {
        let found = try #require(body.range(of: part))
        let start = body.utf16.distance(from: body.startIndex, to: found.lowerBound)
        return start..<start + part.utf16.count
    }

    /// An edit as the editor saves it: each range replaced by typed first-party text, every other unit keeping its
    /// label.
    private func editorEdit(
        _ store: LocalStore, _ note: String, _ edits: [(Range<Int>, String)], at time: Date = askEpoch + 60
    ) async throws {
        let body = try #require(try await store.noteBody(id: note))
        var units = Array(body.utf16)
        var labels = try TaintRuns.labels(for: body, runs: try await store.noteTaintRuns(id: note))
        for (range, text) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            let typed = Array(text.utf16)
            units.replaceSubrange(range, with: typed)
            labels.replaceSubrange(range, with: Array(repeating: .firstParty, count: typed.count))
        }
        let base = NoteBase(
            versionID: try await store.noteVersionID(id: note), title: try await store.noteRecord(id: note)?.title)
        _ = try await store.saveNote(
            id: note, base: base, body: String(decoding: units, as: UTF16.self), runs: TaintRuns.runs(from: labels),
            at: time)
    }

    /// A move as the editor's cut and paste does it: labels travel with the line.
    private func editorMove(_ store: LocalStore, _ note: String, line: Int, to target: Int) async throws {
        try await editorLines(store, note) { $0.insert($0.remove(at: line), at: target) }
    }

    /// The note's lines with their labels, rearranged or edited by `transform` and saved as the editor does.
    private func editorLines(
        _ store: LocalStore, _ note: String, at time: Date = askEpoch + 60,
        _ transform: (inout [(text: String, labels: [TaintLabel])]) -> Void
    ) async throws {
        let body = try #require(try await store.noteBody(id: note))
        let labels = try TaintRuns.labels(for: body, runs: try await store.noteTaintRuns(id: note))
        var lines: [(text: String, labels: [TaintLabel])] = []
        var start = 0
        for text in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let count = text.utf16.count
            lines.append((String(text), Array(labels[start..<start + count])))
            start += count + 1
        }
        transform(&lines)
        var units: [UInt16] = []
        var next: [TaintLabel] = []
        for (index, line) in lines.enumerated() {
            if index > 0 {
                units.append(10)
                next.append(.firstParty)
            }
            units += Array(line.text.utf16)
            next += line.labels
        }
        let base = NoteBase(
            versionID: try await store.noteVersionID(id: note), title: try await store.noteRecord(id: note)?.title)
        _ = try await store.saveNote(
            id: note, base: base, body: String(decoding: units, as: UTF16.self), runs: TaintRuns.runs(from: next),
            at: time)
    }

    private func typed(_ text: String) -> [TaintLabel] { Array(repeating: .firstParty, count: text.utf16.count) }

    // MARK: A moved line keeps the step's labels; a typed one does not (B1)

    @Test(arguments: [(2, 0), (2, 1)])
    func aLineMovedInTheEditorComesOut(_ from: Int, _ to: Int) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("Buy milk", to: note, store)
            try await editorMove(store, note, line: from, to: to)
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.undone] && outcome.body == "One\nTwo", "\(outcome)")
        }
    }

    /// The owner deletes Halo's line (saved), then types the same line elsewhere (saved): their line stays.
    @Test(arguments: [true, false])
    func aLineTypedLikeHalosDeletedLineStays(inTheEditor: Bool) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "# Calls\nOne\nTwo", at: askEpoch)
            let step = try await addition("Call Jon", to: note, store)
            if inTheEditor {
                var body = try #require(try await store.noteBody(id: note))
                try await editorEdit(store, note, [(try range(body, "\nCall Jon"), "")], at: askEpoch + 60)
                body = try #require(try await store.noteBody(id: note))
                try await editorEdit(
                    store, note, [(try range(body, "# Calls\n"), "# Calls\nCall Jon\n")], at: askEpoch + 120)
            } else {
                try await store.commitNote(
                    id: note, title: "Plan", body: "# Calls\nOne\nTwo", author: .owner, at: askEpoch + 60)
                try await store.commitNote(
                    id: note, title: "Plan", body: "# Calls\nCall Jon\nOne\nTwo", author: .owner, at: askEpoch + 120)
            }
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.undone] && outcome.body == "# Calls\nCall Jon\nOne\nTwo", "\(outcome)")
        }
    }

    /// In one save the editor claims the typed line as the owner's (empty runs): it stays.
    @Test func aLineTheEditorClaimsInOneSaveStays() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("Milk", to: note, store)
            try await store.commitNote(
                id: note, title: "Plan", body: "Milk\nOne\nTwo", author: .owner, runs: [], at: askEpoch + 60)
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.undone] && outcome.body == "Milk\nOne\nTwo", "\(outcome)")
        }
    }

    /// A copy pasted with another label (a web clip of the same words) is not Halo's moved line.
    @Test func aPastedCopyWithAnotherLabelStays() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("Call Jon", to: note, store)
            try await store.commitNote(id: note, title: "Plan", body: "One\nTwo", author: .owner, at: askEpoch + 50)
            try await store.commitNote(
                id: note, title: "Plan", body: "Call Jon\nOne\nTwo", author: .owner,
                runs: [TaintRun(start: 0, end: 8, label: .thirdParty)], at: askEpoch + 60)
            let outcome = try await undo(store, step, note)
            #expect(outcome.body == "Call Jon\nOne\nTwo", "\(outcome)")
        }
    }

    // MARK: Only the step's own words keep its Undo open (B3)

    /// A clipped note: Halo's line deleted, a word of the clipping fixed. None of the step's words remain.
    @Test func anEditedClippingDoesNotHoldTheUndo() async throws {
        try await withAskStore { store, _ in
            let body = "Clipped one\nClipped two"
            let note = try await store.createNote(
                title: "Clip", body: body, runs: [TaintRun(start: 0, end: body.utf16.count, label: .thirdParty)],
                at: askEpoch)
            let step = try await addition("Buy milk", to: note, store)
            try await store.commitNote(
                id: note, title: "Clip", body: "Clipped one\nClipped too", author: .owner, at: askEpoch + 60)
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.undone] && outcome.body == "Clipped one\nClipped too", "\(outcome)")
        }
    }

    /// An older step's line edited, this step's line deleted.
    @Test func anOlderStepsEditedLineDoesNotHoldTheUndo() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            _ = try await addition("Alpha", to: note, store)
            let step = try await addition("Buy milk", to: note, store)
            try await store.commitNote(
                id: note, title: "Plan", body: "One\nAlpha beta", author: .owner, at: askEpoch + 60)
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.undone] && outcome.body == "One\nAlpha beta", "\(outcome)")
        }
    }

    /// Two steps on one note; the owner deletes the older step's line in the editor. The newer step's line does not
    /// hold the older card's Undo: the saves in between carry its units from the newer step.
    @Test func aNewerStepsLineDoesNotHoldAnOlderUndo() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let older = try await addition("Buy milk", to: note, store)
            _ = try await addition("Call Jon", to: note, store)
            let body = try #require(try await store.noteBody(id: note))
            try await editorEdit(store, note, [(try range(body, "\nBuy milk"), "")])
            let outcome = try await undo(store, older, note)
            #expect(outcome.states == [.undone] && outcome.body == "One\nTwo\nCall Jon", "\(outcome)")
        }
    }

    // MARK: What the stored labels do when the owner types over Halo's text in one save (B4)

    /// Halo's whole line typed over. Saved without runs, the character matcher carries Halo's labels onto the
    /// letters the two lines share, so Halo leaves the line and keeps Undo. The editor's save sends the typed
    /// letters as the owner's, so Undo is done. The owner's words stay either way.
    @Test(arguments: [true, false])
    func aLineTypedOverHalosWholeLineIsLeftWithUndo(inTheEditor: Bool) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("Call Jon and Cameron", to: note, store)
            if inTheEditor {
                let body = try #require(try await store.noteBody(id: note))
                try await editorEdit(store, note, [(try range(body, "Call Jon and Cameron"), "Call the mechanic")])
            } else {
                try await store.commitNote(
                    id: note, title: "Plan", body: "One\nTwo\nCall the mechanic", author: .owner, at: askEpoch + 60)
            }
            let outcome = try await undo(store, step, note)
            #expect(
                outcome.states == [inTheEditor ? .undone : .available] && outcome.body == "One\nTwo\nCall the mechanic",
                "\(outcome)")
        }
    }

    /// Halo's line deleted and the same line typed elsewhere in one save without runs: the matcher carries Halo's
    /// labels onto it, so Halo leaves it and keeps Undo, and the owner's line stays.
    @Test func aLineRetypedInOneSaveIsLeftWithUndo() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("Call Jon", to: note, store)
            try await store.commitNote(
                id: note, title: "Plan", body: "Call Jon\nOne\nTwo", author: .owner, at: askEpoch + 60)
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.available] && outcome.body == "Call Jon\nOne\nTwo", "\(outcome)")
        }
    }

    // MARK: A moved line the matcher does not follow still holds the Undo (round 4)

    /// The owner drags Halo's line to the top, then fixes one of their own lines in a later save. Over short lines
    /// the matcher follows the move, so the line comes out. Over longer lines it does not, but the moved units carry
    /// the step's label and came in by the owner's save, so Undo stays open and says why: never Undone while the
    /// line stands.
    @Test(arguments: [
        ("One\nTwo", "One!\nTwo"), ("Call the plumber about the sink\nPack the car", nil),
    ])
    func aMovedLineThenAnOwnerEdit(_ base: String, _ undone: String?) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: base, at: askEpoch)
            let step = try await addition("Buy milk", to: note, store)
            try await editorMove(store, note, line: 2, to: 0)
            let body = try #require(try await store.noteBody(id: note))
            let first = String(base.split(separator: "\n")[0])
            try await editorEdit(store, note, [(try range(body, first), first + "!")], at: askEpoch + 90)
            let edited = try #require(try await store.noteBody(id: note))
            let outcome = try await undo(store, step, note)
            if let undone {
                #expect(outcome.states == [.undone] && outcome.body == undone, "\(outcome)")
            } else {
                #expect(outcome.states == [.available] && outcome.body == edited, "\(outcome)")
            }
        }
    }

    /// Halo's line moved above long owner lines and one of its words changed, in one save or two.
    @Test(arguments: [true, false])
    func aMovedAndEditedLineHoldsTheUndo(oneSave: Bool) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(
                title: "Plan", body: "A long line the owner wrote about the trip\nAnother long owner line here",
                at: askEpoch)
            let step = try await addition("Buy milk", to: note, store)
            if oneSave {
                try await editorLines(store, note) { lines in
                    var moved = lines.remove(at: 2)
                    moved.text = "Buy oat milk"
                    moved.labels = Array(moved.labels[0..<4]) + self.typed("oat ") + Array(moved.labels[4..<8])
                    lines.insert(moved, at: 0)
                }
            } else {
                try await editorMove(store, note, line: 2, to: 0)
                let body = try #require(try await store.noteBody(id: note))
                try await editorEdit(store, note, [(try range(body, "milk"), "oat milk")], at: askEpoch + 90)
            }
            let edited = try #require(try await store.noteBody(id: note))
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.available] && outcome.body == edited, "\(outcome)")
        }
    }

    /// Halo's line moved while the owner deleted a line of their own in the same save.
    @Test func aMovedLineHoldsTheUndoWhenAnOwnerLineWasDeleted() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo\nThree", at: askEpoch)
            let step = try await addition("Buy milk", to: note, store)
            try await editorLines(store, note) { lines in
                lines.insert(lines.remove(at: 3), at: 0)
                lines.remove(at: 2)
            }
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.available] && outcome.body == "Buy milk\nOne\nThree", "\(outcome)")
        }
    }

    /// Thinned history between Halo's write and a later save that moved and edited its line: the versions the
    /// journal no longer leads to are matched once, and the moved units still hold the Undo.
    @Test func aMovedLineHoldsTheUndoAfterHistoryIsThinned() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(
                title: "Plan", body: "A long line the owner wrote about the trip\nAnother long owner line here",
                at: askEpoch)
            let step = try await addition("Buy milk", to: note, store)
            for index in 0..<3 {
                try await editorEdit(store, note, [(0..<0, "Owner \(index)\n")], at: askEpoch + 40 + Double(index))
            }
            try await editorLines(store, note, at: askEpoch + 70) { lines in
                var moved = lines.remove(at: lines.count - 1)
                moved.text = "Buy oat milk"
                moved.labels = Array(moved.labels[0..<4]) + self.typed("oat ") + Array(moved.labels[4..<8])
                lines.insert(moved, at: 0)
            }
            let edited = try #require(try await store.noteBody(id: note))
            _ = try await store.thinHistory(at: askEpoch + 3 * 86_400)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 3 * 86_400 + 60)
            #expect(results.map(\.state) == [.available])
            #expect(try await store.noteBody(id: note) == edited)
        }
    }

    /// Thinned history between Halo's write and the save that deleted its line, while a clipping the note held
    /// before the step keeps a label in the note: the owner's lines matched across the thinned versions are
    /// first-party, so none holds the Undo, and it is done with the owner's lines and the clipping kept (run audit
    /// round 5, mutant L17).
    @Test func aDeletedLineIsUndoneAfterHistoryIsThinned() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(
                title: "Plan", body: "One\nClip", runs: [TaintRun(start: 4, end: 8, label: .thirdParty)],
                at: askEpoch)
            let step = try await addition("Buy milk at noon", to: note, store)
            for index in 0..<4 {
                try await editorEdit(
                    store, note, [(0..<0, "Owner line \(index)\n")], at: askEpoch + 40 + Double(index * 5))
            }
            let body = try #require(try await store.noteBody(id: note))
            try await editorEdit(store, note, [(try range(body, "\nBuy milk at noon"), "")], at: askEpoch + 70)
            let edited = try #require(try await store.noteBody(id: note))
            let before = try await askCount(store, "note_version")
            _ = try await store.thinHistory(at: askEpoch + 3 * 86_400)
            #expect(try await askCount(store, "note_version") < before, "nothing was thinned")
            let results = try await store.undoStep(id: step.id, at: askEpoch + 3 * 86_400 + 60)
            #expect(results.map(\.state) == [.undone], "\(results)")
            #expect(try await store.noteBody(id: note) == edited)
            #expect(try await store.noteTaintRuns(id: note).contains { $0.label == .thirdParty })
        }
    }

    /// Two steps wrote the same words and the owner moved the older step's line: the older card takes out its own
    /// copy (the saves carry it from the older step's words), and the newer card then takes out the other.
    @Test func twoStepsWithTheSameWordsEachTakeOutTheirOwnCopy() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let older = try await addition("Buy milk", to: note, store)
            let newer = try await addition("Buy milk", to: note, store)
            try await editorMove(store, note, line: 2, to: 0)
            let first = try await undo(store, older, note)
            #expect(first.states == [.undone] && first.body == "One\nTwo\nBuy milk", "\(first)")
            let results = try await store.undoStep(id: newer.id, at: askEpoch + 400)
            #expect(results.map(\.state) == [.undone])
            #expect(try await store.noteBody(id: note) == "One\nTwo")
        }
    }

    // MARK: Only a line with the step's text and labels comes out (round 4)

    /// The owner deletes Halo's line (saved) and later types the same words at the same place (saved): their line
    /// has no label, so it stays and Undo is done.
    @Test(arguments: [true, false])
    func aLineRetypedAtTheSamePlaceStays(inTheEditor: Bool) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("Call Jon", to: note, store)
            if inTheEditor {
                var body = try #require(try await store.noteBody(id: note))
                try await editorEdit(store, note, [(try range(body, "\nCall Jon"), "")], at: askEpoch + 60)
                body = try #require(try await store.noteBody(id: note))
                try await editorEdit(
                    store, note, [(body.utf16.count..<body.utf16.count, "\nCall Jon")], at: askEpoch + 120)
            } else {
                try await store.commitNote(id: note, title: "Plan", body: "One\nTwo", author: .owner, at: askEpoch + 60)
                try await store.commitNote(
                    id: note, title: "Plan", body: "One\nTwo\nCall Jon", author: .owner, at: askEpoch + 120)
            }
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.undone] && outcome.body == "One\nTwo\nCall Jon", "\(outcome)")
        }
    }

    // MARK: Another standing step's line does not hold an older Undo (round 4)

    /// Two steps add list lines that share their first characters, and the owner deletes the older one. The
    /// matcher pairs the shared marker with the newer line, but that line is the newer step's.
    @Test(arguments: [("- [ ] Buy milk", "- [ ] Call Jon"), ("- Buy milk", "- Call Jon"), ("ZQXmilk", "ZQXeggs")])
    func aNewerStepsListLineDoesNotHoldAnOlderUndo(_ older: String, _ newer: String) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition(older, to: note, store)
            _ = try await addition(newer, to: note, store)
            let body = try #require(try await store.noteBody(id: note))
            try await editorEdit(store, note, [(try range(body, "\n" + older), "")])
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.undone] && outcome.body == "One\nTwo\n" + newer, "\(outcome)")
        }
    }

    // MARK: Editor saves keep the labels the editor sends

    /// The owner types a list line under Halo's and later deletes Halo's. In the editor the save keeps the labels
    /// the editor sends, so Halo's "- B" does not move onto the owner's "- Bread", and Undo is done. Through a save
    /// outside the editor (`commitNote` without runs) the character matcher moves it there, so nothing is taken out
    /// and every result is `available` with the body kept, which the card shows as "You changed these lines, so Halo
    /// left them" (`AskSession.undoRewritten`, pinned in AppTests' `anUndoThatLeavesRewrittenLinesSaysSo`; a known
    /// limit, design D7).
    @Test(arguments: [true, false])
    func aListLineDeletedBesideAnOwnersListLine(inTheEditor: Bool) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(
                title: "List", body: "Clip\n- Eggs", runs: [TaintRun(start: 0, end: 4, label: .thirdParty)],
                at: askEpoch)
            let step = try await addition("- Buy milk", to: note, store)
            var body = try #require(try await store.noteBody(id: note))
            if inTheEditor {
                try await editorEdit(
                    store, note, [(body.utf16.count..<body.utf16.count, "\n- Bread")], at: askEpoch + 60)
                body = try #require(try await store.noteBody(id: note))
                try await editorEdit(store, note, [(try range(body, "\n- Buy milk"), "")], at: askEpoch + 120)
            } else {
                try await store.commitNote(
                    id: note, title: "List", body: body + "\n- Bread", author: .owner, at: askEpoch + 60)
                try await store.commitNote(
                    id: note, title: "List", body: "Clip\n- Eggs\n- Bread", author: .owner, at: askEpoch + 120)
                #expect(
                    try await store.noteTaintRuns(id: note).contains {
                        $0.start <= 12 && $0.end > 12 && $0.label == .mixed
                    })
            }
            let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
            #expect(try await store.noteBody(id: note) == "Clip\n- Eggs\n- Bread")
            if inTheEditor {
                #expect(results.map(\.state) == [.undone], "\(results)")
            } else {
                #expect(results.map(\.state) == [.available] && results.allSatisfy { $0.keptFields == ["body"] })
            }
        }
    }

    // MARK: Known limits (design D7)

    /// A clipping pasted after the owner deleted Halo's line, in a later save: with another label than the step's it
    /// is not the step's, and Undo is done with the clipping kept. With the step's label (a `third-party` step, whose
    /// run read outside text, and a web clipping) it counts as text the owner brought in with a label the step wrote,
    /// so Undo stays `available` with nothing taken out though none of Halo's words stand (design D7, the safe side).
    /// Pasted over Halo's line in the same save, the matcher carries some of its letters from Halo's, so Undo stays
    /// `available` for either label.
    @Test(arguments: [TaintLabel.mixed, .thirdParty], [true, false])
    func aClippingPastedAfterHalosLineWasDeleted(step label: TaintLabel, oneSave: Bool) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Trip", body: "Plan the trip\nPack the car", at: askEpoch)
            let step = try await addition("Tide at 9am", to: note, store, label: label)
            let clipping = "Ferry leaves at noon from the north pier"
            let pasted = (clipping, Array(repeating: TaintLabel.thirdParty, count: clipping.utf16.count))
            if oneSave {
                try await editorLines(store, note) { lines in
                    lines.remove(at: 2)
                    lines.append(pasted)
                }
            } else {
                try await editorLines(store, note) { $0.remove(at: 2) }
                try await editorLines(store, note, at: askEpoch + 90) { $0.append(pasted) }
            }
            let outcome = try await undo(store, step, note)
            #expect(outcome.body == "Plan the trip\nPack the car\n" + clipping, "\(outcome)")
            #expect(outcome.states == [label == .mixed && !oneSave ? .undone : .available], "\(outcome)")
        }
    }

    /// Two steps wrote the very same line and the owner deleted the older copy: the text cannot tell the copies
    /// apart, so the older card takes out the copy left and the newer card then has nothing to take out. Both say
    /// Undone, no line of Halo's stays and no owner text goes.
    @Test func twoCopiesOfOneLineWithOneDeletedLeaveNoHaloLine() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let older = try await addition("Buy milk", to: note, store)
            let newer = try await addition("Buy milk", to: note, store)
            let body = try #require(try await store.noteBody(id: note))
            try await editorEdit(store, note, [(try range(body, "\nBuy milk"), "")])
            let first = try await undo(store, older, note)
            #expect(first.states == [.undone] && first.body == "One\nTwo", "\(first)")
            let results = try await store.undoStep(id: newer.id, at: askEpoch + 400)
            #expect(results.map(\.state) == [.undone])
            #expect(try await store.noteBody(id: note) == "One\nTwo")
        }
    }
}
