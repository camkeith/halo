import HaloCore
import Testing

@Suite struct TitleKeyTests {
    @Test func caseAndWhitespaceFold() {
        #expect(TitleKey.make("Q1  Planning ") == TitleKey.make("q1 planning"))
        #expect(TitleKey.make("Q1  Planning ") == "q1 planning")
    }

    @Test func canonicalEquivalentFormsMatch() {
        #expect(TitleKey.make("Caf\u{E9}") == TitleKey.make("Cafe\u{301}"))
    }

    @Test func diacriticsStaySignificant() {
        #expect(TitleKey.make("Caf\u{E9}") != TitleKey.make("Cafe"))
    }

    @Test func emptyStaysEmpty() {
        #expect(TitleKey.make("") == "")
        #expect(TitleKey.make(" \t\n ") == "")
    }
}
