import Foundation
import HaloCore
import Testing

@Suite struct AskPasteTests {
    @Test func characterLimit() {
        #expect(!AskPaste.isLong(String(repeating: "a", count: 1_000)))
        #expect(AskPaste.isLong(String(repeating: "a", count: 1_001)))
    }

    @Test func lineLimit() {
        let twenty = (1...20).map { "line \($0)" }.joined(separator: "\n")
        let twentyOne = (1...21).map { "line \($0)" }.joined(separator: "\n")
        #expect(AskPaste.lineCount(twenty) == 20)
        #expect(!AskPaste.isLong(twenty))
        #expect(AskPaste.isLong(twentyOne))
    }

    @Test func crlfCountsOnceAndCountsAsOneCharacter() {
        let twentyOne = (1...21).map { "l\($0)" }.joined(separator: "\r\n")
        #expect(AskPaste.lineCount(twentyOne) == 21)
        #expect(AskPaste.isLong(twentyOne))
        let twenty = (1...20).map { "l\($0)" }.joined(separator: "\r\n")
        #expect(!AskPaste.isLong(twenty))
    }

    @Test func wordsAndFirstLine() {
        #expect(AskPaste.wordCount("one two\nthree\t four  ") == 4)
        #expect(AskPaste.firstLine("\n  \n  Quarterly plan  \nmore") == "Quarterly plan")
        #expect(AskPaste.firstLine("") == "")
    }

    @Test func attachmentLimits() {
        let many = AskAttachmentLimits.accept(count: 14, existing: 0)
        #expect(many.accepted == 10)
        #expect(many.message == "Attached 10 of 14 files. Add up to 10 at a time.")
        let some = AskAttachmentLimits.accept(count: 5, existing: 8)
        #expect(some.accepted == 2)
        #expect(some.message != nil)
        let fits = AskAttachmentLimits.accept(count: 3, existing: 2)
        #expect(fits.accepted == 3)
        #expect(fits.message == nil)
        #expect(AskAttachmentLimits.accept(count: 2, existing: 10).accepted == 0)
        #expect(AskAttachmentLimits.maxExtractedCharacters == 200_000)
        #expect(AskAttachmentLimits.tooLargeMessage(name: "big.mov") == "big.mov is larger than 50 MB.")
    }
}
