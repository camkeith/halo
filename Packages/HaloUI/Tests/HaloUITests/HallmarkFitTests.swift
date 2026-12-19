import AppKit
import Testing

@testable import HaloUI

/// The notch's condensed hallmark fits the dial's 296 pt column (improve-notch-island D19, task 7.2). The hosted
/// case over the App's `SpeechEngineID.displayName` values is task 12.5's.
@Suite @MainActor struct HallmarkFitTests {
    private static let column: CGFloat = 296

    init() throws {
        try HaloFonts.registerBundledFonts()
    }

    @Test func worstCaseFits() {
        let width = HallmarkView.width(text: "on this Mac \u{00B7} Parakeet TDT v2 \u{00B7} 12.40 s", style: .condensed)
        #expect(width <= Self.column)
        // The measurement includes the 14 pt mark and its 8 pt gap, so it is not the bare text.
        #expect(width > 250)
    }

    @Test(arguments: ["Parakeet Ultra", "Parakeet TDT v2", "Apple Speech"])
    func everyEngineFits(engine: String) {
        let text = "on this Mac \u{00B7} \(engine) \u{00B7} 12.40 s"
        #expect(HallmarkView.width(text: text, style: .condensed) <= Self.column)
    }

    @Test func condensedIsNarrowerThanStandardAndKeepsTheMark() {
        let text = "on this Mac \u{00B7} Parakeet Ultra \u{00B7} 0.38 s"
        let standard = HallmarkView.width(text: text, style: .standard)
        let condensed = HallmarkView.width(text: text, style: .condensed)
        let compact = HallmarkView.width(text: text, style: .compact)
        #expect(condensed < standard)
        #expect(abs(condensed - compact - (HallmarkView.markInk.width + HallmarkView.markGap)) < 0.001)
        #expect(HallmarkView.condensedType.wdth == 75)
        #expect(HallmarkView.condensedType.size == 11)
    }
}
