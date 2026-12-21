import Foundation
import Testing

@testable import HaloData

/// Attacks on the owner's editor save (`TaintRuns.editorStored`, from the chore/editor-save-empty-runs audit). An
/// `Editor` holds its own label per UTF-16 unit across saves, as `NoteSession` does: after its own save it takes the
/// stored runs (a label the floor raised stays raised), and it reloads after a Halo write or Undo.
@Suite struct EditorSaveAttackTests {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    struct Editor {
        var units: [UInt16] = []
        var labels: [TaintLabel] = []
        var body: String { String(decoding: units, as: UTF16.self) }
        var runs: [TaintRun] { TaintRuns.runs(from: labels) }

        mutating func replace(_ range: Range<Int>, _ text: String, _ label: TaintLabel) {
            let typed = Array(text.utf16)
            units.replaceSubrange(range, with: typed)
            labels.replaceSubrange(range, with: Array(repeating: label, count: typed.count))
        }
        mutating func type(_ text: String, at offset: Int) { replace(offset..<offset, text, .firstParty) }
        mutating func paste(_ text: String, at offset: Int) { replace(offset..<offset, text, .thirdParty) }
        mutating func append(_ text: String, _ label: TaintLabel = .firstParty) {
            replace(units.count..<units.count, text, label)
        }
        mutating func delete(_ range: Range<Int>) { replace(range, "", .firstParty) }
        func range(of part: String) -> Range<Int> {
            let text = body
            let found = text.range(of: part)!
            let start = text.utf16.distance(from: text.startIndex, to: found.lowerBound)
            return start..<start + part.utf16.count
        }
    }

    private func reload(_ store: LocalStore, _ note: String) async throws -> Editor {
        let body = try #require(try await store.noteBody(id: note))
        let labels = try TaintRuns.labels(for: body, runs: try await store.noteTaintRuns(id: note))
        return Editor(units: Array(body.utf16), labels: labels)
    }

    /// Saves as the editor does and takes the stored runs, as `NoteSession` does.
    @discardableResult
    private func save(_ store: LocalStore, _ note: String, _ editor: inout Editor, at time: Date) async throws
        -> SavedNote
    {
        let base = NoteBase(
            versionID: try await store.noteVersionID(id: note), title: try await store.noteRecord(id: note)?.title)
        let saved = try await store.saveNote(id: note, base: base, body: editor.body, runs: editor.runs, at: time)
        editor.labels = try TaintRuns.labels(for: editor.body, runs: saved.runs)
        return saved
    }

    private func stored(_ store: LocalStore, _ note: String) async throws -> (String, [TaintLabel]) {
        let body = try #require(try await store.noteBody(id: note))
        return (body, try TaintRuns.labels(for: body, runs: try await store.noteTaintRuns(id: note)))
    }

    private func rank(_ label: TaintLabel) -> Int {
        switch label {
        case .firstParty: 0
        case .mixed: 1
        case .thirdParty: 2
        }
    }

    private func withStore(_ test: (LocalStore) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await test(store)
    }

    // MARK: The develop repro and its variants, one save per step

    @Test(arguments: [
        ("- Eggs", "- Buy milk", "- Bread", "\n"),
        ("- [ ] Eggs", "- [ ] Buy milk", "- [ ] Bread", "\n"),
        ("- [x] Eggs", "- [x] Buy", "- [x] Bake", "\n"),
        ("# Eggs", "# Buy milk", "# Bread", "\n"),
        ("```", "```swift", "```", "\n"),
        ("- 🥚 eggs", "- 🥛 milk", "- 🥖 bread", "\n"),
        ("1. Eggs", "1. Buy milk", "1. Bread", "\n"),
        ("> Eggs", "> Buy milk", "> Bread", "\n"),
        ("- Eggs", "- Buy milk", "- Bread", "\r\n"),
        ("", "- Buy milk", "- Bread", "\n"),
    ])
    func pasteTypeDeleteNeverThrows(_ first: String, _ pasted: String, _ typed: String, _ eol: String) async throws {
        try await withStore { store in
            let note = try await store.createNote(title: "List", body: first, runs: nil, at: epoch)
            var editor = try await reload(store, note)
            editor.paste(eol + pasted, at: editor.units.count)
            try await save(store, note, &editor, at: epoch + 1)
            editor.type(eol + typed, at: editor.units.count)
            try await save(store, note, &editor, at: epoch + 2)
            editor.delete(editor.range(of: eol + pasted))
            try await save(store, note, &editor, at: epoch + 3)
            let (body, labels) = try await stored(store, note)
            #expect(body == first + eol + typed, "\(body.debugDescription)")
            // A carriage return ends a line as a line feed does, so the owner's typed line end is not raised.
            #expect(labels.allSatisfy { $0 == .firstParty }, "\(labels)")
        }
    }

