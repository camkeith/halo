import Testing

@testable import HaloData

/// The line merge that every note Undo runs: exact matching first, loose matching of line breaks next, then a moved
/// addition, and never a guess.
@Suite struct LineMergeTests {
    private func revert(_ before: String, _ after: String, _ current: String) throws -> LineMerge.Result {
        try LineMerge.revert(
            beforeBody: before, beforeRuns: [], afterBody: after, currentBody: current, currentRuns: [])
    }

    /// When both passes keep a hunk, the exact result stands: the note as it is. The loose pass would put back a
    /// line in the wrong place ("c\nc\n").
    @Test func whenBothPassesKeepAHunkTheNoteStaysAsItIs() throws {
        let result = try revert("c\na", "b\na\nb\n", "c\nb\n")
        #expect(result.kept && result.body == "c\nb\n")
    }

    /// A deleted last line comes back on its own line, before a line the owner wrote after it, on the loose path
    /// (the restored line had no line break) and on the exact path (a change that emptied the note).
    @Test(arguments: [
        ("a\nb", "a", "a\nO", "a\nb\nO"),
        ("b", "", "O\n", "b\nO\n"),
    ])
    func aRestoredLastLineKeepsItsOwnLine(_ before: String, _ after: String, _ current: String, _ expected: String)
        throws
    {
        let result = try revert(before, after, current)
        #expect(!result.kept && result.body == expected)
    }

    /// An addition the owner moved with its labels (the editor's cut and paste keeps them) comes out where it is
    /// now; one they changed is kept, and so is the same text typed (first-party) or pasted with another label.
    @Test func aMovedAdditionComesOutByItsLabels() throws {
        func revert(_ current: String, _ runs: [TaintRun]) throws -> LineMerge.Result {
            try LineMerge.revert(
                beforeBody: "One\nTwo", beforeRuns: [], afterBody: "One\nTwo\nMilk",
                afterRuns: [TaintRun(start: 8, end: 12, label: .mixed)], currentBody: current, currentRuns: runs)
        }
        let moved = try revert("Milk\nOne\nTwo", [TaintRun(start: 0, end: 4, label: .mixed)])
        #expect(!moved.kept && moved.body == "One\nTwo" && moved.runs.isEmpty)
        let between = try revert("One\nMilk\nTwo", [TaintRun(start: 4, end: 8, label: .mixed)])
        #expect(!between.kept && between.body == "One\nTwo")
        let changed = try revert("Milk and eggs\nOne\nTwo", [TaintRun(start: 0, end: 4, label: .mixed)])
        #expect(changed.kept && changed.body == "Milk and eggs\nOne\nTwo")
        let typed = try revert("Milk\nOne\nTwo", [])
        #expect(typed.kept && typed.body == "Milk\nOne\nTwo")
        let pasted = try revert("Milk\nOne\nTwo", [TaintRun(start: 0, end: 4, label: .thirdParty)])
        #expect(pasted.kept && pasted.body == "Milk\nOne\nTwo")
        let partly = try revert("Milk\nOne\nTwo", [TaintRun(start: 0, end: 3, label: .mixed)])
        #expect(partly.kept && partly.body == "Milk\nOne\nTwo")
    }

    /// Only units carried from the change's own words count; labelled text it never wrote does not.
    @Test func onlyTheChangesOwnWordsLeaveLabelledText() throws {
        func leaves(_ current: String, _ runs: [TaintRun], carried: [LineMerge.Carry]? = nil) throws -> Bool {
            try LineMerge.leavesLabelledText(
                beforeBody: "One\nTwo", beforeRuns: [], afterBody: "One\nTwo\nBuy milk",
                afterRuns: [TaintRun(start: 8, end: 16, label: .mixed)], currentBody: current, currentRuns: runs,
                carried: carried)
        }
        // One word of Halo's line changed: the rest is still the change's.
        #expect(try leaves("One\nTwo\nBuy oat milk", [TaintRun(start: 8, end: 12, label: .mixed)]))
        // A clipping the note had before, edited by the owner, with the change's line deleted.
        #expect(
            try !LineMerge.leavesLabelledText(
                beforeBody: "Web clip\nTwo", beforeRuns: [TaintRun(start: 0, end: 8, label: .thirdParty)],
                afterBody: "Web clip\nTwo\nBuy milk",
                afterRuns: [
                    TaintRun(start: 0, end: 8, label: .thirdParty), TaintRun(start: 13, end: 21, label: .mixed),
                ],
                currentBody: "Web clips\nTwo", currentRuns: [TaintRun(start: 0, end: 8, label: .thirdParty)]))
        // Labels that the saves in between carried from elsewhere, not from the change's words.
        let other = "One\nTwo\nBuy mint"
        #expect(
            try !leaves(
                other, [TaintRun(start: 8, end: 16, label: .mixed)],
                carried: Array(repeating: .other, count: other.utf16.count)))
    }
}
