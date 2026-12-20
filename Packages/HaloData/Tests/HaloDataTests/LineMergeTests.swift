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

    /// An addition the owner moved comes out where it is now; one they changed is kept.
    @Test func aMovedAdditionComesOutAndAChangedOneIsKept() throws {
        let moved = try revert("One\nTwo", "One\nTwo\nMilk", "Milk\nOne\nTwo")
        #expect(!moved.kept && moved.body == "One\nTwo")
        let last = try revert("One\nTwo", "One\nTwo\nMilk", "One\nMilk\nTwo")
        #expect(!last.kept && last.body == "One\nTwo")
        let changed = try revert("One\nTwo", "One\nTwo\nMilk", "Milk and eggs\nOne\nTwo")
        #expect(changed.kept && changed.body == "Milk and eggs\nOne\nTwo")
    }
}
