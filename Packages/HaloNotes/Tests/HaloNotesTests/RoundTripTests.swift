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
