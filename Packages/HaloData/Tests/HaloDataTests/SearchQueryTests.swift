import Foundation
import Testing

@testable import HaloData

@Suite struct SearchQueryTests {
    @Test func onlyPlainWordsAreSearchedByMeaning() {
        func words(_ text: String) -> String? { SearchQuery.parse(text, visibleKinds: [.note, .dictation]).plainWords }
        #expect(words(" roof repair cost ") == "roof repair cost")
        for text in ["", "\"roof repair\"", "roof -tiles", "roof OR gutter", "file:roof", "roof type:note"] {
            #expect(words(text) == nil)
        }
    }

    let all: Set<SearchScope> = [.note, .meeting, .dictation]
    let shipping: Set<SearchScope> = [.dictation]

    private func match(_ text: String, _ kind: SearchScope = .dictation, visible: Set<SearchScope>? = nil) -> String? {
        SearchQuery.parse(text, visibleKinds: visible ?? all).plan(for: kind)?.match
    }

    @Test(arguments: [
        ("pricing tiers", "\"pricing\" AND \"tiers\"*"),
        ("\"launch plan\" OR roadmap", "\"launch plan\" OR \"roadmap\"*"),
        ("(a OR b) c", "(\"a\" OR \"b\") AND \"c\"*"),
        ("NEAR( a* ^b \"c", "\"NEAR\" AND (\"a*\" AND \"^b\" AND \"c\")"),
        ("say 5\"", "\"say\" AND \"5\"\"\"*"),
        ("quart", "\"quart\"*"),
        ("12:30", "\"12:30\"*"),
        ("foo:bar", "\"foo:bar\"*"),
        ("a ^^^ b", "\"a\" AND \"b\"*"),
        ("x AND y", "\"x\" AND \"AND\" AND \"y\"*"),
        ("or not", "\"or\" AND \"not\"*"),
        ("((deep OR (er)", "\"deep\" OR \"er\""),
        ("a) b", "\"a\" AND \"b\"*"),
        ("content:\"launch plan\"", "{raw_text cleaned_text corrected_text} : \"launch plan\""),
    ])
    func emitsQuotedFts(query: String, expected: String) {
        #expect(match(query) == expected)
    }

    @Test func plainTermsHaveNoProblem() {
        let query = SearchQuery.parse("pricing 12:30 foo:bar", visibleKinds: all)
        #expect(query.problems.isEmpty)
        #expect(!query.isEmpty)
    }

    @Test func emptyQueriesAreEmpty() {
        for text in ["", "   ", "^^^", "-", "()", "\"\"", "OR", "-(", "tag:", "type:"] {
            let query = SearchQuery.parse(text, visibleKinds: all)
            #expect(query.isEmpty, "\(text)")
            #expect(query.problems.isEmpty, "\(text)")
        }
    }

    @Test func titleAndContentColumns() {
        #expect(match("file:launch", .note) == "{title} : \"launch\"")
        #expect(match("file:launch", .meeting) == "{title} : \"launch\"")
        #expect(SearchQuery.parse("file:launch", visibleKinds: all).plan(for: .dictation) == nil)
        #expect(match("content:launch", .note) == "{body} : \"launch\"")
        #expect(match("content:launch", .dictation) == "{raw_text cleaned_text corrected_text} : \"launch\"")
        #expect(SearchQuery.parse("content:launch", visibleKinds: all).plan(for: .meeting) == nil)
        #expect(match("file:launch OR budget", .dictation) == "\"budget\"*")
        #expect(match("file:\"launch plan\"", .note) == "{title} : \"launch plan\"")
    }

    @Test func topLevelNegation() throws {
        let query = SearchQuery.parse("budget -draft", visibleKinds: all)
        let plan = try #require(query.plan(for: .dictation))
        #expect(plan.match == "\"budget\"")
        #expect(plan.negations == ["\"draft\""])
        #expect(query.problems.isEmpty)

        let lone = try #require(SearchQuery.parse("-draft", visibleKinds: all).plan(for: .note))
        #expect(lone.match == nil)
        #expect(lone.negations == ["\"draft\""])

        let group = try #require(SearchQuery.parse("-(a OR b) c", visibleKinds: all).plan(for: .note))
        #expect(group.match == "\"c\"*")
        #expect(group.negations == ["\"a\" OR \"b\""])

        let title = try #require(SearchQuery.parse("budget -file:x", visibleKinds: all).plan(for: .dictation))
        #expect(title.negations.isEmpty)
    }

