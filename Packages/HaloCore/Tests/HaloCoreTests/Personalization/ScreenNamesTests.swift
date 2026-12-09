import HaloCore
import Testing

@Suite struct ScreenNamesTests {
    private let common = CommonWords(notCommon: ["oluwaseun", "siobhan", "gallagher", "pgvector", "eoin", "mairéad"])

    @Test func authorPrefix() {
        let names = ScreenNames.extract(
            windowTitle: nil, around: nil, thread: ["Oluwaseun: sounds good"], commonWords: common)
        #expect(names == ["Oluwaseun"])
    }

    @Test func titleName() {
        let names = ScreenNames.extract(
            windowTitle: "Re: Q3 plan - Siobhan Gallagher", around: nil, thread: [], commonWords: common)
        #expect(names == ["Siobhan Gallagher"])
    }

    @Test func sentenceInitialCommonWordIsNotAName() {
        let names = ScreenNames.extract(
            windowTitle: nil, around: "Thanks for the notes. Sounds good to me, Eoin.", thread: [], commonWords: common)
        #expect(names == ["Eoin"])
    }

    @Test func innerCapitalIsKept() {
        let names = ScreenNames.extract(
            windowTitle: nil, around: "we store embeddings in pgVector now", thread: [], commonWords: common)
        #expect(names == ["pgVector"])
    }

    @Test func digitsAreNotNames() {
        let names = ScreenNames.extract(
            windowTitle: "Q3 Plan", around: "Room 4B", thread: [], commonWords: CommonWords(notCommon: ["q3", "4b"]))
        #expect(names.isEmpty)
    }

    @Test func titleFirstThenThreadThenAround() {
        let names = ScreenNames.extract(
            windowTitle: "Notes for Eoin", around: "ask Siobhan", thread: ["Oluwaseun: hi"], commonWords: common)
        #expect(names == ["Eoin", "Oluwaseun", "Siobhan"])
    }

    @Test func atMostFortyNames() {
        let people = (0..<60).map { "Zed" + letterCode($0, width: 2) }
        let thread = people.map { "\($0): hi" }
        let notCommon = Set(people.map { $0.lowercased() })
        let names = ScreenNames.extract(
            windowTitle: nil, around: nil, thread: thread, commonWords: CommonWords(notCommon: notCommon))
        #expect(names.count == ScreenNames.maximumNames)
    }

    @Test func candidatesAreCapitalizedOrInnerCapitalWords() {
        let words = ScreenNames.candidates(
            windowTitle: "Re: Q3 plan - Siobhan Gallagher", around: "we store it in pgVector, thanks",
            thread: ["Oluwaseun: sounds good"])
        #expect(words == ["Re", "Siobhan", "Gallagher", "pgVector", "Oluwaseun"])
    }
}

/// `value` in base 26 as `width` lowercase letters, for generated words with no digits: 0 is "aa", 27 is "bb".
func letterCode(_ value: Int, width: Int) -> String {
    var letters: [Character] = []
    var rest = value
    for _ in 0..<width {
        letters.insert(Character(UnicodeScalar(UInt8(97 + rest % 26))), at: 0)
        rest /= 26
    }
    return String(letters)
}
