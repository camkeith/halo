import Foundation
import HaloNotes
import Testing

/// `HaloMarkdown.parse` against the "Halo Markdown profile" requirement
/// (specs/notes-markdown) and the edge cases of task 3.3.
@Suite struct ParseTests {
    func substring(_ text: String, _ range: NSRange) -> String { (text as NSString).substring(with: range) }

    // MARK: Scenarios of the requirement

    @Test func wikilinkParts() throws {
        let text = "See [[Q1 planning#Budget|the budget]]."
        let links = HaloMarkdown.parse(text).links
        #expect(links.count == 1)
        let link = try #require(links.first)
        #expect(link.kind == .link)
        #expect(link.syntax == .wikilink)
        #expect(link.target == "Q1 planning")
        #expect(link.targetKey == "q1 planning")
        #expect(link.anchor == .heading("Budget"))
        #expect(link.display == "the budget")
        #expect(substring(text, link.range) == "[[Q1 planning#Budget|the budget]]")
        #expect(substring(text, link.targetRange) == "Q1 planning")
    }

    @Test func wikilinkBesideAReferenceDefinition() throws {
        let text = "See [[a]] here\n\n[a]: /x\n"
        let links = HaloMarkdown.parse(text).links
        #expect(links.count == 1)
        let link = try #require(links.first)
        #expect(link.syntax == .wikilink)
        #expect(link.target == "a")
        #expect(substring(text, link.range) == "[[a]]")
    }

    @Test func tagsThatAreNotTags() {
        let text = "#2026 and `#tag` and https://example.com/#anchor\n\n```\n#fenced\n```\n"
        #expect(HaloMarkdown.parse(text).tags.isEmpty)
    }

    @Test func footnoteDefinitionSurvives() throws {
        let text = "A figure.[^1]\n\n[^1]: Source of the figure."
        let document = HaloMarkdown.parse(text)
        let footnote = try #require(document.footnotes.first)
        #expect(footnote.label == "1")
        #expect(footnote.text == "Source of the figure.")
        #expect(document.footnoteReferences.map(\.label) == ["1"])
        #expect(document.links.isEmpty)
    }

    @Test func emojiBeforeALink() throws {
        let text = "👩🏽‍💻 [[Plan]]"
        let link = try #require(HaloMarkdown.parse(text).links.first)
        #expect(link.range.location == 8)
        #expect(substring(text, link.range) == "[[Plan]]")
    }

    @Test func rawHTMLStaysText() {
        let text = "<div>\n[[Hidden]] and #hidden\n</div>\n\nInline <span>[[Shown]]</span>.\n"
        let document = HaloMarkdown.parse(text)
        #expect(document.topLevelBlocks.first?.kind == .html)
        #expect(document.links.map(\.target) == ["Shown"])
        #expect(document.tags.isEmpty)
        #expect(document.spans.filter { $0.kind == .html }.count == 2)
    }

    // MARK: Links

    @Test func markdownLinksToHaloAndRelativeTargets() throws {
        let text = "[Plan](halo:note/Plan), [Web](https://example.com), [Q1](Q1%20planning.md#Budget)."
        let links = HaloMarkdown.parse(text).links
        #expect(links.map(\.syntax) == [.markdown, .markdown, .markdown])
        #expect(links[0].target == "halo:note/Plan")
        #expect(links[0].scheme == "halo")
        #expect(links[0].display == "Plan")
        #expect(substring(text, links[0].targetRange) == "halo:note/Plan")
        #expect(links[1].scheme == "https")
        #expect(links[1].targetKey == nil)
        #expect(links[2].targetKey == "q1 planning")
        #expect(links[2].anchor == .heading("Budget"))
    }

    @Test func emptyWikilinkTargetIsText() {
        #expect(HaloMarkdown.parse("[[]] and [[ ]] and [[|x]] and [[#]]").links.isEmpty)
    }

    @Test func sameNoteHeadingLink() throws {
        let link = try #require(HaloMarkdown.parse("Jump to [[#Tasks]].").links.first)
        #expect(link.target == "")
        #expect(link.targetKey == nil)
        #expect(link.anchor == .heading("Tasks"))
    }