    @Test func minusInsideOrAndParenthesesIsDropped() {
        let inOr = SearchQuery.parse("a OR -b", visibleKinds: all)
        #expect(inOr.plan(for: .note)?.match == "\"a\"")
        #expect(inOr.plan(for: .note)?.negations == [])
        #expect(inOr.problems == [SearchQuery.minusPlacementProblem])

        let inGroup = SearchQuery.parse("(a -b) c", visibleKinds: all)
        #expect(inGroup.plan(for: .note)?.match == "\"a\" AND \"c\"*")
        #expect(inGroup.problems == [SearchQuery.minusPlacementProblem])
    }

    @Test func filterInParenthesesIsText() {
        let query = SearchQuery.parse("(tag:work OR budget)", visibleKinds: all)
        #expect(query.plan(for: .dictation)?.match == "\"tag:work\" OR \"budget\"")
        #expect(query.filters.isEmpty)
        #expect(query.problems == [SearchQuery.filterPlacementProblem])

        let afterOr = SearchQuery.parse("budget OR after:2026-12-01", visibleKinds: all)
        #expect(afterOr.plan(for: .dictation)?.match == "\"budget\" OR \"after:2026-12-01\"")
        #expect(afterOr.problems == ["Filters work outside parentheses and OR."])
    }

    @Test func tagAndPathFilters() throws {
        let query = SearchQuery.parse("tag:#Work/Halo path:\"Work / Clients\" budget", visibleKinds: all)
        #expect(
            query.filters == [
                .init(kind: .tag("work/halo"), negated: false), .init(kind: .path("work/clients"), negated: false),
            ])
        #expect(query.plan(for: .dictation) == nil)
        #expect(query.plan(for: .meeting) == nil)
        #expect(try #require(query.plan(for: .note)).match == "\"budget\"*")