    /// The same steps with the type and delete in one save, and the pasted line last without a line break.
    @Test(arguments: ["- Buy milk", "- [ ] Buy", "Buy milk", "🥛🥛"])
    func typeAndDeleteInOneSave(_ pasted: String) async throws {
        try await withStore { store in
            let note = try await store.createNote(title: "List", body: "- Eggs", runs: nil, at: epoch)
            var editor = try await reload(store, note)
            editor.paste("\n" + pasted, at: editor.units.count)
            try await save(store, note, &editor, at: epoch + 1)
            editor.delete(editor.range(of: "\n" + pasted))
            editor.type("\n- Bread", at: editor.units.count)
            try await save(store, note, &editor, at: epoch + 2)
            #expect(try await stored(store, note).1.allSatisfy { $0 == .firstParty })
        }
    }

    /// An empty note: paste, delete everything, type.
    @Test func anEmptyNoteRoundTrips() async throws {
        try await withStore { store in
            let note = try await store.createNote(title: "Empty", body: "", runs: nil, at: epoch)
            var editor = try await reload(store, note)
            editor.paste("Tide 9am", at: 0)
            try await save(store, note, &editor, at: epoch + 1)
            editor.delete(0..<editor.units.count)
            try await save(store, note, &editor, at: epoch + 2)
            #expect(try await stored(store, note).0 == "")
            editor.type("Mine", at: 0)
            try await save(store, note, &editor, at: epoch + 3)
            #expect(try await store.noteTaintRuns(id: note) == [])
        }
    }

