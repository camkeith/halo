import Foundation
import HaloNotes
import Testing

/// The Halo pre-pass and the UTF-16 line table (design D3, K4).
@Suite struct PrePassTests {
    @Test func frontMatterOnlyAtTheStart() throws {
        let text = "---\ntitle: Plan\n---\nBody\n"
        let cut = try #require(FrontMatter.cut(text))
        #expect(cut.range == NSRange(location: 0, length: 19))
        #expect((text as NSString).substring(with: cut.contentRange) == "title: Plan\n")
        #expect((text as NSString).substring(with: cut.closingLineRange) == "---")

        let later = "Intro\n\n---\ntitle: Plan\n---\n"
        #expect(FrontMatter.cut(later) == nil)
        let document = HaloMarkdown.parse(later)
        #expect(document.frontMatter == nil)
        #expect(document.properties.isEmpty)
        #expect(document.topLevelBlocks.map(\.kind).contains(.thematicBreak))
    }

    @Test func dotsCloseFrontMatter() throws {
        let cut = try #require(FrontMatter.cut("---\na: 1\n...\nBody"))
        #expect(cut.range == NSRange(location: 0, length: 12))
    }

    @Test func unterminatedFrontMatterIsBodyText() {
        let text = "---\ntitle: Plan\nBody with no closing line\n"
        #expect(FrontMatter.cut(text) == nil)
        let document = HaloMarkdown.parse(text)
        #expect(document.frontMatter == nil)
        #expect(document.properties.isEmpty)
        #expect(document.topLevelBlocks.first?.kind == .thematicBreak)
    }

    @Test func byteOrderMarkBeforeFrontMatter() throws {
        let text = "\u{FEFF}---\ntitle: Plan\n---\n# Heading\n"
        let cut = try #require(FrontMatter.cut(text))
        #expect(cut.range.location == 1)
        let document = HaloMarkdown.parse(text)
        #expect(document.properties.map(\.name) == ["title"])
        let heading = try #require(document.headings.first)
        #expect((text as NSString).substring(with: heading.range) == "# Heading")
    }

    @Test func footnoteDefinitionsWithContinuationLines() throws {
        let text = """
            Text[^1] and[^note].

            [^1]: First line
            continues lazily
                and indented.

            [^note]: Second.

                Indented paragraph of the note.

            After.

            ```
            [^code]: not a definition inside a fence
            ```

            """
        let string = text as NSString
        let cuts = FootnoteDefinitions.cut(text)
        #expect(cuts.map(\.label) == ["1", "note"])
        #expect(string.substring(with: cuts[0].range) == "[^1]: First line\ncontinues lazily\n    and indented.")
        #expect(string.substring(with: cuts[0].markerRange) == "[^1]: ")
        #expect(string.substring(with: cuts[0].textRange) == "First line\ncontinues lazily\n    and indented.")
        #expect(string.substring(with: cuts[1].range) == "[^note]: Second.\n\n    Indented paragraph of the note.")

        let document = HaloMarkdown.parse(text)
        #expect(document.footnotes.map(\.label) == ["1", "note"])
        #expect(document.footnotes[0].text == "First line\ncontinues lazily\n    and indented.")
        #expect(document.footnoteReferences.map(\.label) == ["1", "note"])
        let after = try #require(document.topLevelBlocks.first { string.substring(with: $0.range) == "After." })
        #expect(after.kind == .paragraph)
    }

    @Test func emojiBeforeALink() throws {
        let text = "👩🏽‍💻 [[Plan]]"
        // 👩 4 bytes, 🏽 4, the joiner 3, 💻 4 and a space: `[` is UTF-8 column 17.
        #expect(LineTable(text).utf16Offset(line: 1, column: 17) == 8)
        let link = try #require(HaloMarkdown.parse(text).links.first)
        #expect(link.range.location == 8)
        #expect((text as NSString).substring(with: link.range) == "[[Plan]]")
    }

    @Test func lineTableHandlesEveryLineEnding() {
        let table = LineTable("a\r\nb\rc\nd")
        #expect(table.lineCount == 4)
        #expect(table.utf16Offset(line: 2, column: 1) == 3)
        #expect(table.utf16Offset(line: 3, column: 1) == 5)
        #expect(table.utf16Offset(line: 4, column: 2) == 8)
        #expect(table.contentRange(ofLine: 1) == NSRange(location: 0, length: 1))
        #expect(table.line(containing: 4) == 2)
        #expect(table.utf16Offset(line: 9, column: 1) == 8)
    }

    @Test func lineTableCountsSurrogatePairs() {
        let table = LineTable("x\né🎉y")
        // é is 2 UTF-8 bytes and 1 UTF-16 unit; 🎉 is 4 bytes and 2 units.
        #expect(table.utf16Offset(line: 2, column: 3) == 3)
        #expect(table.utf16Offset(line: 2, column: 7) == 5)
    }
}