        let negated = SearchQuery.parse("-tag:work -path:Work", visibleKinds: all)
        #expect(negated.plan(for: .dictation) != nil)
        #expect(negated.filters.allSatisfy { $0.negated })
    }

    @Test func typeFilter() {
        let notes = SearchQuery.parse("type:notes", visibleKinds: all)
        #expect(notes.filters == [.init(kind: .type(.note), negated: false)])
        #expect(notes.plan(for: .note) != nil)
        #expect(notes.plan(for: .meeting) == nil)
        #expect(notes.plan(for: .dictation) == nil)

        let union = SearchQuery.parse("type:Meeting type:dictation", visibleKinds: all)
        #expect(union.plan(for: .note) == nil)
        #expect(union.plan(for: .meeting) != nil)
        #expect(union.plan(for: .dictation) != nil)

        let excluded = SearchQuery.parse("-type:dictation", visibleKinds: all)
        #expect(excluded.plan(for: .dictation) == nil)
        #expect(excluded.plan(for: .note) != nil)
    }

    @Test func unknownTypeMatchesNothing() {
        let query = SearchQuery.parse("budget type:email", visibleKinds: all)
        #expect(query.problems == ["type: takes note, meeting or dictation."])
        #expect(!query.isEmpty)
        for kind in all { #expect(query.plan(for: kind) == nil) }

        let two = SearchQuery.parse("type:email", visibleKinds: [.note, .dictation])
        #expect(two.problems == ["type: takes note or dictation."])
    }

    @Test func hiddenTypeIsUnknown() {
        let query = SearchQuery.parse("type:note", visibleKinds: shipping)
        #expect(query.problems == ["type: takes dictation."])
        #expect(query.plan(for: .dictation) == nil)
        #expect(query.plan(for: .note) == nil)
    }

    @Test func tagAndFileWithOnlyDictations() {
        let tag = SearchQuery.parse("budget tag:work", visibleKinds: shipping)
        #expect(tag.problems == ["Ignored tag:, which only applies to notes."])
        #expect(tag.filters.isEmpty)
        #expect(tag.plan(for: .dictation)?.match == "\"budget\"")

        let path = SearchQuery.parse("path:Work", visibleKinds: shipping)
        #expect(path.problems == ["Ignored path:, which only applies to notes."])
        #expect(path.isEmpty)

        // Each operator once, in the order typed, in one sentence.
        let both = SearchQuery.parse("path:Work tag:a tag:b", visibleKinds: shipping)
        #expect(both.problems == ["Ignored path: and tag:, which only apply to notes."])

        let file = SearchQuery.parse("file:x", visibleKinds: shipping)
        #expect(file.problems == ["Dictations have no title. Try content:."])
        #expect(file.plan(for: .dictation)?.match == "\"x\"")
    }

    @Test func dateFilters() throws {
        let query = SearchQuery.parse("after:2026-12-01 before:2026-12-02", visibleKinds: all)
        let after = try #require(SearchQuery.Day("2026-12-01"))
        let before = try #require(SearchQuery.Day("2026-12-02"))
        #expect(
            query.filters == [.init(kind: .after(after), negated: false), .init(kind: .before(before), negated: false)])
        #expect(query.problems.isEmpty)
        #expect(query.plan(for: .note)?.match == nil)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(StoreTime.string(from: after.start(in: calendar)) == "2026-12-01T05:00:00Z")
        #expect(SearchQuery.Day("2026-02-30") == nil)
        #expect(SearchQuery.Day("2026-1-01") == nil)
    }

    @Test func unknownDateMatchesNothing() {
        let query = SearchQuery.parse("after:yesterday", visibleKinds: all)
        #expect(query.problems == ["after: takes a date like 2026-12-01."])
        for kind in all { #expect(query.plan(for: kind) == nil) }

        let negated = SearchQuery.parse("budget -before:soon", visibleKinds: all)
        #expect(negated.problems == ["before: takes a date like 2026-12-01."])
        #expect(negated.plan(for: .note)?.match == "\"budget\"")
    }

    @Test func audioFilter() {
        let query = SearchQuery.parse("has:audio", visibleKinds: all)
        #expect(query.filters == [.init(kind: .audio, negated: false)])
        #expect(query.plan(for: .note) == nil)
        #expect(query.plan(for: .dictation) != nil)
        #expect(query.plan(for: .meeting) != nil)

        let video = SearchQuery.parse("has:video", visibleKinds: all)
        #expect(video.problems == ["has: takes audio."])
        #expect(video.plan(for: .dictation) == nil)
    }

    @Test func personArrivesWithPeople() {
        let query = SearchQuery.parse("person:ana", visibleKinds: all)
        #expect(query.problems == ["person: isn’t a filter. Search for the name, or open People."])
        #expect(query.isEmpty)
        let grouped = SearchQuery.parse("(person:ana OR budget)", visibleKinds: all)
        #expect(grouped.problems == ["person: isn’t a filter. Search for the name, or open People."])
        #expect(grouped.plan(for: .dictation)?.match == "\"budget\"")
    }

    @Test func problemsAreListedOnce() {
        let query = SearchQuery.parse("(tag:a OR tag:b) (path:c OR x)", visibleKinds: all)
        #expect(query.problems == [SearchQuery.filterPlacementProblem])
    }

    @Test func scopedAddsTopLevelFilters() {
        let query = SearchQuery.parse("budget", visibleKinds: all).scoped(tag: "#Work", path: "Work/Clients")
        #expect(
            query.filters == [
                .init(kind: .tag("work"), negated: false), .init(kind: .path("work/clients"), negated: false),
            ])
        #expect(query.plan(for: .dictation) == nil)
    }

    @Test func hintsFollowVisibleKinds() {
        #expect(
            SearchQuery.hints(visibleKinds: shipping) == ["\"exact phrase\"", "-word", "after:2026-12-01", "has:audio"])
        #expect(
            SearchQuery.hints(visibleKinds: all) == [
                "\"exact phrase\"", "-word", "file:title", "content:words", "tag:work", "path:Work/Clients",
                "type:note", "after:2026-12-01", "has:audio",
            ])
        let notes = SearchQuery.hints(visibleKinds: [.note])
        #expect(!notes.contains("has:audio"))
        #expect(notes.contains("tag:work"))
    }

    @Test func parseNeverTraps() {
        var generator = SeededGenerator(seed: 7)
        for _ in 0..<5_000 {
            let text = fuzzString(using: &generator)
            for visible in [all, shipping] {
                let query = SearchQuery.parse(text, visibleKinds: visible)
                for kind in visible { _ = query.plan(for: kind) }
            }
        }
    }
}

/// SplitMix64: a fixed sequence for a seed.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// A random string over the search operator alphabet, FTS5 syntax characters included.
func fuzzString(using generator: inout SeededGenerator) -> String {
    let alphabet = [
        "a", "b", "near", "x", " ", " ", "\"", "(", ")", "-", "*", "^", ":", "OR", "NEAR", "AND", "NOT", "tag:",
        "file:", "content:", "type:", "after:", "before:", "has:", "path:", "person:", "{", "}", "+", "'", "_", "/",
        "#", "2026-12-01", "audio", "note", "é", "\\", ",", ".", "\u{E000}", "0",
    ]
    let count = Int.random(in: 0...12, using: &generator)
    return (0..<count).map { _ in alphabet.randomElement(using: &generator) ?? "" }.joined()
}
