import Foundation
import HaloCore
import Testing

@testable import HaloData

/// Agent round 5 (both audits): the owner deletes Ask's line in the editor, in each common gesture, and the save
/// never fails. Ask's write is `NotesCoordinator.agentWrite`'s add path: `AgentNoteText.adding`, the owner's runs
/// shifted, everything inserted (the line break before the text too) labelled with the step's label, `commitNotes`
/// as `agent` inside the step. Before the editor kept its labels (add-change-journal D5) and before the line break
/// took the step's label, deleting Ask's line above an owner line was refused in 80 of 80 saves.
@Suite struct AskLineDeletionSaveTests {
    /// How the owner deletes a line in the editor.
    enum Deletion: String, CaseIterable, Sendable {
        /// Select the line's text, Delete, then Backspace on the empty line.
        case textThenBackspace
        /// Select from the end of the line above through the end of the line.
        case fromTheLineAbove
        /// Triple click (the line and its line break), Delete.
        case tripleClick
    }

    private func askAdd(
        _ store: LocalStore, _ text: String, to note: String, under heading: String? = nil,
        label: TaintLabel = .mixed, at time: Date = askEpoch + 10
    ) async throws -> AskStepWrite {
        let reply = try await runningReply(store, "Add \(text)").reply
        let step = AskStepWrite(replyID: reply, tool: "add_to_note")
        try await store.beginStep(step, itemKind: "note", itemID: note, at: time)
        try await LocalStore.recordingStep(step) {
            let record = try #require(try await store.noteRecord(id: note))
            let addition = try AgentNoteText.adding(text, to: record.body, under: heading)
            let inserted = addition.inserted
            let owner = try await store.noteTaintRuns(id: note).flatMap { run -> [TaintRun] in
                if run.end <= inserted.lowerBound { return [run] }
                if run.start >= inserted.lowerBound {
                    return [
                        TaintRun(start: run.start + inserted.count, end: run.end + inserted.count, label: run.label)
                    ]
                }
                return [
                    TaintRun(start: run.start, end: inserted.lowerBound, label: run.label),
                    TaintRun(start: inserted.upperBound, end: run.end + inserted.count, label: run.label),
                ]
            }
            let runs = owner + [TaintRun(start: inserted.lowerBound, end: inserted.upperBound, label: label)]
            _ = try await store.commitNotes(
                [
                    NoteEdit(
                        id: note, expectedVersionID: record.versionID, title: record.title, body: addition.body,
                        runs: runs.sorted { $0.start < $1.start })
                ], messageKey: "added-to-note", refs: .note(id: note), author: .agent, at: time)
        }
        _ = try await store.endStep(id: step.id)
        return step
    }

