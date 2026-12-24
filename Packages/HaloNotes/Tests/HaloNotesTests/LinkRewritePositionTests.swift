import Foundation
import Testing

@testable import HaloNotes

/// Import, export and rename change a link's destination and nothing else, wherever the link is, and leave a link
/// alone when its range does not hold its destination.
@Suite struct LinkRewritePositionTests {
    /// Links to `Small.md` on lines whose indent, markers or line ends differ from their paragraph's first line.
    static let notes = [
        "- item\n    see [b](Small.md) end\n",
        "- item\n      [b](Small.md)\n",
        "para\n   [b](Small.md) end\n",
        "- [ ] do\n  see [b](Small.md)\n",
        "- item\n\tsee [b](Small.md)\n",
        "- item\nsee [b](Small.md)\n",
        "> quote\nsee [b](Small.md)\n",
        "> [!note] T\n> - a\n>\t[b](Small.md) and [b](Small.md)\nlazy [b](Small.md)\n",
        "- 👩🏽‍💻\r\n      👩🏽‍💻 é [b](Small.md)\r\n日本 [b](Small.md)\r\n",
        "a\\\n   see [b](Small.md)\n  [b](\nSmall.md) x\n",
        "[r]: x.md\n   see [b](Small.md)\n",
        "text [b](Small.md)\n| a \\| [b](Small.md) |\n|---|\n  | [b](<Small.md>) |\n",
        "- item\n    [`]`](Small.md) `[b](x)` ![b](Small.md)\n",
        "- - - - a\n[b](Small.md)",
        "- [ ] | [b](Small.md) | `[[Old]]` |\n  |---|---|\n  |1|\n  | 2 | b |\n  | [b](Small.md) | c |\n",
    ]

