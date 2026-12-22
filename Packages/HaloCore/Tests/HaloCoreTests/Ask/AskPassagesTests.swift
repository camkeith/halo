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
        func line(_ passages: Int, _ dates: AskSearchedDates) -> String {
            AskPassages.evidenceLine(
                kinds: [.dictations], passages: passages, items: passages, dates: dates,
                calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US"))
        }
        let day = AskSearchedDates(first: "2026-03-08", last: "2026-03-08")
        let other = AskSearchedDates(first: "2026-03-08", last: "2026-03-08", widened: true)
        #expect(line(1, day) == "Looked in your dictations from March 8, 2026 · 1 passage in 1 dictation")
        #expect(line(0, day) == "Nothing in your dictations from March 8, 2026 matched.")
        #expect(
            line(1, other)
                == "Nothing in your dictations from March 8, 2026 matched. Looked at other dates · "
                + "1 passage in 1 dictation")
        #expect(line(0, other) == "Nothing in your dictations matched, from March 8, 2026 or at any other date.")
        let before = AskSearchedDates(first: nil, last: "2026-03-07")
        #expect(line(1, before) == "Looked in your dictations up to March 7, 2026 · 1 passage in 1 dictation")
        let newest = AskSearchedDates(first: "2026-03-08", last: "2026-03-08", newestOnly: true)
        #expect(
            line(1, newest)
                == "Looked in your dictations from March 8, 2026 · the newest 1 passage in 1 dictation, not everything")
        #expect(AskSearchedDates(stored: newest.stored) == newest)
        func busy(_ total: Int?, _ passages: Int, _ items: Int, _ kinds: [AskScope.Kind]) -> String {
            var dates = newest
            dates.total = total
            return AskPassages.evidenceLine(
                kinds: kinds, passages: passages, items: items, dates: dates,
                calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US"))
        }
        #expect(
            busy(1_140, 12, 11, [.dictations])
                == "Looked in your dictations from March 8, 2026 · the newest 12 passages in 11 of 1,140 dictations")
        #expect(
            busy(2, 1, 1, [.dictations, .notes])
                == "Looked in your notes and your dictations from March 8, 2026 · the newest 1 passage in 1 of 2 items")
        // A count that is not larger than what is shown would contradict the line, so it is left out.
        #expect(busy(11, 12, 11, [.dictations]).hasSuffix("the newest 12 passages in 11 dictations, not everything"))
        let nothing = AskSearchedDates(first: "2026-03-08", last: "2026-03-08", unmatched: true)
        #expect(
            line(2, nothing)
                == "Nothing in your dictations matched, from March 8, 2026 or at any other date. "
                + "Showing the newest from that time · 2 passages in 2 dictations")
        #expect(line(0, nothing) == "Nothing in your dictations from March 8, 2026 matched.")
        var japanese = Calendar(identifier: .japanese)
        japanese.timeZone = .gmt
        let march = AskQueryTerms.parse(
            "budget on 2026-03-08", now: Date(timeIntervalSince1970: 1_781_000_000), calendar: japanese)
        #expect(AskSearchedDates(march, calendar: japanese)?.stored == "2026-03-08/2026-03-08")
        let every = AskSearchedDates(first: nil, last: nil)
        #expect(line(1, every) == "Looked in your dictations at every date · 1 passage in 1 dictation")
        #expect(AskSearchedDates(stored: before.stored) == before && AskSearchedDates(stored: every.stored) == every)
        let month = line(0, AskSearchedDates(first: "2026-11-01", last: "2026-11-30"))
        #expect(month.contains("November 1") && month.contains("30, 2026"))
        #expect(AskSearchedDates(stored: day.stored) == day && AskSearchedDates(stored: other.stored) == other)
        for (dates, stored) in [
            (
                AskSearchedDates(first: nil, last: "2026-03-08", newestOnly: true, total: 1_140),
                "/2026-03-08/newest/1140"
            ),
            (AskSearchedDates(first: nil, last: nil, unmatched: true), "//unmatched"),
            (AskSearchedDates(first: nil, last: nil, newestOnly: true, unmatched: true), "//unmatched/newest"),
            (
                AskSearchedDates(first: nil, last: nil, newestOnly: true, unmatched: true, total: 3),
                "//unmatched/newest/3"
            ),
            (AskSearchedDates(first: nil, last: nil, weak: true), "//weak"),
        ] {
            #expect(dates.stored == stored && AskSearchedDates(stored: stored) == dates, "\(stored)")
        }
        for broken in [
            "2026-03-08", "", "//", "//newest/", "//newest/0", "//newest/-3", "//newest/many", "//newest/3/4",
            "//other/newest", "//weak/3", "//later", "//unmatched/3", "//newest/unmatched",
        ] {
            #expect(AskSearchedDates(stored: broken) == nil, "\(broken)")
        }
        #expect(AskPassages.noWordsLine == "No words to search for in that question.")
    }
}
