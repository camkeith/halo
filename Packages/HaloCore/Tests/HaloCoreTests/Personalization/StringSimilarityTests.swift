import HaloCore
import Testing

/// Expected values were checked against jellyfish 1.x, the research prototype's library.
@Suite struct StringSimilarityTests {
    @Test func levenshteinRatio() {
        #expect(abs(StringSimilarity.levenshteinRatio("kitten", "sitting") - 0.5714) < 0.001)
        #expect(abs(StringSimilarity.levenshteinRatio("szaphirr", "szaphir") - 0.875) < 0.001)
        #expect(StringSimilarity.levenshteinRatio("same", "same") == 1)
    }

    @Test func jaroWinkler() {
        #expect(abs(StringSimilarity.jaroWinkler("martha", "marhta") - 0.9611) < 0.001)
        #expect(abs(StringSimilarity.jaroWinkler("dwayne", "duane") - 0.84) < 0.001)
        #expect(abs(StringSimilarity.jaroWinkler("dixon", "dicksonx") - 0.8133) < 0.001)
        #expect(abs(StringSimilarity.jaroWinkler("OLWXN", "OLWSN") - 0.9067) < 0.001)
    }

    @Test func metaphoneKeys() {
        // Original Metaphone spells "TH" as 0, so "Thompson" is 0MPSN (jellyfish agrees), not PHP's TMSN.
        #expect(StringSimilarity.metaphone("Thompson") == "0MPSN")
        #expect(StringSimilarity.metaphone("Safeer") == "SFR")
        #expect(StringSimilarity.metaphone("Szaphir") == "SSFR")
        #expect(StringSimilarity.metaphone("Safeer") != StringSimilarity.metaphone("Szaphir"))
        let expected = [
            "knight": "NT", "wright": "RT", "school": "SXL", "character": "XRKTR", "judge": "JJ", "phone": "FN",
            "xavier": "SFR", "science": "SSNS", "which": "WX", "ghost": "KHST", "bough": "B", "thumb": "0M",
            "nation": "NXN", "caesar": "KSR", "quick": "KK", "yellow": "YL", "gnome": "NM", "aero": "ER", "hugh": "H",
            "tchaikovsky": "XKFSK", "barclays": "BRKLS", "barkleys": "BRKLS", "oluwaseun": "OLWSN",
            "shovel": "XFL", "river": "RFR",
        ]
        for (word, key) in expected { #expect(StringSimilarity.metaphone(word) == key, "\(word)") }
    }

    @Test func emptyInputsAreZeroWithoutACrash() {
        #expect(StringSimilarity.levenshteinRatio("", "") == 0)
        #expect(StringSimilarity.levenshteinRatio("", "abc") == 0)
        #expect(StringSimilarity.jaroWinkler("", "") == 0)
        #expect(StringSimilarity.jaroWinkler("abc", "") == 0)
        #expect(StringSimilarity.metaphone("") == "")
        #expect(StringSimilarity.metaphone("123 !!") == "")
    }
}
