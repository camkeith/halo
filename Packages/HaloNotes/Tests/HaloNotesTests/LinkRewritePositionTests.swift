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
            .scalar("from"), for: "halo-id", in: note.replacing("Small.md", with: "../Else/Small"))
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
        #expect(String(decoding: file.bytes, as: UTF8.self).hasSuffix("- a\u{0} [b](Small.md) end\n  [b](../Small)\n"))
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

    /// A library that 0.0.2 indexed holds the misplaced ranges of the old parser until the note is saved again.
    @Test func rangesOfAnOlderParserRewriteNoMarkdownLink() throws {
        let note = "- - - a\n[b](A.md)[c](B.md) [[A]]\n"
        let notes = [
            VaultExportNote(id: "from", title: "From", folder: "Here", body: note),
            VaultExportNote(id: "a", title: "A", folder: "", body: "x"),
            VaultExportNote(id: "b", title: "B", folder: "", body: "x"),
        ]
        let plan = try VaultMarkdownExport.plan(notes) { _, proposed, _ in proposed }
        let links = HaloMarkdown.parse(note).links
        #expect(links.map(\.target) == ["A.md", "B.md", "A"])
        // The old range of the first link is where the second one is.
        let file = try plan.render(
            noteID: "from", body: note,
            occurrences: [
                .init(range: links[1].range, target: .note("a")),
                .init(range: NSRange(location: links[1].range.location + 9, length: 9), target: .note("b")),
                .init(range: links[2].range, target: .note("a")),
            ])
        #expect(String(decoding: file.bytes, as: UTF8.self).hasSuffix("- - - a\n[b](A.md)[c](B.md) [[../A]]\n"))
        #expect(file.linksLeftAsWritten == 2)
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