    /// The editor's save: deleted units go with their labels, inserted units take `label`.
    private func editorEdit(
        _ store: LocalStore, _ note: String, _ edits: [(Range<Int>, String)], label: TaintLabel = .firstParty,
        at time: Date
    ) async throws {
        let body = try #require(try await store.noteBody(id: note))
        var units = Array(body.utf16)
        var labels = try TaintRuns.labels(for: body, runs: try await store.noteTaintRuns(id: note))
        for (range, text) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            let typed = Array(text.utf16)
            units.replaceSubrange(range, with: typed)
            labels.replaceSubrange(range, with: Array(repeating: label, count: typed.count))
        }
        let base = NoteBase(
            versionID: try await store.noteVersionID(id: note), title: try await store.noteRecord(id: note)?.title)
        try await store.saveNote(
            id: note, base: base, body: String(decoding: units, as: UTF16.self), runs: TaintRuns.runs(from: labels),
            at: time)
    }

    private func type(_ store: LocalStore, _ text: String, in note: String, at time: Date) async throws {
        let body = try #require(try await store.noteBody(id: note))
        try await editorEdit(store, note, [(body.utf16.count..<body.utf16.count, text)], at: time)
    }

    private func range(_ body: String, _ part: String) throws -> Range<Int> {
        let found = try #require(body.range(of: part))
        let start = body.utf16.distance(from: body.startIndex, to: found.lowerBound)
        return start..<start + part.utf16.count
    }

    /// Deletes `line` (Ask's, with a line before it) in the editor, in one or two saves.
    private func delete(_ line: String, from note: String, _ how: Deletion, _ store: LocalStore) async throws {
        let body = try #require(try await store.noteBody(id: note))
        switch how {
        case .fromTheLineAbove:
            try await editorEdit(store, note, [(try range(body, "\n" + line), "")], at: askEpoch + 120)
        case .tripleClick:
            let part = body.contains(line + "\n") ? line + "\n" : "\n" + line
            try await editorEdit(store, note, [(try range(body, part), "")], at: askEpoch + 120)
        case .textThenBackspace:
            let text = try range(body, line)
            try await editorEdit(store, note, [(text, "")], at: askEpoch + 120)
            // Backspace on the emptied line takes the line break before it.
            try await editorEdit(store, note, [(text.lowerBound - 1..<text.lowerBound, "")], at: askEpoch + 180)
        }
    }

    /// After the owner deleted Ask's line, at most Ask's own line break is left labelled, with Ask's label: the one
    /// that stays when the owner deleted the other one around Ask's text.
    private func expectAtMostAsksLineBreak(
        _ store: LocalStore, _ note: String, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let runs = try await store.noteTaintRuns(id: note)
        let units = Array((try await store.noteBody(id: note) ?? "").utf16)
        #expect(
            runs.allSatisfy { $0.end == $0.start + 1 && $0.label == .mixed && units[$0.start] == 0x0A }
                && runs.count <= 1,
            "\(runs)", sourceLocation: sourceLocation)
    }

    private func expectNoLabels(
        _ store: LocalStore, _ note: String, _ context: String = "", sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let runs = try await store.noteTaintRuns(id: note)
        let body = try await store.noteBody(id: note) ?? ""
        #expect(runs == [], "\(context) \(runs) \(body.debugDescription)", sourceLocation: sourceLocation)
    }

    // MARK: Ask's line deleted

    /// Ask's line with an owner line typed under it, with and without a shared list marker: every gesture saves,
    /// nothing labelled is left, and Undo is done with the owner's line kept.
    @Test(arguments: Deletion.allCases, ["- Bread", "Call Cameron"])
    func asksLineDeletedAboveAnOwnerLine(_ how: Deletion, _ below: String) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "List", body: "- Eggs", at: askEpoch)
            let step = try await askAdd(store, "- Buy milk", to: note)
            try await type(store, "\n" + below, in: note, at: askEpoch + 60)
            try await delete("- Buy milk", from: note, how, store)
            #expect(try await store.noteBody(id: note) == "- Eggs\n" + below)
            try await expectAtMostAsksLineBreak(store, note)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
            #expect(results.map(\.state) == [.undone], "\(how) \(below)")
            #expect(try await store.noteBody(id: note) == "- Eggs\n" + below)
            try await expectNoLabels(store, note)
        }
    }

    /// Ask's line has the same words as a line of the owner's, one the note had or one typed under it: deleting Ask's
    /// line leaves the owner's line unlabelled, and Undo is done with it kept.
    @Test(arguments: Deletion.allCases, [true, false])
    func anOwnersLineWithHalosWordsStays(_ how: Deletion, typedUnder: Bool) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(
                title: "List", body: typedUnder ? "Plan" : "Snacks\nPlan", at: askEpoch)
            let step = try await askAdd(store, "Snacks", to: note)
            if typedUnder { try await type(store, "\nSnacks", in: note, at: askEpoch + 60) }
            let body = try #require(try await store.noteBody(id: note))
            let asks =
                typedUnder ? body.utf16.count - 13..<body.utf16.count - 7 : body.utf16.count - 6..<body.utf16.count
            var units = Array(body.utf16)
            switch how {
            case .fromTheLineAbove: units.removeSubrange(asks.lowerBound - 1..<asks.upperBound)
            case .tripleClick:
                units.removeSubrange(
                    typedUnder ? asks.lowerBound..<asks.upperBound + 1 : asks.lowerBound - 1..<asks.upperBound)
            case .textThenBackspace: units.removeSubrange(asks.lowerBound - 1..<asks.upperBound)
            }
            let expected = typedUnder ? "Plan\nSnacks" : "Snacks\nPlan"
            #expect(String(decoding: units, as: UTF16.self) == expected)
            let labels = try TaintRuns.labels(for: body, runs: try await store.noteTaintRuns(id: note))
            var kept = labels
            switch how {
            case .fromTheLineAbove, .textThenBackspace: kept.removeSubrange(asks.lowerBound - 1..<asks.upperBound)
            case .tripleClick:
                kept.removeSubrange(
                    typedUnder ? asks.lowerBound..<asks.upperBound + 1 : asks.lowerBound - 1..<asks.upperBound)
            }
            let base = NoteBase(versionID: try await store.noteVersionID(id: note), title: "List")
            try await store.saveNote(
                id: note, base: base, body: expected, runs: TaintRuns.runs(from: kept), at: askEpoch + 120)
            try await expectAtMostAsksLineBreak(store, note)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
            #expect(results.map(\.state) == [.undone], "\(how)")
            #expect(try await store.noteBody(id: note) == expected, "\(how)")
            try await expectNoLabels(store, note)
        }
    }

    /// Where the owner types Ask's words in the save that deletes Ask's line.
    enum Retyped: String, CaseIterable, Sendable {
        /// Above both of the owner's lines.
        case above
        /// Between the owner's two lines.
        case middle
        /// Where Ask's line was, between the same two lines as before.
        case inPlace
    }

    /// Ask's line deleted and its words typed on another line in the same editor save (code audit round 6, B-1).
    /// The word-only pass runs inside one gap between two lines with text the save kept, so it cannot follow a move
    /// past one: the typed line keeps the owner's label, Undo is done, and the owner's line stays. Typed again in
    /// the same gap (in place) the save cannot tell the line from letters typed over it, so it is raised and Undo
    /// takes it out.
    @Test(arguments: Retyped.allCases)
    func deleteAndRetypeInOneSave(_ retyped: Retyped) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "Intro\nOutro", at: askEpoch)
            let step = try await askAdd(store, "Call Jon", to: note)
            // Ask's write is "\nCall Jon" at the end, labelled from the line break (units 11..<20).
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 11, end: 20, label: .mixed)])
            let asks = 11..<20
            switch retyped {
            case .above:
                try await editorEdit(store, note, [(asks, ""), (0..<0, "Call Jon\n")], at: askEpoch + 120)
            case .middle:
                try await editorEdit(store, note, [(asks, ""), (6..<6, "Call Jon\n")], at: askEpoch + 120)
            case .inPlace:
                try await editorEdit(store, note, [(asks, "\nCall Jon")], at: askEpoch + 120)
            }
            let expected =
                switch retyped {
                case .above: "Call Jon\nIntro\nOutro"
                case .middle: "Intro\nCall Jon\nOutro"
                case .inPlace: "Intro\nOutro\nCall Jon"
                }
            #expect(try await store.noteBody(id: note) == expected, "\(retyped)")
            if retyped == .inPlace {
                #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 12, end: 20, label: .mixed)])
            } else {
                try await expectNoLabels(store, note, "\(retyped)")
            }
            let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
            #expect(results.map(\.state) == [.undone], "\(retyped)")
            #expect(
                try await store.noteBody(id: note) == (retyped == .inPlace ? "Intro\nOutro" : expected), "\(retyped)")
            try await expectNoLabels(store, note, "\(retyped)")
        }
    }

    /// What stands between Ask's deleted line and the owner's typed copy of it.
    enum Between: String, CaseIterable, Sendable {
        case blankLine
        /// A line of the owner's that the same save changes.
        case editedLine
    }

    /// The limit of the gap rule: only a line with text that the save kept separates the two places. Blank lines
    /// are not compared and an edited line is no pair, so the typed line is raised as in its place, and Undo takes
    /// it out. The same gesture with an untouched line of text between is `deleteAndRetypeInOneSave` in the middle.
    @Test(arguments: Between.allCases)
    func retypedAcrossABlankOrEditedLineOnly(_ between: Between) async throws {
        try await withAskStore { store, _ in
            let blank = between == .blankLine
            let note = try await store.createNote(
                title: "Plan", body: blank ? "Plan\n\n" : "Intro\nOutro", at: askEpoch)
            let step = try await askAdd(store, "Call Jon", to: note)
            #expect(try await store.noteBody(id: note) == (blank ? "Plan\n\nCall Jon" : "Intro\nOutro\nCall Jon"))
            try await editorEdit(
                store, note,
                blank ? [(6..<14, ""), (5..<5, "Call Jon\n")] : [(11..<20, "!"), (6..<6, "Call Jon\n")],
                at: askEpoch + 120)
            #expect(try await store.noteBody(id: note) == (blank ? "Plan\nCall Jon\n\n" : "Intro\nCall Jon\nOutro!"))
            let typed = blank ? 5..<13 : 6..<14
            #expect(
                try await store.noteTaintRuns(id: note)
                    == [TaintRun(start: typed.lowerBound, end: typed.upperBound, label: .mixed)])
            let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
            #expect(results.map(\.state) == [.undone])
            #expect(try await store.noteBody(id: note) == (blank ? "Plan\n\n" : "Intro\nOutro!"))
            try await expectNoLabels(store, note)
        }
    }

    /// The same two gestures in two saves: the delete first, the words typed in the next save. Nothing is labelled,
    /// Undo is done, and the owner's line stays.
    @Test func deleteThenRetypeTwoSaves() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "Intro\nOutro", at: askEpoch)
            let step = try await askAdd(store, "Call Jon", to: note)
            try await editorEdit(store, note, [(11..<20, "")], at: askEpoch + 120)
            try await editorEdit(store, note, [(0..<0, "Call Jon\n")], at: askEpoch + 180)
            #expect(try await store.noteBody(id: note) == "Call Jon\nIntro\nOutro")
            try await expectNoLabels(store, note)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
            #expect(results.map(\.state) == [.undone])
            #expect(try await store.noteBody(id: note) == "Call Jon\nIntro\nOutro")
            try await expectNoLabels(store, note)
        }
    }

    /// Ask's copy right under the owner's line with the same words, the owner's line typed under both: the change's
    /// own line diff finds Ask's copy by its labels, so Undo never takes the owner's line out instead.
    @Test(arguments: Deletion.allCases)
    func asksCopyRightUnderTheOwnersLine(_ how: Deletion) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "List", body: "Snacks", at: askEpoch)
            let step = try await askAdd(store, "Snacks", to: note)
            try await type(store, "\nPlan", in: note, at: askEpoch + 60)
            let body = try #require(try await store.noteBody(id: note))
            let labels = try TaintRuns.labels(for: body, runs: try await store.noteTaintRuns(id: note))
            // Ask's copy is units 7..<13 ("Snacks\nSnacks\nPlan"); its line break before is unit 6.
            let cut = how == .tripleClick ? 7..<14 : 6..<13
            var units = Array(body.utf16)
            var kept = labels
            units.removeSubrange(cut)
            kept.removeSubrange(cut)
            let base = NoteBase(versionID: try await store.noteVersionID(id: note), title: "List")
            try await store.saveNote(
                id: note, base: base, body: String(decoding: units, as: UTF16.self), runs: TaintRuns.runs(from: kept),
                at: askEpoch + 120)
            #expect(try await store.noteBody(id: note) == "Snacks\nPlan")
            let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
            #expect(results.map(\.state) == [.undone], "\(how)")
            #expect(try await store.noteBody(id: note) == "Snacks\nPlan", "\(how)")
            try await expectNoLabels(store, note)
        }
    }

    /// Ask's line under a heading, deleted in each gesture, saves and Undo is done.
    @Test(arguments: Deletion.allCases)
    func asksLineUnderAHeadingDeleted(_ how: Deletion) async throws {
        try await withAskStore { store, _ in
            let body = "# Calls\nCall Cameron\n# Shopping\nEggs"
            let note = try await store.createNote(title: "Plan", body: body, at: askEpoch)
            let step = try await askAdd(store, "Call Jon", to: note, under: "Calls")
            // One run, the step's, on the text and one line break: no unit is left to the store's default label.
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 21, end: 30, label: .mixed)])
            try await delete("Call Jon", from: note, how, store)
            #expect(try await store.noteBody(id: note) == body)
            try await expectAtMostAsksLineBreak(store, note)
            let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
            #expect(results.map(\.state) == [.undone], "\(how)")
            #expect(try await store.noteBody(id: note) == body)
            try await expectNoLabels(store, note)
        }
    }

    /// The same gestures over a line pasted from another app (third-party), with a line typed under it that starts
    /// with the same characters: what develop refused before editor saves kept the editor's labels.
    @Test(arguments: Deletion.allCases)
    func pastedLabelledLineDeleted(_ how: Deletion) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "List", body: "- Eggs", at: askEpoch)
            try await type(store, "\n", in: note, at: askEpoch + 10)
            let body = try #require(try await store.noteBody(id: note))
            try await editorEdit(
                store, note, [(body.utf16.count..<body.utf16.count, "- Buy milk")], label: .thirdParty,
                at: askEpoch + 20)
            try await type(store, "\n- Bread", in: note, at: askEpoch + 60)
            try await delete("- Buy milk", from: note, how, store)
            #expect(try await store.noteBody(id: note) == "- Eggs\n- Bread")
            try await expectNoLabels(store, note)
        }
    }

    struct Shape: Sendable, CustomStringConvertible {
        var name: String
        var body: String
        var text: String
        var heading: String?
        /// Typed by the owner at the end after Ask's write.
        var typedBelow: String?
        var description: String { name }
    }

    static let shapes: [Shape] = [
        Shape(name: "end, nothing below", body: "Packing", text: "Tent and stakes"),
        Shape(name: "end, owner line below", body: "Packing", text: "Tent and stakes", typedBelow: "Snacks"),
        Shape(name: "end, bullet below", body: "- Eggs", text: "- Buy milk", typedBelow: "- Bread"),
        Shape(
            name: "heading, next heading", body: "# Calls\nCall mum\n# Shop\nEggs", text: "Ring the vet",
            heading: "Calls"),
        Shape(
            name: "heading, bullets", body: "# Calls\n- Call mum\n# Shop\n- Eggs", text: "- Ring the vet",
            heading: "Calls"),
        Shape(
            name: "heading, blank line", body: "# Calls\nCall mum\n\n# Shop\nEggs", text: "Ring the vet",
            heading: "Calls"),
        Shape(
            name: "heading, two lines", body: "# Calls\nCall mum\n# Shop\nEggs", text: "Ring the vet\nBook the MOT",
            heading: "Calls"),
    ]

    /// The run audit's shapes: Ask's text deleted with the line break before it, after it, or alone, saves.
    @Test(arguments: shapes, Deletion.allCases)
    func everyShapeOfDeletingAsksTextSaves(_ shape: Shape, _ how: Deletion) async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "N", body: shape.body, at: askEpoch)
            _ = try await askAdd(store, shape.text, to: note, under: shape.heading)
            if let typed = shape.typedBelow { try await type(store, "\n" + typed, in: note, at: askEpoch + 20) }
            try await delete(shape.text, from: note, how, store)
            #expect(try await store.noteBody(id: note)?.contains(shape.text) == false)
        }
    }

    // MARK: Fuzz

    private static let lines = [
        "Call the plumber", "Buy milk", "Pack the car", "Email Jon about the budget", "Book flights",
        "Water the plants", "Pay rent", "Pick up the kids at 3", "Draft the agenda", "Renew passport",
        "Ring the vet", "Tent and stakes", "Snacks", "Order printer ink", "Meeting notes", "Ideas",
    ]

    /// The run audit's fuzz: Ask adds a line at the end of a plain note (or the owner pastes one from another app),
    /// the owner types a line under it, then backspaces the line away with the line break before it. Every save
    /// succeeds, and Undo of Ask's step is done with the owner's text kept and nothing labelled left.
    @Test func backspacingAsksLineAwayAlwaysSaves() async throws {
        var random = SeededGenerator(seed: 0xA5C)
        func pick() -> String { Self.lines[Int(random.next() % UInt64(Self.lines.count))] }
        var refused: [String] = []
        try await withAskStore { store, _ in
            for round in 0..<80 {
                let start = (0..<(1 + Int(random.next() % 3))).map { _ in pick() }.joined(separator: "\n")
                let halo = pick()
                let typed = pick()
                for viaAsk in [true, false] {
                    let note = try await store.createNote(title: "F\(round)\(viaAsk)", body: start, at: askEpoch)
                    var step: AskStepWrite?
                    if viaAsk {
                        step = try await askAdd(store, halo, to: note)
                    } else {
                        try await type(store, "\n", in: note, at: askEpoch + 5)
                        let body = try #require(try await store.noteBody(id: note))
                        try await editorEdit(
                            store, note, [(body.utf16.count..<body.utf16.count, halo)], label: .thirdParty,
                            at: askEpoch + 10)
                    }
                    try await type(store, "\n" + typed, in: note, at: askEpoch + 20)
                    let body = try #require(try await store.noteBody(id: note))
                    let cut = body.utf16.count - ("\n" + typed).utf16.count
                    let length = ("\n" + halo).utf16.count
                    do {
                        try await editorEdit(store, note, [((cut - length)..<cut, "")], at: askEpoch + 30)
                    } catch {
                        refused.append("viaAsk=\(viaAsk) \(start.debugDescription)+\(halo)+\(typed): \(error)")
                        continue
                    }
                    let expected = start + "\n" + typed
                    #expect(try await store.noteBody(id: note) == expected)
                    try await expectAtMostAsksLineBreak(store, note)
                    if let step {
                        let results = try await store.undoStep(id: step.id, at: askEpoch + 300)
                        #expect(results.map(\.state) == [.undone], "round \(round)")
                        let undone = try await store.noteBody(id: note)
                        #expect(
                            undone == expected,
                            "round \(round): \(undone.debugDescription) from \(start.debugDescription) + \(halo) + \(typed) \(results.map(\.state))"
                        )
                        try await expectNoLabels(store, note, "round \(round)")
                    }
                }
            }
        }
        #expect(refused.isEmpty, "\(refused.count) of 160 saves refused: \(refused.prefix(3))")
    }

    /// Ask adds under a heading; the owner types a line under Ask's line, then backspaces Ask's line away.
    @Test func backspacingAsksLineUnderAHeadingAlwaysSaves() async throws {
        var random = SeededGenerator(seed: 0xBEE)
        func pick() -> String { Self.lines[Int(random.next() % UInt64(Self.lines.count))] }
        var refused = 0
        try await withAskStore { store, _ in
            for round in 0..<60 {
                let body = "# Today\n\(pick())\n\(pick())\n# Later\n\(pick())"
                let halo = pick()
                let typed = pick()
                let note = try await store.createNote(title: "H\(round)", body: body, at: askEpoch)
                _ = try await askAdd(store, halo, to: note, under: "Today")
                var now = try #require(try await store.noteBody(id: note))
                let after = try range(now, "\n" + halo + "\n# Later").lowerBound + ("\n" + halo).utf16.count
                try await editorEdit(store, note, [(after..<after, "\n" + typed)], at: askEpoch + 20)
                now = try #require(try await store.noteBody(id: note))
                let cut = try range(now, "\n" + halo + "\n" + typed + "\n# Later").lowerBound
                do {
                    try await editorEdit(
                        store, note, [(cut..<(cut + ("\n" + halo).utf16.count), "")], at: askEpoch + 30)
                } catch {
                    refused += 1
                }
            }
        }
        #expect(refused == 0)
    }

    /// The draft the old refusal kept unsaved (Ask's line backspaced away above an owner line) saves on its first
    /// try, so close, quit and an Ask write to the note never find an unsaved draft they cannot save.
    @Test func theDraftThatWasRefusedSaves() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Stuck", body: "Call the plumber", at: askEpoch)
            _ = try await askAdd(store, "Buy milk", to: note)
            try await type(store, "\nPack the car", in: note, at: askEpoch + 20)
            let base = NoteBase(versionID: try await store.noteVersionID(id: note), title: "Stuck")
            try await store.saveNote(
                id: note, base: base, body: "Call the plumber\nPack the car", runs: [], at: askEpoch + 30)
            #expect(try await store.noteBody(id: note) == "Call the plumber\nPack the car")
        }
    }
}
