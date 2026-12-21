import Foundation
import HaloNotes
import Testing

/// `LinkRewriter` (design D9, notes-links "Rename rewrites every referrer"). Each
/// case is a golden before and after, and checks that nothing outside the changed
/// ranges moved.
@Suite struct LinkRewriterTests {
    func rename(_ before: String, _ expected: String, from old: String = "Q1 planning", to new: String = "Q1 plan")
        -> TextChange
    {
        let change = LinkRewriter.renaming(from: old, to: new, in: before)
        #expect(change.text == expected)
        #expect(Array(change.text.utf8) == Array(expected.utf8))
        expectOnlyChanged(before, change)
        return change
    }

    @Test func renameWithAnchors() {
        let before = """
            ---
            owner: "[[Q1 planning]]"
            status: draft
            ---
            See [[Q1 planning#Budget|budget]] and ![[Q1 planning#^ab12cd]].

            """
        let after = """
            ---
            owner: "[[Q1 plan]]"
            status: draft
            ---
            See [[Q1 plan#Budget|budget]] and ![[Q1 plan#^ab12cd]].

            """
        let change = rename(before, after)
        #expect(change.replacements.count == 3)
        for range in change.changedRanges {
            #expect((change.text as NSString).substring(with: range) == "Q1 plan")
        }
    }

    @Test func displayEqualToTheOldTitleIsLeftAlone() {
        _ = rename("A [[Q1 planning|Q1 planning]] link.\n", "A [[Q1 plan|Q1 planning]] link.\n")
    }

    @Test func caseAndSpacingOfTheTargetDoNotMatter() {
        _ = rename("[[q1  Planning]] and [[ Q1 planning ]]\n", "[[Q1 plan]] and [[ Q1 plan ]]\n")
    }

    @Test func markdownExtensionIsKept() {
        _ = rename("[[Q1 planning.md|plan]]\n", "[[Q1 plan.md|plan]]\n")
    }

    @Test func linksInsideCodeAreUntouched() {
        let before = """
            Inline `[[Q1 planning]]` stays.

            ```
            [[Q1 planning]]
            ```

                [[Q1 planning]] indented code

            But [[Q1 planning]] moves.

            """
        let after = before.replacingOccurrences(of: "But [[Q1 planning]]", with: "But [[Q1 plan]]")
        let change = rename(before, after)
        #expect(change.replacements.count == 1)
    }

    @Test func selfLinkByTitleIsRewrittenAndSameNoteLinkIsNot() {
        // The renamed note's own body: a link by its title moves, `[[#Budget]]` has no title.
        _ = rename(
            "# Budget\nJump to [[#Budget]] or [[Q1 planning#Budget]].\n",
            "# Budget\nJump to [[#Budget]] or [[Q1 plan#Budget]].\n")
    }

    @Test func aliasLinkIsUntouched() {
        let before = "Ask [[Q1]] and [[Q1 planning v2]] and [[Planning]].\n"
        let change = LinkRewriter.renaming(from: "Q1 planning", to: "Q1 plan", in: before)
        #expect(change.isEmpty)
        #expect(change.text == before)
    }

    @Test func crlfNoteKeepsItsLineEndings() {
        let before = "---\r\nowner: '[[Q1 planning]]'\r\n---\r\nLine [[Q1 planning]]\r\nNext\r\n"
        let after = "---\r\nowner: '[[Q1 plan]]'\r\n---\r\nLine [[Q1 plan]]\r\nNext\r\n"
        _ = rename(before, after)
    }

    @Test func propertyLinksInListsAndQuotesAreEscaped() {
        let before = """
            ---
            related:
              - "[[Q1 planning]]"
              - '[[Q1 planning#Goals]]'
            ---

            """
        let after = """
            ---
            related:
              - "[[Say \\"hi\\"]]"
              - '[[Say "hi"#Goals]]'
            ---

            """
        _ = rename(before, after, to: "Say \"hi\"")
        let quoted = LinkRewriter.renaming(from: "Q1 planning", to: "Bob's plan", in: "a: '[[Q1 planning]]'\n")
        #expect(quoted.text == "a: '[[Bob's plan]]'\n", "in the body the quotes are text, not YAML")
        let single = LinkRewriter.renaming(
            from: "Q1 planning", to: "Bob's plan", in: "---\na: '[[Q1 planning]]'\n---\n")
        #expect(single.text == "---\na: '[[Bob''s plan]]'\n---\n")
    }

    @Test func emojiAndCombiningMarksAroundTheLinkSurvive() {
        _ = rename("e\u{301} [[Q1 planning]] 👍🏽\n", "e\u{301} [[Q1 plan]] 👍🏽\n")
    }

    /// A rename keeps a table row's `\|` separator (task 1.14).
    @Test func renameKeepsTheEscapedPipeInATableRow() {
        let before = "| Name | Link |\n| --- | --- |\n| Plan | [[Roadmap\\|the plan]] |\n"
        let after = LinkRewriter.renaming(from: "Roadmap", to: "Q3 Roadmap", in: before).text
        #expect(after == "| Name | Link |\n| --- | --- |\n| Plan | [[Q3 Roadmap\\|the plan]] |\n")
    }
}
