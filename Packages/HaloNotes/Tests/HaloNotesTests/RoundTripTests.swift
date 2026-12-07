import Foundation
import HaloNotes
import Testing

/// Round trip first (design D3, task 3.1): parsing reads the note and never owns a
/// byte it does not report. Later sections extend this suite.
@Suite struct RoundTripTests {
    @Test(arguments: Fixtures.names)
    func decodingKeepsEveryByte(name: String) throws {
        let data = try Fixtures.data(name)
        #expect(Data(try Fixtures.text(name).utf8) == data)
    }

    @Test(arguments: Fixtures.names)
    func topLevelBlocksAndGapsTileTheNote(name: String) throws {
        let data = try Fixtures.data(name)
        let text = try Fixtures.text(name)
        let string = text as NSString
        let blocks = HaloMarkdown.parse(text).topLevelBlocks
        if !data.isEmpty { #expect(!blocks.isEmpty) }
        var cursor = 0
        var pieces: [String] = []
        for block in blocks {
            #expect(block.range.location >= cursor, "\(name): \(block.kind) overlaps the block before it")
            #expect(block.range.length > 0, "\(name): empty \(block.kind)")
            guard block.range.location >= cursor else { continue }
            pieces.append(string.substring(with: NSRange(location: cursor, length: block.range.location - cursor)))
            pieces.append(string.substring(with: block.range))
            cursor = NSMaxRange(block.range)
        }
        pieces.append(string.substring(from: cursor))
        #expect(Data(pieces.joined().utf8) == data, "\(name): blocks and gaps do not reproduce the note")
    }

    @Test(arguments: Fixtures.names)
    func twoParsesAreEqual(name: String) throws {
        let text = try Fixtures.text(name)
        #expect(HaloMarkdown.parse(text) == HaloMarkdown.parse(text))
    }

    @Test(arguments: Fixtures.names)
    func everyRangeIsInsideTheTextOnGraphemeBoundaries(name: String) throws {
        let text = try Fixtures.text(name)
        let length = text.utf16.count
        for (label, range) in allRanges(HaloMarkdown.parse(text)) {
            #expect(
                range.location >= 0 && NSMaxRange(range) <= length, "\(name): \(label) \(range) is outside the text")
            #expect(
                isGraphemeBoundary(range.location, in: text) && isGraphemeBoundary(NSMaxRange(range), in: text),
                "\(name): \(label) \(range) splits a grapheme")
        }
    }

    @Test func largeFixtureIsDeterministicAndTiles() throws {
        let text = NoteFixture.large(words: 3_000, seed: 15)
        #expect(text == NoteFixture.large(words: 3_000, seed: 15))
        #expect(text != NoteFixture.large(words: 3_000, seed: 16))
        let document = HaloMarkdown.parse(text)
        let frontMatter = try #require(document.frontMatter)
        let contentLines = (text as NSString).substring(with: frontMatter.contentRange).split(separator: "\n")
        #expect(contentLines.count == 40)
        let kinds = Set(document.topLevelBlocks.map { "\($0.kind)" })
        for kind in ["heading(level: 2)", "paragraph", "list(ordered: false)", "table", "codeBlock(fenced: true)"] {
            #expect(kinds.contains(kind), "the large fixture has no \(kind)")
        }
        #expect(document.links.contains { $0.syntax == .wikilink })
        #expect(document.tags.contains { $0.source == .body })
        #expect(!document.tasks.isEmpty)
        let headings = document.headings.count
        #expect(headings >= 10 && headings <= 12)
        let string = text as NSString
        var rebuilt = ""
        var cursor = 0
        for block in document.topLevelBlocks {
            rebuilt += string.substring(with: NSRange(location: cursor, length: block.range.location - cursor))
            rebuilt += string.substring(with: block.range)
            cursor = NSMaxRange(block.range)
        }
        rebuilt += string.substring(from: cursor)
        #expect(rebuilt == text)
    }

    @Test func fixturesCoverTheirKinds() throws {
        let sample = try Fixtures.text("commonmark-sample")
        #expect(sample.split(separator: "\n", omittingEmptySubsequences: false).count >= 200)
        let kinds = Set(HaloMarkdown.parse(sample).blocks.map { "\($0.kind)" })
        for kind in [
            "heading(level: 6)", "paragraph", "list(ordered: true)", "list(ordered: false)", "blockQuote",
            "codeBlock(fenced: true)", "codeBlock(fenced: false)", "table", "thematicBreak", "html",
        ] {
            #expect(kinds.contains(kind), "commonmark-sample has no \(kind)")
        }
        #expect(try Fixtures.text("crlf").contains("\r\n"))
        #expect(try Fixtures.text("bom").unicodeScalars.first == "\u{FEFF}")
        #expect(try Fixtures.data("empty").isEmpty)
    }
}
