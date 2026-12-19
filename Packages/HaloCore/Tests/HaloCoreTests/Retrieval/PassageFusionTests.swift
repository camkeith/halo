import Foundation
import Testing

@testable import HaloCore

@Suite struct PassageFusionTests {
    private func term(_ text: String) -> AskQuery.Term { AskQuery.Term(text: text) }

    @Test func agreementBeatsEitherSearchAlone() {
        let both = PassageFusion.score(wordRank: 3, coverage: 1, meaningRank: 3, age: nil)
        #expect(both > PassageFusion.score(wordRank: 1, coverage: 1, meaningRank: nil, age: nil))
        #expect(both > PassageFusion.score(wordRank: nil, coverage: 0, meaningRank: 1, age: nil))
    }

    @Test func aWeakWordMatchDoesNotOutrankTheBestMeaning() {
        let best = PassageFusion.score(wordRank: nil, coverage: 0, meaningRank: 1, age: nil)
        #expect(best > PassageFusion.score(wordRank: 1, coverage: 0.25, meaningRank: nil, age: nil))
        #expect(PassageFusion.coverage(of: [term("boiler"), term("price")], in: "The boiler is old.") == 0.5)
        #expect(PassageFusion.coverage(of: [], in: "anything") == 0)
    }

    @Test func recencyBreaksNearTiesOnly() {
        let day = 86_400.0
        func meaning(_ rank: Int, _ age: Double?) -> Double {
            PassageFusion.score(wordRank: nil, coverage: 0, meaningRank: rank, age: age)
        }
        #expect(meaning(2, 0) > meaning(1, 400 * day))
        #expect(meaning(1, 400 * day) > meaning(4, 0))
        #expect(meaning(1, -day) == meaning(1, 0))
    }

    @Test func splitCoversTheTextInOrderWithinTheLimit() {
        let sentence = "The gutter over the porch is cracked and water runs down the brick. "
        let text = "# House 🚀\n\n" + String(repeating: sentence, count: 40) + String(repeating: "a", count: 1_500)
        let windows = AskPassages.split(text)
        #expect(windows.count > 3)
        #expect(windows.allSatisfy { !$0.isEmpty && $0.count <= AskPassages.windowLimit })
        #expect(zip(windows, windows.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound })
        let string = text as NSString
        let joined = windows.map { string.substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }.joined()
        let bare = { (value: String) in value.filter { !$0.isWhitespace } }
        #expect(bare(joined) == bare(text))
        #expect(AskPassages.split("").isEmpty)
        #expect(AskPassages.split(" \n\t ").isEmpty)
        let emoji = String(repeating: "👩‍👩‍👧‍👦", count: 200)
        let cut = AskPassages.split(emoji).map {
            (emoji as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count))
        }
        #expect(cut.joined() == emoji)
        #expect(cut.allSatisfy { !$0.unicodeScalars.contains("\u{FFFD}") })
    }
}
