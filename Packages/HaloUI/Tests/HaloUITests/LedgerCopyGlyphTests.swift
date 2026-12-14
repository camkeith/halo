import Testing

@testable import HaloUI

@Suite struct LedgerCopyGlyphTests {
    @Test func confirmationShowsTheCheckmark() {
        #expect(LedgerCopyGlyph.showsCheckmark(copied: true, shown: true, showingCheckmark: false))
    }

    @Test func confirmationEndingUnderThePointerReturnsToCopy() {
        #expect(!LedgerCopyGlyph.showsCheckmark(copied: false, shown: true, showingCheckmark: true))
    }

    @Test func confirmationEndingAfterThePointerLeftKeepsTheCheckmarkWhileHidden() {
        // The button fades out, so switching to the copy glyph here would flash it.
        #expect(LedgerCopyGlyph.showsCheckmark(copied: false, shown: false, showingCheckmark: true))
    }

    @Test func hoveringAgainShowsCopy() {
        #expect(!LedgerCopyGlyph.showsCheckmark(copied: false, shown: true, showingCheckmark: true))
    }

    @Test func hiddenIdleButtonKeepsCopy() {
        #expect(!LedgerCopyGlyph.showsCheckmark(copied: false, shown: false, showingCheckmark: false))
    }
}
