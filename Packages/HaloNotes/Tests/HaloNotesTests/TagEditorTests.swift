import Foundation
import HaloNotes
import Testing

/// `TagEditor` (design D13, notes-links "Tags are text" and "Removing a tag removes
/// it from the text"). Each case checks that bytes outside the edit are unchanged.
@Suite struct TagEditorTests {
    func check(_ change: TextChange, _ before: String, _ expected: String) {
        #expect(change.text == expected)
        #expect(Array(change.text.utf8) == Array(expected.utf8))
        expectOnlyChanged(before, change)
    }

    // MARK: Scenarios

    @Test func tagFromTheList() {
        let notes = [
            ("No front matter\n", "---\ntags:\n  - review\n---\nNo front matter\n"),
            ("---\ntitle: A\n---\nBody\n", "---\ntitle: A\ntags:\n  - review\n---\nBody\n"),
            ("---\ntags:\n  - draft\n---\nBody\n", "---\ntags:\n  - draft\n  - review\n---\nBody\n"),
            ("---\ntags: [draft]\n---\n", "---\ntags: [draft, review]\n---\n"),
        ]
        for (before, after) in notes {
            check(TagEditor.adding(path: "review", in: before), before, after)
            #expect(HaloMarkdown.parse(after).tags.contains { $0.path == "review" && $0.source == .frontMatter })
        }
    }

    @Test func addingToANoteWithNoFrontMatter() {
        check(TagEditor.adding(path: "#review", in: ""), "", "---\ntags:\n  - review\n---\n")
        let bom = "\u{FEFF}Text\n"
        check(TagEditor.adding(path: "review", in: bom), bom, "\u{FEFF}---\ntags:\n  - review\n---\nText\n")
    }

    @Test func addingATagFrontMatterAlreadyHasChangesNothing() {
        let text = "---\ntags: [Review]\n---\n"
        #expect(TagEditor.adding(path: "review", in: text).isEmpty)
    }

    @Test func renameANestedTag() {
        let before = """
            ---
            tags:
              - project
              - project/halo
              - projects
            ---
            Work on #project/halo and #Project/halo/ui, not #projects or #myproject.

            """
        let after = """
            ---
            tags:
              - work
              - work/halo
              - projects
            ---
            Work on #work/halo and #work/halo/ui, not #projects or #myproject.

            """
        let change = TagEditor.renaming(from: "project", to: "work", in: before)
        check(change, before, after)
        let paths = Set(HaloMarkdown.parse(change.text).tags.map(\.path))
        #expect(paths == ["work", "work/halo", "projects", "work/halo/ui", "myproject"])
    }

    @Test func renameWithAnUnderscoreDoesNotMatchOtherCharacters() {
        let before = "#a_b and #axb/x and #a_b/c\n"
        check(
            TagEditor.renaming(from: "a_b", to: "renamed", in: before), before, "#renamed and #axb/x and #renamed/c\n")
    }

    @Test func renameToAnInvalidPathChangesNothing() {
        let text = "#project\n"
        for invalid in ["two words", "123", "a//b", ""] {
            #expect(TagEditor.renaming(from: "project", to: invalid, in: text).isEmpty, "\(invalid)")
        }
        #expect(TagEditor.isValidPath("work/halo"))
        #expect(TagEditor.isValidPath("y2026"))
        #expect(!TagEditor.isValidPath("2026"))
        #expect(!TagEditor.isValidPath("a b"))
    }

    @Test func deleteATagUsedInText() {
        let before = "---\ntags: [review]\n---\nplease #review this\n"
        let change = TagEditor.removing(path: "review", includingDescendants: true, in: before)
        check(change, before, "---\ntags: []\n---\nplease review this\n")
        #expect(HaloMarkdown.parse(change.text).tags.isEmpty)
    }

    @Test func removeTurnsTheBodyTokenIntoWords() {
        let before = "please #review this, and `#review` in code, [#review](x) and https://x.test/#review\n"
        let after = "please review this, and `#review` in code, [#review](x) and https://x.test/#review\n"
        check(TagEditor.removing(path: "review", includingDescendants: false, in: before), before, after)
    }

    @Test func removeWithDescendants() {
        let before = "---\ntags:\n  - project/halo\n  - other\n---\n#project/halo and #project and #projects\n"
        let after = "---\ntags:\n  - other\n---\nproject/halo and project and #projects\n"
        check(TagEditor.removing(path: "project", includingDescendants: true, in: before), before, after)
    }

    @Test func removeWithoutDescendantsKeepsChildren() {
        let before = "---\ntags: [project, project/halo]\n---\n#project/halo and #project\n"
        let after = "---\ntags: [project/halo]\n---\n#project/halo and project\n"
        check(TagEditor.removing(path: "project", includingDescendants: false, in: before), before, after)
    }

    @Test func removeLeavesFencedCodeAndCrlfAlone() {
        let before = "---\r\ntags:\r\n  - review\r\n---\r\n```\r\n#review\r\n```\r\nNow #review\r\n"
        let after = "---\r\ntags:\r\n---\r\n```\r\n#review\r\n```\r\nNow review\r\n"
        check(TagEditor.removing(path: "review", includingDescendants: false, in: before), before, after)
    }
}
