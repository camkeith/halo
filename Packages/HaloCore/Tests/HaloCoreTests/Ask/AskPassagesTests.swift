import Foundation
import HaloCore
import Testing

@Suite struct AskPassagesTests {
    let promise = AskQuery.Term(text: "promise", prefix: "promis")
    let dev = AskQuery.Term(text: "dev")

    func filler(_ count: Int, _ word: String = "Filler") -> String {
        (0..<count).map { "\(word) sentence number \($0) about nothing much." }.joined(separator: " ")
    }

    @Test func matchesWholeWordsAndPrefixes() {
        let text = "I promised Dev the deck. Developers promise less. dev's"
        let matches = AskPassages.matches(in: text, terms: [promise, dev])
        let words = matches.map {
            (text as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count))
        }
        #expect(words == ["promised", "Dev", "promise", "dev's"])
    }

    @Test func phrasesMatchAnywhere() {
        let text = "The Launch Plan moved. launch plans too."
        let matches = AskPassages.matches(in: text, terms: [AskQuery.Term(text: "launch plan", isPhrase: true)])
        #expect(matches.count == 2)
    }

    @Test func windowsAreSentenceBoundedAndCapped() {
        let text = filler(20) + " I promised Dev the deck by Friday. " + filler(20, "Other")
        let matches = AskPassages.matches(in: text, terms: [promise, dev])
        let windows = AskPassages.windows(text: text, matches: matches)
        #expect(windows.count == 1)
        let window = windows[0]
        #expect(window.range.count <= AskPassages.windowLimit)
        #expect(window.text.contains("I promised Dev the deck by Friday."))
        #expect(window.text.hasSuffix("."))
        #expect(window.text.first?.isUppercase == true)
        #expect(window.matches.count == 2)
    }

    @Test func atMostTwoWindows() {
        let text = [filler(15), "Dev called.", filler(15), "Dev again.", filler(15), "Dev thrice.", filler(15)]
            .joined(separator: " ")
        let windows = AskPassages.windows(text: text, matches: AskPassages.matches(in: text, terms: [dev]))
        #expect(windows.count == 2)
        #expect(windows[0].text.contains("Dev called."))
        #expect(windows[1].text.contains("Dev again."))
        #expect(!windows[0].range.overlaps(windows[1].range))
    }

    @Test func longSentenceIsCutAroundTheMatch() {
        let words = (0..<300).map { "word\($0)" }
        let text = (words[..<150] + ["Dev"] + words[150...]).joined(separator: " ")
        let windows = AskPassages.windows(text: text, matches: AskPassages.matches(in: text, terms: [dev]))
        #expect(windows.count == 1)
        #expect(windows[0].range.count <= AskPassages.windowLimit)
        #expect(windows[0].text.contains("Dev"))
        #expect(windows[0].text.hasPrefix("word"))
        #expect(!windows[0].text.hasSuffix(" "))
    }

    @Test func noMatchesNoWindows() {
        #expect(AskPassages.windows(text: "nothing here", matches: []).isEmpty)
    }

    @Test func chunksRankByTermOverlap() {
        let paragraphs = [
            String(repeating: "Intro words only. ", count: 40),
            String(repeating: "The pricing tiers and the promise to Dev. ", count: 20),
            String(repeating: "Closing words only. ", count: 40),
        ]
        let text = paragraphs.joined(separator: "\n\n")
        let all = AskPassages.rankChunks(text: text, terms: [promise, dev], budgetCharacters: 100_000)
        #expect(all.allSatisfy { $0.range.count <= AskPassages.chunkLimit })
        #expect(all.map(\.range.lowerBound) == all.map(\.range.lowerBound).sorted())
        let one = AskPassages.rankChunks(text: text, terms: [promise, dev], budgetCharacters: 900)
        #expect(one.count == 1)
        #expect(one[0].score == 2)
        #expect(one[0].text.contains("promise to Dev"))
    }

    @Test func smallParagraphsMerge() {
        let text = "One.\n\nTwo.\n\nThree."
        let chunks = AskPassages.rankChunks(text: text, terms: [], budgetCharacters: 1_000)
        #expect(chunks.count == 1)
        #expect(chunks[0].text == text)
    }

    @Test func evidenceLines() {
        #expect(
            AskPassages.evidenceLine(kinds: [.dictations], passages: 14, items: 6)
                == "Looked in your dictations · 14 passages in 6 dictations")
        #expect(
            AskPassages.evidenceLine(kinds: [.dictations], passages: 1, items: 1)
                == "Looked in your dictations · 1 passage in 1 dictation")
        #expect(
            AskPassages.evidenceLine(kinds: [.chats, .dictations], passages: 3, items: 2)
                == "Looked in your dictations and your chats · 3 passages in 2 items")
        #expect(
            AskPassages.evidenceLine(kinds: [.dictations], passages: 0, items: 0)
                == "Nothing in your dictations matched.")
        #expect(AskPassages.noWordsLine == "No words to search for in that question.")
    }
}
