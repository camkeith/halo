import HaloCore
import Testing

@Suite struct TermFoldTests {
    @Test func accentsCaseAndSpacesFoldAway() {
        #expect(TermFold.match("Joaquín") == "joaquin")
        #expect(TermFold.match("joaquin") == "joaquin")
        #expect(TermFold.match("Joa quin") == "joaquin")
        #expect(TermFold.match("PG vector") == "pgvector")
        #expect(TermFold.match("pgvector") == "pgvector")
        #expect(TermFold.match("tRPC") == "trpc")
        #expect(TermFold.match("T R P C") == "trpc")
        #expect(TermFold.match("e-mail 2.0") == "email20")
    }

    @Test func latinLettersWithoutDecompositionAreSpelledOut() {
        #expect(TermFold.match("Straße") == "strasse")
        #expect(TermFold.match("Łódź") == "lodz")
        #expect(TermFold.match("Ærø") == "aero")
        #expect(TermFold.match("Þór Đặng") == "thordang")
    }

    @Test func nonLatinTermsHaveNoMatchFoldButAKey() {
        let ivan = "Иван"
        #expect(TermFold.match(ivan) == "")
        #expect(!TermFold.key(ivan).isEmpty)
        #expect(TermFold.key(ivan) == TermFold.key("иван"))
        #expect(TermFold.key(ivan) != TermFold.key("Пётр"))
        #expect(TermFold.match("Joaquín Иван") == "")
        #expect(TermFold.key("住所") == "住所")
        #expect(TermFold.key("ｱﾄﾞﾚｽ") == "アドレス")
        #expect(TermFold.key("ドア") != TermFold.key("トア"))
    }

    @Test func latinKeyIsTheMatchFold() {
        #expect(TermFold.key("PG Vector") == TermFold.key("pgvector"))
        #expect(TermFold.key("Joaquín") == "joaquin")
    }

    @Test func punctuationOnlyHasAnEmptyKey() {
        #expect(TermFold.key("---") == "")
        #expect(TermFold.key("!!! ...") == "")
        #expect(TermFold.key("2024") == "2024")
    }

    @Test func asciiKeepsCaseSpacesApostrophesAndHyphens() {
        #expect(TermFold.ascii("Joaquín Núñez") == "Joaquin Nunez")
        #expect(TermFold.ascii("O’Brien-Smith, Jr.") == "O'Brien-Smith Jr")
        #expect(TermFold.ascii("Straße  ŁÓDŹ") == "Strasse LODZ")
        #expect(TermFold.ascii("Иван") == "")
        #expect(TermFold.ascii("tRPC (v2)!") == "tRPC v2")
    }
}
