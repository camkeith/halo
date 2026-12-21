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

    private func addition(_ line: String, to note: String, _ store: LocalStore) async throws -> AskStepWrite {
        let reply = try await runningReply(store, "Add \(line)").reply
        let step = AskStepWrite(replyID: reply, tool: "add_to_note")
        try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
        try await LocalStore.recordingStep(step) { _ = try await add(store, line, to: note) }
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
        let body = try #require(try await store.noteBody(id: note))
        let labels = try TaintRuns.labels(for: body, runs: try await store.noteTaintRuns(id: note))
        var lines: [(text: String, labels: [TaintLabel])] = []
        var start = 0
        for text in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let count = text.utf16.count
            lines.append((String(text), Array(labels[start..<start + count])))
            start += count + 1
        }
        lines.insert(lines.remove(at: line), at: target)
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
        let base = NoteBase(versionID: try await store.noteVersionID(id: note), title: "Plan")
        _ = try await store.saveNote(
            id: note, base: base, body: String(decoding: units, as: UTF16.self), runs: TaintRuns.runs(from: next),
            at: askEpoch + 60)
    }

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
    /// letters the two lines share; saved by the editor, the line's first and last units keep them. Halo leaves the
    /// line and keeps Undo, and the owner's words stay.
    @Test(arguments: [true, false])
    func aLineTypedOverHalosWholeLineIsLeftWithUndo(inTheEditor: Bool) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One\nTwo", at: askEpoch)
            let step = try await addition("Call Jon and Ann", to: note, store)
            if inTheEditor {
                let body = try #require(try await store.noteBody(id: note))
                try await editorEdit(store, note, [(try range(body, "Call Jon and Ann"), "Call the mechanic")])
            } else {
                try await store.commitNote(
                    id: note, title: "Plan", body: "One\nTwo\nCall the mechanic", author: .owner, at: askEpoch + 60)
            }
            let outcome = try await undo(store, step, note)
            #expect(outcome.states == [.available] && outcome.body == "One\nTwo\nCall the mechanic", "\(outcome)")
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
}
