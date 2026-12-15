import Foundation
import Testing

@testable import HaloData

@Suite struct UnlinkedMentionTests {
    @Test func candidatesFollowTheRules() async throws {
        try await withIndexedStore { store, _ in
            let robert = try await store.createNote(
                title: "Robert Chen", body: "---\naliases: Bob\n---\nRobert Chen is Bob", at: Date())
            let aliasMention = try await store.createNote(title: "D", body: "Bob said yes", at: Date())
            let titleMention = try await store.createNote(title: "F", body: "met robert chen today", at: Date())
            let inCode = try await store.createNote(title: "E", body: "run `Bob` now", at: Date())
            let partial = try await store.createNote(title: "G", body: "Bobby tables", at: Date())
            _ = try await store.createNote(title: "H", body: "[[Robert Chen]] and Bob", at: Date())
            let trashed = try await store.createNote(title: "I", body: "Bob again", at: Date())
            try await store.trashNote(id: trashed, at: Date())

            let candidates = try await store.unlinkedMentionCandidates(noteID: robert)
            #expect(Set(candidates.map(\.noteID)) == [aliasMention, titleMention, inCode])
            let terms = ["Robert Chen", "Bob"]
            let mentioned = candidates.filter { !FakeMentionFinder.mentions(of: terms, in: $0.body).isEmpty }
            #expect(Set(mentioned.map(\.noteID)) == [aliasMention, titleMention])
            #expect(!mentioned.map(\.noteID).contains(partial))
        }
    }

    @Test func quotesAndPunctuationOnlyTitlesAreSafe() async throws {
        try await withIndexedStore { store, _ in
            let quoted = try await store.createNote(title: "Say \"hi\"", at: Date())
            _ = try await store.createNote(title: "Other", body: "say hi there", at: Date())
            #expect(try await store.unlinkedMentionCandidates(noteID: quoted).count == 1)
            let symbols = try await store.createNote(title: "!!!", at: Date())
            #expect(try await store.unlinkedMentionCandidates(noteID: symbols).isEmpty)
            #expect(try await store.unlinkedMentionCandidates(noteID: "missing").isEmpty)
        }
    }
}

/// Stands in for HaloNotes' `MentionFinder` (HaloData does not depend on HaloNotes): whole-word, case-insensitive,
/// outside backtick code spans.
enum FakeMentionFinder {
    static func mentions(of terms: [String], in text: String) -> [NSRange] {
        let source = text as NSString
        var code: [NSRange] = []
        if let pattern = try? NSRegularExpression(pattern: "`[^`]*`") {
            code = pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).map(\.range)
        }
        var hits: [NSRange] = []
        for term in terms {
            let escaped = NSRegularExpression.escapedPattern(for: term)
            guard
                let pattern = try? NSRegularExpression(
                    pattern: "(?<![\\p{L}\\p{N}_])\(escaped)(?![\\p{L}\\p{N}_])", options: [.caseInsensitive])
            else { continue }
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length))
            where !code.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                hits.append(match.range)
            }
        }
        return hits
    }
}