    /// A pasted last line without a break gains one, then a typed line: the paste keeps its label.
    @Test func aLastLineThatGainsABreakKeepsItsLabel() async throws {
        try await withStore { store in
            let note = try await store.createNote(title: "N", body: "Own", runs: nil, at: epoch)
            var editor = try await reload(store, note)
            editor.paste("\nTide 9am", at: 3)
            try await save(store, note, &editor, at: epoch + 1)
            // The editor drops the label (a lost attribute) while adding a break and a typed line under it.
            editor.labels = Array(repeating: .firstParty, count: editor.labels.count)
            editor.type("\nMine", at: editor.units.count)
            try await save(store, note, &editor, at: epoch + 2)
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 4, end: 12, label: .thirdParty)])
        }
    }

    /// A pasted line with a line inserted above it, and the editor's map dropped: the line diff still finds it.
    @Test func aWholeLineShiftedDownKeepsItsLabel() async throws {
        try await withStore { store in
            let note = try await store.createNote(
                title: "N", body: "Own\nTide 9am\nMore", runs: [TaintRun(start: 4, end: 12, label: .thirdParty)],
                at: epoch)
            var editor = try await reload(store, note)
            editor.labels = Array(repeating: .firstParty, count: editor.labels.count)
            editor.type("New line\n", at: 0)
            try await save(store, note, &editor, at: epoch + 1)
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 13, end: 21, label: .thirdParty)])
        }
    }

    /// A mixed whole line the editor raises to third-party: the editor's higher label stands.
    @Test func aRaisedWholeLineKeepsTheEditorsHigherLabel() async throws {
        try await withStore { store in
            let note = try await store.createNote(
                title: "N", body: "Own\nHalo line", runs: [TaintRun(start: 4, end: 13, label: .mixed)], at: epoch)
            var editor = try await reload(store, note)
            editor.labels.replaceSubrange(4..<13, with: Array(repeating: .thirdParty, count: 9))
            editor.type("!", at: 3)
            try await save(store, note, &editor, at: epoch + 1)
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 5, end: 14, label: .thirdParty)])
        }
    }

    // MARK: Retyping a pasted line with the same words

    /// The owner selects a pasted line and types the same words over it, and nothing else changes before the save:
    /// the editor sends the line as the owner's. The floor keeps the whole line's label, which leaves the note as it
    /// is, so the save writes nothing, succeeds and gives back the label, and the editor takes it.
    @Test func retypingAPastedLineWithTheSameWordsSaves() async throws {
        try await withStore { store in
            let note = try await store.createNote(
                title: "N", body: "Own\nBuy milk", runs: [TaintRun(start: 4, end: 12, label: .thirdParty)], at: epoch)
            var editor = try await reload(store, note)
            editor.replace(editor.range(of: "Buy milk"), "Buy milk", .firstParty)
            let version = try await store.noteVersionID(id: note)
            let sets = try await setCount(store)
            let saved = try await save(store, note, &editor, at: epoch + 1)
            #expect(saved.base.versionID == version)
            #expect(saved.runs == [TaintRun(start: 4, end: 12, label: .thirdParty)])
            #expect(editor.runs == saved.runs)
            #expect(try await store.noteVersionID(id: note) == version)
            #expect(try await setCount(store) == sets)
        }
    }

    private func setCount(_ store: LocalStore) async throws -> Int {
        try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM change_set") ?? 0 }
    }

    /// The same retype with a change elsewhere in the save: the store keeps the line third-party, and the editor takes
    /// that label from the save, so the next edit inside the line keeps it too (the floor is not one save deep).
    @Test func aRetypedLineKeepsItsLabelInTheEditor() async throws {
        try await withStore { store in
            let note = try await store.createNote(
                title: "N", body: "Own\nBuy milk", runs: [TaintRun(start: 4, end: 12, label: .thirdParty)], at: epoch)
            var editor = try await reload(store, note)
            editor.replace(editor.range(of: "Buy milk"), "Buy milk", .firstParty)
            editor.type("!", at: 3)
            try await save(store, note, &editor, at: epoch + 1)
            let afterRetype = try await store.noteTaintRuns(id: note)
            editor.type(" now", at: editor.units.count)
            try await save(store, note, &editor, at: epoch + 2)
            let afterEdit = try await store.noteTaintRuns(id: note)
            #expect(afterRetype == [TaintRun(start: 5, end: 13, label: .thirdParty)], "\(afterRetype)")
            #expect(afterEdit == [TaintRun(start: 5, end: 13, label: .thirdParty)], "\(afterEdit)")
        }
    }

    // MARK: Undo, restore and thinning between editor saves

    @Test func undoRestoreAndThinningKeepTheLabels() async throws {
        try await withStore { store in
            let note = try await store.createNote(title: "List", body: "- Eggs", runs: nil, at: epoch)
            var editor = try await reload(store, note)
            editor.paste("\n- Buy milk", at: editor.units.count)
            try await save(store, note, &editor, at: epoch + 1)
            let pastedVersion = try #require(try await store.noteVersionID(id: note))
            editor.type("\n- Bread", at: editor.units.count)
            try await save(store, note, &editor, at: epoch + 2)
            editor.delete(editor.range(of: "\n- Buy milk"))
            try await save(store, note, &editor, at: epoch + 3)
            // Undo the deletion: the paste comes back third-party, the owner's line first-party.
            let last = try await store.withDatabase { db in
                try #require(try String.fetchOne(db, sql: "SELECT id FROM change_set ORDER BY seq DESC LIMIT 1"))
            }
            let undone = try await store.undoChangeSet(id: last, at: epoch + 4)
            #expect(undone.state == .undone)
            editor = try await reload(store, note)
            #expect(editor.body == "- Eggs\n- Buy milk\n- Bread")
            #expect(editor.runs == [TaintRun(start: 7, end: 17, label: .thirdParty)], "\(editor.runs)")
            // Delete it again in the editor, then restore the pasted version and edit after it.
            editor.delete(editor.range(of: "\n- Buy milk"))
            try await save(store, note, &editor, at: epoch + 5)
            try await store.restoreNoteVersion(id: note, versionID: pastedVersion, at: epoch + 6)
            editor = try await reload(store, note)
            #expect(editor.runs == [TaintRun(start: 6, end: 17, label: .thirdParty)])
            editor.type("\n- Bread", at: editor.units.count)
            try await save(store, note, &editor, at: epoch + 7)
            _ = try await store.thinHistory(at: epoch + 40 * 86_400)
            editor.delete(editor.range(of: "\n- Buy milk"))
            try await save(store, note, &editor, at: epoch + 40 * 86_400 + 1)
            #expect(try await stored(store, note).0 == "- Eggs\n- Bread")
            #expect(try await store.noteTaintRuns(id: note) == [])
        }
    }

    // MARK: Fuzz: many saves, agent writes, Undo and thinning between them

    struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static let pieces = [
        "- ", "- [ ] ", "# ", "```", "\n", "\n", "\n", "Buy", " milk", "Bread", "🥛", "é", "\r\n", "a", "Tide 9am",
        "- B", "\r", "\u{2028}",
    ]

    private func boundary(_ editor: Editor, _ offset: Int) -> Bool {
        offset == 0 || offset == editor.units.count || !UTF16.isTrailSurrogate(editor.units[offset])
    }

    private func randomOffset(_ editor: Editor, _ random: inout Generator) -> Int {
        while true {
            let offset = Int.random(in: 0...editor.units.count, using: &random)
            if boundary(editor, offset) { return offset }
        }
    }

    private func randomRange(_ editor: Editor, _ random: inout Generator) -> Range<Int> {
        let a = randomOffset(editor, &random)
        let b = randomOffset(editor, &random)
        return min(a, b)..<max(a, b)
    }

    private func randomText(_ random: inout Generator) -> String {
        (0..<Int.random(in: 1...4, using: &random)).map { _ in Self.pieces.randomElement(using: &random)! }.joined()
    }

    @Test(arguments: Array(0..<24))
    func fuzzOwnerSavesNeverFailOrLowerWhatTheEditorSent(_ seed: Int) async throws {
        var random = Generator(state: UInt64(seed) &* 7919 &+ 17)
        try await withStore { store in
            let note = try await store.createNote(title: "Fuzz \(seed)", body: "- Eggs", runs: nil, at: epoch)
            var editor = try await reload(store, note)
            var time = epoch
            for round in 0..<40 {
                time += 1
                for _ in 0..<Int.random(in: 1...3, using: &random) {
                    switch Int.random(in: 0..<10, using: &random) {
                    case 0...2: editor.type(randomText(&random), at: randomOffset(editor, &random))
                    case 3...4: editor.paste(randomText(&random), at: randomOffset(editor, &random))
                    case 5...6: editor.delete(randomRange(editor, &random))
                    case 7:
                        // Cut and paste inside the editor: labels travel with the text.
                        let cut = randomRange(editor, &random)
                        let units = Array(editor.units[cut])
                        let labels = Array(editor.labels[cut])
                        editor.delete(cut)
                        let at = randomOffset(editor, &random)
                        editor.units.insert(contentsOf: units, at: at)
                        editor.labels.insert(contentsOf: labels, at: at)
                    case 8:
                        // Retype a span with the same characters.
                        let span = randomRange(editor, &random)
                        editor.labels.replaceSubrange(span, with: Array(repeating: .firstParty, count: span.count))
                    default:
                        // A Halo write between owner saves: the coordinator flushes, writes, then the editor reloads.
                        let current = try #require(try await store.noteBody(id: note))
                        let line = "\nHalo line \(round)"
                        let start = current.utf16.count
                        _ = try? await store.commitNote(
                            id: note, title: "Fuzz \(seed)", body: current + line, author: .agent,
                            runs: [TaintRun(start: start, end: start + line.utf16.count, label: .mixed)], at: time)
                        editor = try await reload(store, note)
                    }
                }
                let sent = editor.labels
                let previous = try await stored(store, note)
                // NoteSession saves nothing when the text and runs equal what it last saved or loaded.
                if editor.body == previous.0 && editor.labels == previous.1 { continue }
                // No owner editor save fails for a label, same text or not.
                try await save(store, note, &editor, at: time)
                let now = try await stored(store, note)
                #expect(now.0 == editor.body, "seed \(seed) round \(round): text lost")
                for index in sent.indices where rank(now.1[index]) < rank(sent[index]) {
                    Issue.record("seed \(seed) round \(round): unit \(index) stored below the editor's label")
                    break
                }
                if Int.random(in: 0..<8, using: &random) == 0 {
                    let last = try await store.withDatabase { db in
                        try #require(
                            try String.fetchOne(db, sql: "SELECT id FROM change_set ORDER BY seq DESC LIMIT 1"))
                    }
                    _ = try await store.undoChangeSet(id: last, at: time + 0.5)
                    editor = try await reload(store, note)
                }
                if Int.random(in: 0..<15, using: &random) == 0 {
                    _ = try await store.thinHistory(at: time + 40 * 86_400)
                    time += 40 * 86_400
                }
            }
        }
    }

    /// Lines as the floor sees them: ended by a line feed, a carriage return (with its line feed), U+0085, U+2028 or
    /// U+2029.
    private func lines(_ text: String) -> [(units: [UInt16], start: Int)] {
        let units = Array(text.utf16)
        var result: [(units: [UInt16], start: Int)] = []
        var start = 0
        var index = 0
        while index < units.count {
            if [10, 13, 0x85, 0x2028, 0x2029].contains(units[index]) {
                result.append((Array(units[start..<index]), start))
                if units[index] == 13, index + 1 < units.count, units[index + 1] == 10 { index += 1 }
                start = index + 1
            }
            index += 1
        }
        result.append((Array(units[start..<units.count]), start))
        return result
    }

    /// The line floor alone: every whole line keeps at least its previous label, whatever the editor sends.
    @Test(arguments: Array(0..<200))
    func fuzzTheLineFloor(_ seed: Int) throws {
        var random = Generator(state: UInt64(seed) &* 104_729 &+ 3)
        var editor = Editor()
        editor.type(randomText(&random) + "\n" + randomText(&random), at: 0)
        editor.paste("\n" + randomText(&random), at: editor.units.count)
        let previousBody = editor.body
        let previousRuns = editor.runs
        let previousLabels = editor.labels
        let previousLines = lines(previousBody)
        for _ in 0..<3 {
            switch Int.random(in: 0..<3, using: &random) {
            case 0: editor.type(randomText(&random), at: randomOffset(editor, &random))
            case 1: editor.delete(randomRange(editor, &random))
            default: editor.paste(randomText(&random), at: randomOffset(editor, &random))
            }
        }
        // The editor loses every label.
        let sent: [TaintRun] = []
        let result = try TaintRuns.editorStored(
            previousBody: previousBody, previousRuns: previousRuns, nextBody: editor.body, sent: sent)
        let labels = try TaintRuns.labels(for: editor.body, runs: result)
        // Every line that appears exactly once in each text and is unchanged keeps its previous labels.
        let nextLines = lines(editor.body)
        for (line, oldStart) in previousLines {
            guard previousLines.filter({ $0.units == line }).count == 1,
                let newStart = nextLines.first(where: { $0.units == line })?.start,
                nextLines.filter({ $0.units == line }).count == 1
            else { continue }
            // A unique line kept in both texts is kept by the diff only when its order matches; check only those
            // with no reordering possible (the editor never moved lines here).
            for offset in 0..<line.count
            where rank(labels[newStart + offset]) < rank(previousLabels[oldStart + offset]) {
                Issue.record("seed \(seed): unique whole line lost its label")
                break
            }
        }
    }
}
