import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// A date is one of a stored memory's own words (add-agent-memory D3, D6). `AskQueryTerms.parse` reads a question, where a
/// date is the time to search in and is no search term. Forget and Replace described memories with it, so "I got sober on
/// Tuesday" had one main word left, and Forget named nothing that told it in other words.
@Suite struct MemoryForgetDateWordsTests {
    /// Asks what Forget would name, in a library where a note, a dictation and another memory say `told`, and other items
    /// only have the word or only the date.
    private func names(
        _ words: String, _ told: String, beside others: [String] = []
    ) async throws -> (all: Bool, nothingElse: Bool) {
        var result = (all: false, nothingElse: false)
        try await withAskStore { store, _ in
            let id = try await store.tell(words)
            let note = try await store.createNote(title: "Journal", body: told, at: askEpoch)
            let dictation = try await store.insertDictation(
                rawText: told, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            for (number, other) in others.enumerated() {
                _ = try await store.createNote(title: "Other \(number)", body: other, at: askEpoch)
            }
            let memory = try await store.save(told, from: .typed(typed(told)))
            let question = try await store.memoryForgetQuestion(id: id)
            let places = try await store.memoryPlaces(id: id)
            #expect(Set(question.alsoIn.map(\.id)) == Set(places.map(\.id)), "its page names the same items")
            let named = Set(places.map(\.id))
            result = (
                named.isSuperset(of: [note, dictation]) && question.similar.map(\.memoryID) == [memory],
                named.isSubset(of: [note, dictation])
            )
        }
        return result
    }

    @Test(arguments: [
        ("I got sober on Tuesday", "Cameron told me he got sober on Tuesday."),
        ("I relapsed yesterday", "Yesterday Cameron relapsed."),
        ("Payday is Friday", "They moved payday, and now it is on Friday."),
        ("I got sober on March 14 2025", "Jon remembers that he got sober on March 14."),
        ("I got sober on March 14 2025", "Cameron got sober in March 2025."),
        ("I got sober on 14 March 2025", "Sober since March 14, says Jon."),
        ("I got sober on March 14 2025", "2025-03-14: sober."),
        ("I am vegan as of January 2025", "Jon went vegan in January."),
        ("I started work on Monday", "On Monday my work started."),
        // Another text tells the same day with only a part of it.
        ("I got sober on Tuesday morning", "Cameron got sober on Tuesday."),
        ("My surgery is on Friday, March 14 2025", "The surgery is on Friday."),
        // Texts are split at an apostrophe, so what is left of a contraction is no main word.
        ("I've been sober since March 2025", "Cameron got sober in March 2025."),
        ("I've been sober since Tuesday", "Cameron got sober on Tuesday."),
        ("I\u{2019}ve been sober since Tuesday", "He said I\u{2019}ve been so happy and sober since Tuesday."),
        ("I haven't smoked since Monday", "On Monday Cameron stopped, and he has not smoked."),
        ("I'll be sober by Friday", "Cameron is sober on Friday."),
        ("Dr O'Brien is sober since Tuesday", "O'Brien got sober on Tuesday."),
        // The year alone, or the day alone.
        ("I got sober on March 14 2025", "Cameron got sober in 2025."),
        ("I got sober on March 14 2025", "Cameron was sober all of 2025."),
        ("I got sober on March 14 2025", "Cameron got sober on the 14th."),
        // Numbers of one or two digits.
        ("I got sober on 3/14", "Cameron got sober on 3/14."),
        ("I got sober on 12/20", "Cameron got sober on 12/20, he says."),
        ("I got sober on 3/14/2025", "Cameron got sober on 3/14."),
        ("I got sober on 3/14/2025", "Cameron got sober in 2025."),
        ("My locker is 42", "Locker number 42 is mine."),
        // The full stop is lost, so May could be another month beside the 14th.
        ("I got sober on March 14th", "Cameron got sober on the 14th. May was hard."),
        // Short and long names of the same day or month.
        ("I got sober on Tuesday", "Cameron got sober on Tue."),
        ("I got sober on Tue", "Cameron got sober on Tuesday."),
        ("I got sober in September", "Cameron got sober in Sept."),
        ("I got sober in Mar 2025", "Cameron got sober in March."),
    ])
    func forgetNamesWhatTellsItWithItsDate(_ words: String, _ told: String) async throws {
        let named = try await names(
            words, told,
            beside: ["Staying sober, vegan and at work.", "On Tuesday, Friday, March 14 2025 and Monday we met Jon."])
        #expect(named.all)
        #expect(named.nothingElse, "the word alone, or the date alone, names nothing")
    }

    /// These were named before the dates counted, some of them by chance, and must stay named: a memory with two other main
    /// words does not need its date, and a month with a year was never dropped.
    @Test(arguments: [
        ("I have been sober since March 2025", "Cameron got sober in March 2025."),
        ("Cameron was diagnosed on 14 March 2025", "Cameron was diagnosed at the clinic."),
        ("My lease ends on Friday", "The lease ends when Jon moves out."),
        ("The funeral is on Friday, March 14", "Jon speaks at the funeral on March 14."),
        ("The budget from Monday is 4471", "It says 4471 for the budget."),
        ("I have been sober since 2025", "2025 was when Cameron got sober."),
    ])
    func forgetNamesWhatItNamedBefore(_ words: String, _ told: String) async throws {
        #expect(try await names(words, told).all)
    }

    /// A quoted name of short or common words is one main word, and only the whole name counts.
    @Test(arguments: [
        ("My nickname is \"Al\"", "Al is the nickname they gave me.", "The nickname they gave me is Jon."),
        ("My band is \"The Who\"", "Jon says The Who is his band.", "Who is in the band?"),
        ("My locker is \"42\"", "Locker number 42 is mine.", "Locker number 43 is mine."),
    ])
    func forgetNamesWhatTellsItWithAShortName(_ words: String, _ told: String, _ other: String) async throws {
        let named = try await names(words, told, beside: [other])
        #expect(named.all && named.nothingElse)
    }

    /// The words of a memory are looked for as its texts are read, without accents.
    @Test(arguments: [
        ("Jon's café is in Málaga", "The cafe Jon has is in Malaga."),
        ("Jon's café is in Málaga", "In Málaga is the café that Jon has."),
        ("Jon's cafe is in Malaga", "In Málaga is the café that Jon has."),
        ("Cameron plays the naïve hero", "The naïve hero is played by Cameron."),
        ("Jon loves cafés", "The cafe Jon loves."),
    ])
    func forgetNamesWhatTellsItWithAccents(_ words: String, _ told: String) async throws {
        let named = try await names(words, told, beside: ["The café is open.", "Jon was in Málaga."])
        #expect(named.all && named.nothingElse)
    }

    /// When the date must tell the fact, another day, month or year in its place is not close, and in a date the day and
    /// the year are two numbers. `MemoryMentionsTests` has the texts with another date that stay named.
    @Test(arguments: [
        ("I got sober on March 14 2025", "Jon got sober on March 8 2025."),
        ("I got sober on March 14 2025", "Jon got sober on 8 March 2025."),
        ("I got sober on March 14 2025", "Jon got sober in March 2024."),
        ("I got sober on March 14 2025", "Jon got sober on March 14, 2024."),
        ("I got sober on March 14 2025", "Jon got sober in April."),
        ("I have been sober since March 2025", "Jon got sober on March 14, 2024."),
        ("I got sober on Tuesday", "Jon got sober on Friday."),
        ("I have been sober since March 2025", "Jon got sober in June 2025."),
        ("I've been sober since March 2025", "Jon got sober on 8 June 2025."),
        ("I got sober on March 14 2025", "Jon got sober on April 14 2025."),
        ("I got sober on Tuesday, March 14", "Jon got sober on Tuesday, April 4."),
        ("I got sober on Tuesday morning", "Jon got sober on Friday morning."),
        ("I got sober on March 14 2025", "Jon got sober on Mar 8."),
        ("I got sober on Tuesday, March 14", "Jon got sober on Tue, April 4."),
        ("I have been sober since March 2025", "Jon got sober in Sept 2025."),
        ("I got sober on 3/14", "Jon got sober on 4/2."),
        ("I got sober on 3/14/2025", "Jon got sober on 3/14/2024."),
        ("I got sober on 3/14/2025", "Jon got sober on 4/2/2025."),
    ])
    func anotherDateIsNotClose(_ words: String, _ told: String) async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell(words)
            _ = try await store.createNote(title: "Journal", body: told, at: askEpoch)
            _ = try await store.save(told, from: .typed(typed(told)))
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(question.alsoIn.isEmpty && question.similar.isEmpty)
        }
    }

    /// One main word with neither a date nor a number would name half the library, so only the exact words are found.
    @Test func oneMainWordAloneNamesOnlyTheExactWords() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("I am sober")
            let exact = try await store.createNote(title: "Journal", body: "Now I am sober.", at: askEpoch)
            _ = try await store.createNote(title: "Health", body: "Staying sober on Tuesday.", at: askEpoch)
            #expect(try await store.memoryPlaces(id: id).map(\.id) == [exact])
        }
    }

    /// After Forget with every box ticked, each text left that still tells it was named in the question first.
    @Test(arguments: ["I got sober on Tuesday", "I got sober on March 14 2025"])
    func nothingThatTellsItIsLeftUnnamed(words: String) async throws {
        try await withAskStore { store, _ in
            let spoken = try await store.insertDictation(
                rawText: "Remember that \(words)", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            let id = try await store.tell(words, dictation: spoken)
            let told = words.replacing("I got", with: "Cameron is")
            let now = try await store.createNote(title: "Now", body: told, at: askEpoch)
            let past = try await store.createNote(title: "Past", body: words, at: askEpoch)
            let close = try await store.createNote(title: "Close", body: told, at: askEpoch)
            for note in [past, close] {
                try await store.commitNote(
                    id: note, title: note == past ? "Past" : "Close", body: "Docks", author: .owner,
                    at: askEpoch.addingTimeInterval(60))
            }
            let call = try await store.call(told)
            let question = try await store.memoryForgetQuestion(id: id)
            #expect(Set(question.alsoIn.filter { !$0.isEarlier }.map(\.id)) == [now, call])
            #expect(question.alsoIn.filter { $0.earlier?.form == .own }.map(\.id) == [past])
            #expect(question.alsoIn.filter { $0.earlier?.form == .near }.map(\.id) == [close])
            #expect(question.dictationIDs == [spoken])

            try await store.forgetMemory(question, choices: Set(MemoryForgetChoice.allCases))
            func holds(_ sql: String) async throws -> [String] {
                try await store.withDatabase { db in
                    try Row.fetchAll(db, sql: sql).filter { ($0["said"] as String).contains("sober") }.map { $0["id"] }
                }
            }
            #expect(try await holds("SELECT id, body AS said FROM note") == [now])
            #expect(try await holds("SELECT meeting_id AS id, text AS said FROM transcript_segment") == [call])
            #expect(try await holds("SELECT id, raw_text AS said FROM dictation").isEmpty)
            #expect(try await holds("SELECT id, text AS said FROM ask_version").isEmpty)
            #expect(try await holds("SELECT id, words AS said FROM memory").isEmpty)
            var kept: [String] = []
            for note in [past, close] {
                for version in try await store.noteVersions(id: note) {
                    let text = try await store.noteVersionText(versionID: version.versionID) ?? ""
                    if text.contains("sober") { kept.append(note) }
                }
            }
            #expect(kept == [close], "text that only comes close is named, and Forget never removes it")
        }
    }

    /// Replace is offered for the same fact with its date told in another way, or with another date. A date alone does not
    /// make two facts the same.
    @Test(arguments: [
        ("I have been sober since March 2025", "I got sober in March 2025", true),
        ("I got sober on March 14 2025", "I got sober in March 2025", true),
        ("Cameron starts therapy on March 14 2025", "The first therapy session is on March 14 2025", true),
        ("I was diagnosed on Tuesday", "I was diagnosed on March 14 2025", true),
        ("Payday is Thursday", "Payday is Friday", true),
        ("My scan is on Tuesday", "Dinner is on Tuesday", false),
        ("My scan is on March 14 2025", "Dinner is on March 14 2025", false),
        ("My scan is on Tue at 10am", "Dinner is on Tue at 10am", false),
        ("My scan is on Sept 14", "Dinner is on Sept 14", false),
        ("My scan is on 12/20", "Dinner is on 12/20", false),
        ("My scan is on 12/20/2026", "Dinner is on 12/20/2026", false),
        ("My scan is at Easter", "Dinner is at Easter", true),
        ("My scan is in two weeks", "Dinner is in two weeks", true),
        ("I've been sober since March 2025", "I got sober in March 2025", true),
        ("I've been sober since March 2025", "I've been married since March 2025", false),
        ("My brother is allergic", "My nickname is \"Al\"", false),
    ])
    func replaceIsOfferedForTheSameFact(_ old: String, _ new: String, _ isClose: Bool) async throws {
        try await withAskStore { store, _ in
            let first = try await store.tell(old)
            let second = try await store.tell(new, at: askEpoch.addingTimeInterval(60))
            #expect(try await store.closestMemory(to: second)?.memoryID == (isClose ? first : nil))
        }
    }

    /// Of two close memories the one that shares its date too is offered, whichever was told first.
    @Test(arguments: [
        ["I was diagnosed on Tuesday", "I was diagnosed on Friday"],
        ["I was diagnosed on Friday", "I was diagnosed on Tuesday"],
    ])
    func theClosestMemorySharesTheDate(_ told: [String]) async throws {
        try await withAskStore { store, _ in
            for (place, words) in told.enumerated() {
                try await store.tell(words, at: askEpoch.addingTimeInterval(Double(place) * 60))
            }
            let new = try await store.tell("On Tuesday I got diagnosed", at: askEpoch.addingTimeInterval(180))
            #expect(try await store.closestMemory(to: new)?.words == "I was diagnosed on Tuesday")
        }
    }
}