    @Test func displayKeepsLaterPipes() throws {
        let link = try #require(HaloMarkdown.parse("[[a|b|c]]").links.first)
        #expect(link.target == "a")
        #expect(link.display == "b|c")
    }

    @Test func embedsAndBlockAnchors() throws {
        let text = "![[Plan#^b7k2xq]] and ![image](pic.png)"
        let links = HaloMarkdown.parse(text).links
        #expect(links.map(\.kind) == [.embed, .embed])
        #expect(links[0].syntax == .wikilink)
        #expect(links[0].anchor == .block("b7k2xq"))
        #expect(substring(text, links[0].range) == "![[Plan#^b7k2xq]]")
        #expect(links[1].syntax == .markdown)
        #expect(links[1].target == "pic.png")
    }

    @Test func linksInsideCodeAreNotLinks() {
        let text = "`[[Plan]]` and\n\n    [[Indented]]\n\n```\n[[Fenced]]\n```\n"
        #expect(HaloMarkdown.parse(text).links.isEmpty)
    }

    @Test func bareURLsAndAutolinks() {
        let text = "Visit https://example.com/a_(b). Or <https://example.org>."
        let links = HaloMarkdown.parse(text).links
        #expect(links.map(\.syntax) == [.url, .autolink])
        #expect(links[0].target == "https://example.com/a_(b)")
        #expect(links[1].target == "https://example.org")
    }

    // MARK: Tags

    @Test func tagAtLineStartAndAfterParenthesis() {
        let tags = HaloMarkdown.parse("#start here (#paren) and #end").tags
        #expect(tags.map(\.path) == ["start", "end"])
    }

    @Test func trailingSlashIsNotPartOfATag() throws {
        let text = "Filed under #tag/ today"
        let tag = try #require(HaloMarkdown.parse(text).tags.first)
        #expect(tag.path == "tag")
        #expect(substring(text, tag.range) == "#tag")
    }

    @Test func nestedTagsAndHeadingHashes() {
        let tags = HaloMarkdown.parse("# Title #project/halo\n\n## Two ##\n\nText #a-b_c/d1 and #日本語.").tags
        #expect(tags.map(\.path) == ["project/halo", "a-b_c/d1", "日本語"])
        #expect(tags.allSatisfy { $0.source == .body })
    }

    @Test func tagsInsideLinksAreNotTags() {
        let tags = HaloMarkdown.parse("[see #inside](https://x.y) and [[Note#Heading]] and [[A|#display]]").tags
        #expect(tags.isEmpty)
    }

    // MARK: Highlight, callouts, lists, tasks and block ids

    @Test func highlightPairsLeftToRight() throws {
        let text = "==a==b=="
        let highlights = HaloMarkdown.parse(text).spans.filter { $0.kind == .highlight }
        #expect(highlights.count == 1)
        #expect(substring(text, try #require(highlights.first).range) == "==a==")
    }

    @Test func calloutWithNoTitle() throws {
        let text = "> [!tip]\n> Body line."
        let document = HaloMarkdown.parse(text)
        let callout = try #require(document.callouts.first)
        #expect(callout.type == "tip")
        #expect(callout.title == nil)
        #expect(document.topLevelBlocks.first?.kind == .callout(type: "tip"))
    }

    @Test func calloutTypesAndTitles() {
        let text = "> [!NOTE] Read this\n\n> [!warning]- Folded\n> x\n\n> [!custom-kind]\n\n> Plain quote"
        let document = HaloMarkdown.parse(text)
        #expect(document.callouts.map(\.type) == ["note", "warning", "custom-kind"])
        #expect(document.callouts.map(\.title) == ["Read this", "Folded", nil])
        #expect(document.topLevelBlocks.last?.kind == .blockQuote)
    }

