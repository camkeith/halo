import Foundation
import HaloNotes
import Testing

@Suite struct VaultLinkRewriteTests {
    private let notes = ["Home/Plan.md", "Work/Plan.md", "Other/Today.md"]

    @Test func twoPathQualifiedPlansKeepTheirOwnSyntax() {
        let before = "See [[Work/Plan#Budget|budget]]\r\nand [home](Home/Plan.md).\r\n"
        let change = VaultLinks.rewritingImport(
            in: before, from: "Other/Today.md", notes: notes, taken: ["plan"])
        let expected = "See [[Plan (Work)#Budget|budget]]\r\nand [home](Plan%20%28Home%29.md).\r\n"
        #expect(change.text == expected)
        #expect(Array(change.text.utf8) == Array(expected.utf8))
        let parsed = HaloMarkdown.parse(before).links
        let targets = parsed.filter { $0.syntax == .wikilink || $0.syntax == .markdown }.map(\.targetRange)
        #expect(change.replacements.map(\.original) == targets)
    }

    @Test func yamlPropertiesEscapeAndOtherTypesStay() {
        let before = """
            ---
            owner: "[[Work/Plan]]"
            credit: '[[Work/Plan]]'
            count: 2
            tags:
              - one
            due: next week
            ---
            See [[Work/Plan|label]].

            """
        let change = VaultLinks.rewritingResolved(in: before, from: "Other/Today.md", among: notes) { _ in
            "Plan \"A's\""
        }
        #expect(
            change.text
                == """
                ---
                owner: "[[Plan \\"A's\\"]]"
                credit: '[[Plan "A''s"]]'
                count: 2
                tags:
                  - one
                due: next week
                ---
                See [[Plan "A's"|label]].

                """)
    }

    @Test func aByteOrderMarkStaysInFrontOfTheRewrite() {
        let before = "\u{FEFF}See [[Plan]].\n"
        let change = VaultLinks.rewritingResolved(in: before, from: "Other/Today.md", among: ["Plan.md"]) { _ in
            "Plan (Imported)"
        }
        #expect(change.text == "\u{FEFF}See [[Plan (Imported)]].\n")
    }

    @Test func anUnsafeWikiTargetIsLeftAndMarkdownIsEncoded() {
        let before = "[[Plan]] and [Plan](Plan.md) and `[[Plan]]`.\n"
        let change = VaultLinks.rewritingResolved(in: before, from: "Other/Today.md", among: ["Plan.md"]) { _ in
            "Bad]"
        }
        #expect(change.text == "[[Plan]] and [Plan](Bad%5D.md) and `[[Plan]]`.\n")
    }

    @Test func anAngledMarkdownDestinationKeepsSpacesAndItsAnchor() {
        let before = "See [home](<Home/Plan.md#Budget>).\n"
        let change = VaultLinks.rewritingResolved(in: before, from: "Other/Today.md", among: notes) { _ in
            "Plan (Home)"
        }
        #expect(change.text == "See [home](<Plan (Home).md#Budget>).\n")
    }

    @Test func aGreaterThanInsideAnAngledDestinationIsEncoded() {
        let before = "See [home](<Home/Plan.md>).\n"
        let change = VaultLinks.rewritingResolved(in: before, from: "Other/Today.md", among: notes) { _ in
            "A>B"
        }
        #expect(change.text == "See [home](<A%3EB.md>).\n")
    }

    @Test func aReferenceLinkIsNotRewritten() {
        let before = "See [home][plan].\n\n[plan]: Home/Plan.md\n"
        let change = VaultLinks.rewritingResolved(in: before, from: "Other/Today.md", among: notes) { _ in
            "Plan (Home)"
        }
        #expect(change.text == before)
        #expect(change.isEmpty)
    }

    /// A list-valued property is its own front-matter context: each item carries its own value range, so a quoted
    /// item escapes for its quote while the plain item beside it is untouched.
    @Test func aQuotedListItemEscapesInItsOwnContext() {
        let before = """
            ---
            owners:
              - "[[Work/Plan]]"
              - plain
            body: text
            ---
            See [[Work/Plan]].

            """
        let change = VaultLinks.rewritingResolved(in: before, from: "Other/Today.md", among: notes) { _ in
            "Plan \"A\""
        }
        #expect(
            change.text
                == """
                ---
                owners:
                  - "[[Plan \\"A\\"]]"
                  - plain
                body: text
                ---
                See [[Plan "A"]].

                """)
    }
}