    @Test(arguments: notes) func importRewritesOnlyTheDestination(_ note: String) {
        let names = ["Small.md", "From.md"]
        let imported = VaultLinks.importing(in: note, from: "From.md", notes: names, taken: ["small"])
        #expect(
            imported.change.text
                == note.replacing("Small.md", with: "Small%202.md").replacing("<Small%202.md>", with: "<Small 2.md>"))
        expectOnlyChanged(note, imported.change)
        let text = imported.change.text as NSString
        #expect(imported.occurrences.allSatisfy { $0.status == .resolved("Small 2") })
        #expect(
            imported.occurrences.allSatisfy { ["Small%202.md", "Small 2.md"].contains(text.substring(with: $0.range)) })

        // Without a new title, not a byte changes.
        let unchanged = VaultLinks.importing(in: note, from: "From.md", notes: names)
        #expect(unchanged.change.isEmpty && unchanged.change.text == note)
    }

    @Test(arguments: notes) func bothExportsRewriteOnlyTheDestination(_ note: String) throws {
        let notes = [
            VaultExportNote(id: "from", title: "From", folder: "Here", body: note),
            VaultExportNote(id: "small", title: "Small", folder: "Else", body: "x"),
        ]
        let expected = FrontMatterEditor.setValue(
            .scalar("from"), for: "halo-id", in: note.replacing("Small.md", with: "../Else/Small.md"))
        let files = try VaultMarkdownExport.files(notes) { _, proposed, _ in proposed }
        let byTitle = try #require(files.first { $0.path == "Here/From.md" })
        #expect(String(decoding: byTitle.bytes, as: UTF8.self) == expected)
        #expect(byTitle.linksLeftAsWritten == 0)

        let occurrences = HaloMarkdown.parse(note).links.filter { $0.target == "Small.md" }
            .map { VaultExportOccurrence(range: $0.range, target: .note("small")) }
        let plan = try VaultMarkdownExport.plan(notes) { _, proposed, _ in proposed }
        let byOccurrence = try plan.render(noteID: "from", body: note, occurrences: occurrences)
        #expect(String(decoding: byOccurrence.bytes, as: UTF8.self) == expected)
        #expect(byOccurrence.linksLeftAsWritten == 0)
    }

    /// A misplaced code span made the text in it look like a link, and hid a link beside it.
    @Test(arguments: [
        "- item\n    `[[Old]]` [[Old]] `x`[[Old#H|o]]\n", "> a\n`[[Old]]` [[Old]]\n", "- a\\\n\t`[[Old]]` ![[Old]]\n",
        "- [ ] | [b](Small.md) | `[[Old]]` |\n  |---|---|\n  |1|\n  | 2 | b |\n  | 3 | c |\n",
    ])
    func renameChangesLinksAndNotCode(_ note: String) {
        let change = LinkRewriter.renaming(from: "Old", to: "New name", in: note)
        let expected = note.replacing("[[Old", with: "[[New name").replacing("`[[New name]]`", with: "`[[Old]]`")
        #expect(change.text == expected)
        expectOnlyChanged(note, change)
    }

    @Test func mixedFrontMatterLineEndingsKeepBodyLinksInPlace() {
        let front = "---\rdescription: literal [[Old]]\ncategory: notes\r\n---\n"
        let note = front + "[[Old]] and `[[Old]]`\n\n[^a]: [ref](Small.md)\n"
        let change = LinkRewriter.renaming(from: "Old", to: "New", in: note)
        #expect(change.text == front + "[[New]] and `[[Old]]`\n\n[^a]: [ref](Small.md)\n")
        expectOnlyChanged(note, change)
        let links = HaloMarkdown.parse(note).links
        #expect(links.map { (note as NSString).substring(with: $0.targetRange) } == ["Old", "Small.md"])
    }

    // MARK: The guard

    @Test func aDestinationIsReadWithItsEscapes() throws {
        for written in [
            "Small.md", "Small\\_x.md", "Small&amp;x.md", "Small\\(x\\).md", "a\\).md", "Gr%C3%B6%C3%9Fe.md", "日本.md",
            "a(b)c.md", "<Small one.md>", "<a\\>b.md>", "Small.md#a\\)b", "Small.md \"T\"",
        ] {
            let note = "- item\n    see [b](\(written)) end\n"
            let link = try #require(HaloMarkdown.parse(note).links.first)
            #expect(link.holdsTarget(in: Array(note.utf16)), "\(written)")
        }
    }

    @Test func aWrongRangeHoldsNoTarget() throws {
        let note = "x (Small.md) [b](Small.md) [b](Small.md) [[Small.md]] y"
        let units = Array(note.utf16)
        let links = HaloMarkdown.parse(note).links
        #expect(links.count == 3)
        for link in links {
            #expect(link.holdsTarget(in: units))
            for shift in -links[0].range.location...12 where shift != 0 {
                var moved = link
                moved.range.location += shift
                moved.targetRange.location += shift
                // The two equal Markdown links are 14 apart, so no shift here lands on the other one.
                #expect(!moved.holdsTarget(in: units), "\(link.target) \(shift)")
            }
            for (start, end) in [(-1, 0), (1, 0), (0, -1), (0, 1), (-1, 1)] {
                var resized = link
                resized.targetRange = NSRange(link.targetRange.location + start, link.targetRange.end + end)
                #expect(!resized.holdsTarget(in: units), "\(start) \(end)")
            }
        }
        var beyond = links[0]
        beyond.range.location = units.count
        beyond.targetRange.location = units.count + 4
        #expect(!beyond.holdsTarget(in: units))
        #expect(!beyond.holdsTarget(in: []))
    }

    /// cmark puts three bytes in place of a NUL, so what follows on the line is misplaced.
    @Test func aMisplacedLinkIsLeftAndReported() throws {
        let note = "- a\u{0} [b](Small.md) end\n  [b](Small.md)\n"
        let imported = VaultLinks.importing(
            in: note, from: "From.md", notes: ["Small.md", "From.md"], taken: ["small"])
        #expect(imported.change.text == "- a\u{0} [b](Small.md) end\n  [b](Small%202.md)\n")
        #expect(imported.occurrences.map(\.status) == [.unresolved, .resolved("Small 2")])
        #expect(imported.occurrences.allSatisfy { $0.range.length > 0 })

        let files = try VaultMarkdownExport.files([
            VaultExportNote(id: "from", title: "From", folder: "Here", body: note),
            VaultExportNote(id: "small", title: "Small", folder: "", body: "x"),
        ]) { _, proposed, _ in proposed }
        let file = try #require(files.first { $0.path == "Here/From.md" })
        let text = String(decoding: file.bytes, as: UTF8.self)
        #expect(text.hasSuffix("- a\u{0} [b](Small.md) end\n  [b](../Small.md)\n"))
        #expect(file.linksLeftAsWritten == 1)
    }

    @Test func aRewriteThatWouldBreakTheLinkIsNotMade() throws {
        // Without its backslash, the parenthesis would end the destination.
        let note = "[b](Small.md#a\\)b) [b](Small.md#a)\n"
        let change = VaultLinks.importing(in: note, from: "From.md", notes: ["Small.md", "From.md"], taken: ["small"])
        #expect(change.change.text == "[b](Small.md#a\\)b) [b](Small%202.md#a)\n")
        #expect(change.occurrences.map(\.status) == [.unresolved, .resolved("Small 2")])
        // A `<` in a title would end an angled destination, and a reference link has none.
        for title in ["a<b", "a\\"] {
            let angled = VaultLinks.rewritingResolved(in: "[b](<Small.md>)", from: "From.md", among: ["Small.md"]) {
                _ in
                title
            }
            #expect(angled.isEmpty || HaloMarkdown.parse(angled.text).links.map(\.target) == [title + ".md"])
        }
        let files = try VaultMarkdownExport.files([
            VaultExportNote(
                id: "from", title: "From", folder: "", body: "[b][r] [b](Small.md#a\\)b)\n\n[r]: Small.md\n"),
            VaultExportNote(id: "small", title: "Small", folder: "Else", body: "x"),
        ]) { _, proposed, _ in proposed }
        let file = try #require(files.first { $0.path == "From.md" })
        #expect(String(decoding: file.bytes, as: UTF8.self).hasSuffix("[b][r] [b](Small.md#a\\)b)\n\n[r]: Small.md\n"))
        #expect(file.linksLeftAsWritten == 2)
    }

    // MARK: Recorded ranges

    /// Renders `note` with the recorded links, each a range and the note it was resolved to.
    private func render(
        _ note: String, _ recorded: [(start: Int, end: Int, target: String?)], reviewed: Set<NSRange> = []
    ) throws -> (text: String, linksLeft: Int) {
        let titles = ["A", "B", "Note", "Day 1", "Day 2", "Day 3"]
        let others = titles.map { VaultExportNote(id: $0, title: $0, folder: "Else", body: "x") }
        let plan = try VaultMarkdownExport.plan(
            [VaultExportNote(id: "from", title: "From", folder: "Here", body: note)] + others
        ) { _, proposed, _ in proposed }
        let file = try plan.render(
            noteID: "from", body: note,
            occurrences: recorded.map { .init(range: NSRange($0.start, $0.end), target: $0.target.map { .note($0) }) },
            reviewed: reviewed)
        let front = FrontMatterEditor.setValue(.scalar("from"), for: "halo-id", in: "")
        let text = String(decoding: file.bytes, as: UTF8.self)
        #expect(text.hasPrefix(front))
        return (String(text.dropFirst(front.count)), file.linksLeftAsWritten)
    }

    /// The ranges that 0.0.2 recorded, which stay in the library until the note is saved again. Another link can be
    /// where a misplaced one was recorded, so no target of such a note is known.
    @Test func rangesOfAnOlderParserRewriteNothing() throws {
        // Every range is a link's own, and only the missing one shows that they are old.
        let project = "Links:\\\n[[Project one]]\n[Note](Note.md)\n"
        var file = try render(project, [(8, 23, "Note")])
        #expect(file.text == project && file.linksLeft == 1)
        // The first link was recorded as empty, at the start of its line.
        let days = "Links:\\\n[Day 1](Day%201.md)\n[Day 2](Day%202.md)\n[Day 3](Day%203.md)\n"
        file = try render(days, [(8, 8, "Day 1"), (8, 27, "Day 2"), (28, 47, "Day 3")])
        #expect(file.text == days && file.linksLeft == 3)
        // The last range is where no link is, or only the target of one that is not exported shows it.
        let lazy = "- - - a\n[b](A.md)[c](B.md) [[A]]\n"
        file = try render(lazy, [(17, 26, "A"), (26, 35, "B"), (27, 32, "A")])
        #expect(file.text == lazy && file.linksLeft == 3)
        file = try render(lazy, [(17, 26, "A"), (26, 35, nil), (27, 32, "A")])
        #expect(file.text == lazy && file.linksLeft == 2)
        // Text in code was recorded as a link before them, so every link has a range, and it is another's.
        file = try render(lazy, [(8, 17, "A"), (17, 26, "A"), (26, 35, "B"), (27, 32, "A")])
        #expect(file.text == lazy && file.linksLeft == 3)
        // Two targets at one place.
        file = try render(lazy, [(8, 17, "A"), (17, 26, "B"), (17, 26, "A"), (27, 32, "A")])
        #expect(file.text == lazy && file.linksLeft == 3)
        // Text in code was recorded as a link, and is none.
        file = try render("- a\n    `[[A]]`\n", [(9, 14, "A")])
        #expect(file.text == "- a\n    `[[A]]`\n" && file.linksLeft == 0)
    }

    /// A link that the library knows no target for does not make the other links' ranges old.
    @Test func aLinkToNothingExportedIsNoOldRange() throws {
        let note = "[b](A.md) [[Gone]] [w](https://x.test) [h](#h)\n"
        var file = try render(note, [(0, 9, "A"), (10, 18, nil)])
        #expect(file.text == note.replacing("A.md", with: "../Else/A.md") && file.linksLeft == 0)
        // The index leaves out a link that an import's review found no target for. A later edit can put its text in
        // code, where it is no link.
        file = try render(note, [(0, 9, "A")], reviewed: [NSRange(10, 18), NSRange(30, 38)])
        #expect(file.text == note.replacing("A.md", with: "../Else/A.md") && file.linksLeft == 0)
        file = try render(note, [(0, 9, "A")], reviewed: [NSRange(30, 38)])
        #expect(file.text == note && file.linksLeft == 1)
    }

    /// It was read as part of a wikilink, so its file was not imported and its path stayed.
    @Test func anImageAloneInsideALinkIsAttached() throws {
        let body = "- a\n    [![m](p.png)](B.md)\n"
        let prepared = VaultImportPlanner.prepare(files: [
            "A.md": Data(body.utf8), "B.md": Data("b".utf8), "p.png": Data([0x89, 0x50, 0x4E, 0x47]),
        ])
        #expect(prepared.attachments.map(\.path) == ["p.png"])
        let note = try #require(prepared.notes.first)
        #expect(note.occurrences.map(\.status) == [.resolved("B")])
        let attached = VaultLinks.importingAttachments(
            in: note.body, from: "A.md", names: ["p.png": "p-1.png"], preserving: Set(note.occurrences.map(\.range)))
        #expect(attached.change.text == "- a\n    [![m](p-1.png)](B.md)\n")
    }

    @Test func aReferenceImageStaysAmongTheUnresolvedLinks() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let prepared = VaultImportPlanner.prepare(files: [
            "A.md": Data("- a\n    ![m][r] ![m](p.png)\n\n[r]: p.png\n".utf8), "p.png": png,
        ])
        #expect(prepared.attachments.map(\.path) == ["p.png"])
        let note = try #require(prepared.notes.first)
        #expect(note.occurrences.map(\.status) == [.unresolved])
        let attached = VaultLinks.importingAttachments(
            in: note.body, from: "A.md", names: ["p.png": "p 1.png"], preserving: Set(note.occurrences.map(\.range)))
        #expect(attached.change.text == "- a\n    ![m][r] ![m](p%201.png)\n\n[r]: p.png\n")
    }
}