    @Test func nestedListsWithTasks() throws {
        let text = "- [ ] one\n  - [x] two\n    1. three\n- four"
        let document = HaloMarkdown.parse(text)
        #expect(document.tasks.map(\.isChecked) == [false, true])
        #expect(document.tasks.map { substring(text, $0.markerRange) } == ["[ ]", "[x]"])
        let items = document.blocks.filter { if case .listItem = $0.kind { true } else { false } }
        #expect(items.map(\.depth) == [1, 2, 3, 1])
        #expect(items[2].kind == .listItem(ordered: true))
        #expect(document.topLevelBlocks.map(\.kind) == [.list(ordered: false)])
    }

    @Test func blockIDAfterAListItem() throws {
        let text = "- item ^abc123\n- other\n\n^list1"
        let document = HaloMarkdown.parse(text)
        let item = try #require(document.blocks.first { $0.kind == .listItem(ordered: false) })
        #expect(item.blockID == "abc123")
        #expect(substring(text, try #require(item.blockIDRange)) == "^abc123")
        #expect(document.topLevelBlocks.first?.blockID == "list1")
        #expect(document.topLevelBlocks.last?.blockID == nil)
    }

    @Test func headingLevelsTextAndBlockIDs() {
        let text = "# One\n\n## Budget ^b1\n\n### Three ###\n\nSetext\n------\n\nPara text. ^p-2\n\nNot^anid"
        let document = HaloMarkdown.parse(text)
        let headings = document.headings
        #expect(
            headings.map(\.kind) == [.heading(level: 1), .heading(level: 2), .heading(level: 3), .heading(level: 2)])
        #expect(headings.map(\.headingText) == ["One", "Budget", "Three", "Setext"])
        #expect(headings[1].blockID == "b1")
        #expect(document.topLevelBlocks.compactMap(\.blockID) == ["b1", "p-2"])
    }

    // MARK: Front matter

    @Test func frontMatterTagsAliasesAndPropertyLinks() throws {
        let text = """
            ---
            tags: [a, "#b/c"]
            aliases:
              - Q1
            owner: "[[Cameron]]"
            ---
            Body #d
            """
        let document = HaloMarkdown.parse(text)
        #expect(document.tags.map(\.path) == ["a", "b/c", "d"])
        #expect(document.tags.map(\.source) == [.frontMatter, .frontMatter, .body])
        #expect(document.aliases == ["Q1"])
        let link = try #require(document.links.first)
        #expect(link.kind == .property(name: "owner"))
        #expect(link.target == "Cameron")
        #expect(substring(text, link.range) == "[[Cameron]]")
        #expect(document.properties.map(\.name) == ["tags", "aliases", "owner"])
    }

    @Test func spansOfEmphasisStrongStrikeAndCode() {
        let text = "*em* **strong** ~~gone~~ `code` ==mark=="
        let kinds = HaloMarkdown.parse(text).spans.map(\.kind)
        #expect(kinds == [.emphasis, .strong, .strikethrough, .code, .highlight])
    }

    @Test func smartPunctuationIsOff() throws {
        let heading = try #require(HaloMarkdown.parse("# \"Quoted\" -- it's...").headings.first)
        #expect(heading.headingText == "\"Quoted\" -- it's...")
    }

    /// `\|` separates a wikilink's display text in a table row (add-notes-live-editing D2, task 1.14); outside a
    /// table the same text keeps its meaning.
    @Test func escapedPipeInATableRow() throws {
        let row = "| Plan | [[Roadmap\\|the plan]] |"
        let table = "| Name | Link |\n| --- | --- |\n" + row
        let link = try #require(HaloMarkdown.parse(table).links.first)
        #expect(link.target == "Roadmap")
        #expect(link.targetKey == "roadmap")
        #expect(link.display == "the plan")
        #expect((table as NSString).substring(with: link.range) == "[[Roadmap\\|the plan]]")
        #expect((table as NSString).substring(with: link.targetRange) == "Roadmap")
        let outside = try #require(HaloMarkdown.parse("See [[Roadmap\\|the plan]].").links.first)
        #expect(outside.target == "Roadmap\\")
        #expect(outside.display == "the plan")
        let plain = try #require(HaloMarkdown.parse(table.replacingOccurrences(of: "\\|", with: "|")).links.first)
        #expect(plain.target == "Roadmap")
    }
}
