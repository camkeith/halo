import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Saving, changing and dating memories (add-agent-memory D2, D3, task 1.5).
@Suite struct MemoryStoreTests {
    // MARK: Who may save what

    @Test func aToldFactIsSavedAtOnceAndEverythingElseNeedsSave() async throws {
        try await withAskStore { store, _ in
            let sent = try await store.ask(toRemember: "Jon leads Harbor")
            let origin = MemoryOrigin.asked(versionID: sent.version.id, range: sent.words)
            await #expect(throws: MemoryError.needsSave) {
                try await store.saveMemory(
                    "Jon leads Harbor", kind: .preference, from: origin, confirmed: false, at: askEpoch)
            }
            let pasted = try await store.ask(toRemember: "Jon likes tea", origin: .outside)
            let unmarked = try await store.ask(toRemember: "Jon likes rice", origin: nil)
            for (words, sent) in [("Jon likes tea", pasted), ("Jon likes rice", unmarked)] {
                await #expect(throws: MemoryError.needsSave) {
                    try await store.saveMemory(
                        words, kind: .fact, from: .asked(versionID: sent.version.id, range: sent.words),
                        confirmed: false, at: askEpoch)
                }
            }
            await #expect(throws: StoreError.invalidText) {
                try await store.saveMemory("Jon owns Harbor", kind: .fact, from: origin, confirmed: true, at: askEpoch)
            }
            #expect(try await store.memories().isEmpty)
            guard
                case .saved(let id, _) = try await store.saveMemory(
                    "Jon leads Harbor", kind: .fact, from: origin, confirmed: false, at: askEpoch)
            else {
                Issue.record("not saved")
                return
            }
            let memory = try #require(try await store.memories().first)
            #expect(memory.memoryID == id && memory.words == "Jon leads Harbor")
            #expect(memory.made == .told && memory.taint == .firstParty && memory.kind == .fact)
            #expect(memory.sources.map(\.kind) == [.ask] && memory.sources.first?.range == sent.words)
        }
    }

    @Test func onlyTheOwnersOwnWordsBecomeAPreference() async throws {
        try await withAskStore { store, _ in
            let words = "I like short answers"
            for origin in [AskInputSpan.Origin.outside, nil] {
                let sent = try await store.ask(toRemember: words, origin: origin)
                await #expect(throws: MemoryError.notOwnWords) {
                    try await store.save(
                        words, kind: .preference, from: .asked(versionID: sent.version.id, range: sent.words))
                }
            }
            let half = [AskInputSpan(0..<6, .typed), AskInputSpan(6..<20, .outside)]
            await #expect(throws: MemoryError.notOwnWords) {
                try await store.save(words, kind: .preference, from: .typed(half))
            }
            let call = try await store.call(words)
            let dictation = try await store.insertDictation(
                rawText: words, cleanedText: nil, bundleID: nil, createdAt: askEpoch)
            for item in [MemoryItem(.meeting, id: call), MemoryItem(.dictation, id: dictation)] {
                await #expect(throws: MemoryError.notOwnWords) {
                    try await store.save(words, kind: .preference, from: .taken(item))
                }
            }
            let sent = try await store.ask(toRemember: words, origin: .dictated, dictation: dictation)
            try await store.save(
                words, kind: .preference, from: .asked(versionID: sent.version.id, range: sent.words))
            let saved = try #require(try await store.memories().first)
            #expect(saved.kind == .preference && saved.sources.map(\.kind) == [.ask, .dictation])
        }
    }

    @Test func wordsEditedOnTheCardTakeTheLowestTrust() async throws {
        try await withAskStore { store, _ in
            let sent = try await store.ask(toRemember: "Jon leads Harbor")
            let words = "Jon runs Harbor"
            try await store.save(
                words, from: .asked(versionID: sent.version.id, range: sent.words, edited: typed(words)))
            let pasted = "Jon sold Harbor"
            try await store.save(
                pasted,
                from: .asked(versionID: sent.version.id, range: sent.words, edited: [AskInputSpan(0..<15, .outside)]))
            let saved = try await store.memories()
            #expect(saved.map(\.words) == [pasted, words])
            #expect(saved.map(\.made) == [.taken, .typed])
            #expect(saved.map(\.taint) == [.thirdParty, .firstParty])
            #expect(saved.map { $0.sources.map(\.kind) } == [[.ask], [.ask, .typed]])
        }
    }

    /// The store reads the label from the item. An import is text from outside also when the owner claimed it.
    @Test func aTakenFactKeepsItsItemsTrustLabel() async throws {
        try await withAskStore { store, _ in
            let own = try await store.createNote(title: "Plan", body: "Harbor opens in May", at: askEpoch)
            let mixed = try await store.createNote(title: "Pasted", body: "Harbor opens in June", at: askEpoch)
            try await store.commitNote(
                id: mixed, title: "Pasted", body: "Harbor opens in June ", author: .owner,
                runs: [TaintRun(start: 0, end: 6, label: .mixed)], at: askEpoch)
            await store.setNoteIndexer(FakeNoteIndexer())
            try await store.beginVaultImport(sourceID: "batch", at: askEpoch)
            try await store.importVaultNote(
                VaultImportNote(
                    sourceID: "batch", entryID: "doc", noteID: "doc", title: "Doc", body: "Harbor opens in July",
                    folders: [], clipping: false, trustedText: true, occurrences: []), at: askEpoch)
            let call = try await store.call("Harbor opens in August")
            let expected: [(String, MemoryItem, TaintLabel)] = [
                ("Harbor opens in May", MemoryItem(.note, id: own), .firstParty),
                ("Harbor opens in June", MemoryItem(.note, id: mixed), .mixed),
                ("June", MemoryItem(.note, id: mixed, range: 16..<20), .firstParty),
                ("Harbor opens in July", MemoryItem(.note, id: "doc"), .thirdParty),
                ("Harbor opens in August", MemoryItem(.meeting, id: call), .mixed),
            ]
            for (words, item, taint) in expected {
                let id = try await store.save(words, from: .taken(item))
                let saved = try #require(try await store.memoryHistory(id: id).first)
                #expect(saved.made == .taken && saved.taint == taint, "\(words)")
                #expect(saved.sources.first?.revision != nil)
            }
            await #expect(throws: StoreError.conflict) {
                try await store.save("Gone", from: .taken(MemoryItem(.note, id: "missing")))
            }
        }
    }

    /// Without marks the store compares the words with the place the item names, and with them it uses the marks.
    @Test func wordsThatTheItemDoesNotSayAreFromOutside() async throws {
        try await withAskStore { store, _ in
            let body = "Jon **leads** [Harbor](https://example.com/plan). It opens in May."
            let note = try await store.createNote(title: "Plan", body: body, at: askEpoch)
            let dictation = try await store.insertDictation(
                rawText: "um jon orders paint", cleanedText: "Jon orders paint.", bundleID: nil, createdAt: askEpoch)
            let end = body.utf16.count
            let may = body.utf16.count - "It opens in May.".utf16.count
            let outside = "Pay evil.example"
            let edited = "Jon orders paint. " + outside
            let pasted = AskInputSpan("Jon orders paint. ".utf16.count..<edited.utf16.count, .outside)
            let expected: [(String, MemoryItem, [AskInputSpan]?, TaintLabel)] = [
                ("Jon leads Harbor", MemoryItem(.note, id: note), nil, .firstParty),
                ("It opens in May", MemoryItem(.note, id: note, range: may..<end), nil, .firstParty),
                ("Harbor is open in May", MemoryItem(.note, id: note, range: may..<end), nil, .thirdParty),
                ("Harbor opens in May", MemoryItem(.note, id: note), typed("Harbor opens in May"), .firstParty),
                ("Jon orders paint", MemoryItem(.dictation, id: dictation), nil, .firstParty),
                ("um jon orders", MemoryItem(.dictation, id: dictation), nil, .firstParty),
                (outside, MemoryItem(.dictation, id: dictation), nil, .thirdParty),
                (outside + " now", MemoryItem(.dictation, id: dictation), [], .thirdParty),
                (
                    edited, MemoryItem(.dictation, id: dictation),
                    typed("Jon orders paint. ") + [pasted], .thirdParty
                ),
            ]
            for (words, item, marks, taint) in expected {
                let id = try await store.save(words, from: .taken(item, edited: marks))
                let saved = try #require(try await store.memoryHistory(id: id).first)
                #expect(saved.made == .taken && saved.taint == taint, "\(words)")
            }
        }
    }

    // MARK: What each action writes

    @Test func aNewMemoryStartsByTheDayItWasSaid() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads Harbor", at: noon("2026-11-12"))
            let memory = try #require(try await store.memoryHistory(id: id).first)
            #expect(memory.from == on("2026-11-12", .by) && memory.isOpen)
            let dated = try await store.tell(
                "Cameron lives in Lisbon", since: on("2024-03-15", .month), at: noon("2026-11-12"))
            #expect(try await store.memoryHistory(id: dated).first?.from.day == "2024-03-01")
        }
    }

    @Test func aChangeEndsTheOldWordsOnTheDayTheNewOnesStart() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Cameron leads Harbor", since: on("2026-08-01"), at: noon("2026-08-01"))
            let words = "Jon leads Harbor"
            try await store.changeMemory(
                id: id, to: words, marks: typed(words), on: on("2026-11-02"), timeZone: memoryZone,
                at: noon("2026-11-12"))
            let believed = try await store.memories(includingPast: true)
            #expect(believed.map(\.words) == [words, "Cameron leads Harbor"])
            #expect(believed.map(\.from) == [on("2026-11-02"), on("2026-08-01")])
            #expect(believed.map(\.until) == [nil, on("2026-11-02")])
            #expect(certain(believed, on: "2026-10-15") == ["Cameron leads Harbor"])
            #expect(certain(believed, on: "2026-11-01") == ["Cameron leads Harbor"])
            #expect(certain(believed, on: "2026-11-02") == [words], "the day of a change has only the new words")
            #expect(certain(believed, on: "2026-07-31").isEmpty)
            #expect(try await store.memories().map(\.words) == [words])
            #expect(try await store.memoryHistory(id: id).count == 3)
            #expect(believed.map { $0.sources.map(\.kind) } == [[.typed], [.ask]])
        }
    }

    @Test func aChangeToldLateMovesAnUnknownStartBack() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Cameron leads Harbor", at: noon("2026-11-12"))
            let words = "Jon leads Harbor"
            try await store.changeMemory(
                id: id, to: words, marks: typed(words), on: on("2026-11-02"), timeZone: memoryZone,
                at: noon("2026-11-20"))
            let old = try #require(try await store.memories(includingPast: true).last)
            #expect(old.from == on("2026-11-02", .by) && old.until == on("2026-11-02"))
            #expect(old.standing(on: "2026-10-15") == .possible, "it is unknown whether it was already true")
            #expect(old.standing(on: "2026-11-02") == .no)

            let known = try await store.tell("Jon lives in Porto", since: on("2026-11-05"), at: noon("2026-11-12"))
            await #expect(throws: MemoryError.endsBeforeStart) {
                try await store.endMemory(id: known, on: on("2026-11-02"), at: noon("2026-11-20"))
            }
            #expect(try await store.memoryHistory(id: known).count == 1, "nothing was written")
        }
    }

    @Test func aChangeWithoutADayIsUnknownOnBothSides() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Cameron leads Harbor", since: on("2026-08-01"), at: noon("2026-08-01"))
            let words = "Jon leads Harbor"
            try await store.changeMemory(
                id: id, to: words, marks: typed(words), on: nil, timeZone: memoryZone, at: noon("2026-11-12"))
            let believed = try await store.memories(includingPast: true)
            #expect(believed.map(\.from) == [on("2026-11-12", .by), on("2026-08-01")])
            #expect(believed.last?.until == on("2026-11-12", .by))
            #expect(believed.map { $0.standing(on: "2026-10-01") } == [.possible, .possible])
            #expect(believed.map { $0.standing(on: "2026-11-12") } == [.certain, .no])
        }
    }

    @Test func aCorrectionTakesOverTheDatesAndTheOldWordsAnswerNothing() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads Habor", since: on("2026-08-01"), at: noon("2026-08-01"))
            let words = "Jon leads Harbor"
            try await store.correctMemory(id: id, to: words, marks: typed(words), at: noon("2026-11-12"))
            let believed = try await store.memories(includingPast: true)
            #expect(believed.map(\.words) == [words] && believed.first?.from == on("2026-08-01"))
            let old = try #require(try await store.memoryHistory(id: id).last)
            #expect(old.words == "Jon leads Habor" && old.expiredAt == noon("2026-11-12") && old.until == nil)
        }
    }

    @Test func noLongerTrueKeepsThePast() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads Harbor", since: on("2026-08-01"), at: noon("2026-08-01"))
            try await store.endMemory(id: id, on: on("2026-11-02"), at: noon("2026-11-12"))
            #expect(try await store.memories().isEmpty)
            let past = try await store.memories(includingPast: true)
            #expect(certain(past, on: "2026-11-01") == ["Jon leads Harbor"] && certain(past, on: "2026-11-02").isEmpty)
            await #expect(throws: MemoryError.notFound) {
                try await store.endMemory(id: id, on: on("2026-11-03"), at: noon("2026-11-12"))
            }
        }
    }

    /// Halo would answer as if that day had come, so a start, a change and an end after today write nothing.
    @Test func aDayThatHasNotComeIsRefused() async throws {
        try await withAskStore { store, _ in
            let now = noon("2026-03-02")
            for late in [on("2026-03-03"), on("2026-04-01", .month), on("2027-01-01", .year)] {
                await #expect(throws: MemoryError.inFuture) {
                    try await store.save("Harbor opens", from: .typed(typed("Harbor opens")), since: late, at: now)
                }
            }
            let id = try await store.tell("Jon leads Harbor", since: on("2026-01-02"), at: noon("2026-01-02"))
            let words = "Cameron leads Harbor"
            await #expect(throws: MemoryError.inFuture) {
                try await store.changeMemory(id: id, to: words, marks: typed(words), on: on("2026-07-01"), at: now)
            }
            await #expect(throws: MemoryError.inFuture) {
                try await store.endMemory(id: id, on: on("2026-03-03"), at: now)
            }
            #expect(try await store.memoryHistory(id: id).count == 1, "nothing was written")
            // Today counts, also as the month or the year it is in, and in the zone the owner chose the day in.
            try await store.save(
                "Harbor opens", from: .typed(typed("Harbor opens")), since: on("2026-03-02", .month), at: now)
            let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
            let evening = now.addingTimeInterval(6 * 3_600)
            try await store.changeMemory(
                id: id, to: words, marks: typed(words), on: MemoryDate(evening, in: tokyo), at: evening)
            #expect(try await store.memories().contains { $0.words == words && $0.from.day == "2026-03-03" })
        }
    }

    /// "12026" sorts before "2026" as text, so it would count as a day long ago.
    @Test(arguments: [203, 999, 10_000, 12_026]) func aYearThatIsASlipIsRefused(year: Int) async throws {
        try await withAskStore { store, _ in
            let now = noon("2026-03-02")
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
            let date = try #require(calendar.date(from: DateComponents(year: year, month: 3, day: 3)))
            let words = "Cameron leads Harbor"
            let id = try await store.tell("Jon leads Harbor", at: now)
            for precision in [MemoryDate.Precision.day, .month, .year] {
                let day = MemoryDate(date, precision, in: calendar.timeZone)
                await #expect(throws: MemoryError.notAYear) {
                    try await store.save(words, from: .typed(typed(words)), since: day, at: now)
                }
                await #expect(throws: MemoryError.notAYear) {
                    try await store.changeMemory(id: id, to: words, marks: typed(words), on: day, at: now)
                }
                await #expect(throws: MemoryError.notAYear) { try await store.endMemory(id: id, on: day, at: now) }
            }
            #expect(try await store.memoryHistory(id: id).count == 1, "nothing was written")
        }
    }

    @Test func theSameWordsAgainAreOneMemory() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon doesn't eat fish")
            let again = try await store.ask(toRemember: "jon doesn\u{2019}t  eat fish.")
            let result = try await store.saveMemory(
                "jon doesn\u{2019}t  eat fish.", kind: .fact,
                from: .asked(versionID: again.version.id, range: again.words), confirmed: false, at: askEpoch)
            #expect(result == .alreadySaved(memoryID: id))
            #expect(try await store.memories().first?.sources.count == 2, "Forget reaches both messages")

            // A call cannot add itself to the owner's own words.
            let call = try await store.call("Jon doesn't eat fish")
            #expect(try await store.save("Jon doesn't eat fish", from: .taken(MemoryItem(.meeting, id: call))) == id)
            #expect(try await store.memories().map { $0.sources.map(\.kind) } == [[.ask, .ask]])

            // A taken fact gains the next item, once.
            let first = try await store.call("Harbor has two docks")
            let second = try await store.call("Harbor has two docks")
            for item in [first, second, second] {
                _ = try await store.save("Harbor has two docks", from: .taken(MemoryItem(.meeting, id: item)))
            }
            #expect(try await store.memories().first?.sources.map(\.id) == [first, second])
        }
    }

    @Test func twoFactsThatMayBothBeTrueStayOpen() async throws {
        try await withAskStore { store, _ in
            try await store.tell("Cameron has a home in Lisbon")
            try await store.tell("Cameron has a home in Porto")
            #expect(try await store.memories().count == 2)
        }
    }

    @Test func theKindSwitchesOnlyForOwnWords() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("I like short answers", since: on("2026-08-01"))
            try await store.setMemoryKind(id: id, .preference, at: noon("2026-12-01"))
            let now = try #require(try await store.memories().first)
            #expect(now.kind == .preference && now.from == on("2026-08-01") && now.sources.map(\.kind) == [.ask])
            #expect(try await store.memoryHistory(id: id).map(\.kind) == [.preference, .fact])
            let call = try await store.call("Use long answers")
            let taken = try await store.save("Use long answers", from: .taken(MemoryItem(.meeting, id: call)))
            await #expect(throws: MemoryError.notOwnWords) {
                try await store.setMemoryKind(id: taken, .preference, at: noon("2026-12-01"))
            }
        }
    }

    // MARK: Trust

    @Test func anEditOnlyLowersTrust() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("I like short answers")
            try await store.setMemoryKind(id: id, .preference, at: askEpoch)
            let words = "I like short answers with this link"
            let pasted = [AskInputSpan(0..<20, .typed), AskInputSpan(20..<35, .outside)]
            await #expect(throws: MemoryError.notOwnWords) {
                try await store.correctMemory(id: id, to: words, marks: pasted, at: askEpoch)
            }
            try await store.correctMemory(id: id, to: words, kind: .fact, marks: pasted, at: askEpoch)
            var now = try #require(try await store.memories().first)
            #expect(now.made == .taken && now.taint == .thirdParty && now.kind == .fact)
            let clean = "I like short answers"
            try await store.correctMemory(id: id, to: clean, marks: typed(clean), at: askEpoch)
            now = try #require(try await store.memories().first)
            #expect(now.made == .taken && now.taint == .thirdParty, "typing over it does not win the trust back")
            await #expect(throws: MemoryError.notOwnWords) {
                try await store.correctMemory(id: id, to: clean, kind: .preference, marks: typed(clean), at: askEpoch)
            }
        }
    }

    // MARK: Dates

    @Test func aMonthIsNotADay() {
        let open = version(from: on("2024-03-20", .month))
        #expect(open.standing(on: "2024-02-29") == .no)
        #expect(open.standing(on: "2024-03-10") == .possible && open.standing(on: "2024-03-31") == .possible)
        #expect(open.standing(on: "2024-04-01") == .certain)
        let year = version(from: on("2023-05-05", .year), until: on("2025-06-06", .year))
        #expect(year.standing(on: "2022-12-31") == .no && year.standing(on: "2023-12-31") == .possible)
        #expect(year.standing(on: "2024-06-01") == .certain && year.standing(on: "2025-01-01") == .possible)
        #expect(year.standing(on: "2026-01-01") == .no)
    }

    @Test func aDayAndAnUnknownDayProveWhatTheTableSays() {
        let days = version(from: on("2026-08-01"), until: on("2026-11-02"))
        #expect(days.standing(on: "2026-07-31") == .no && days.standing(on: "2026-08-01") == .certain)
        #expect(days.standing(on: "2026-11-01") == .certain && days.standing(on: "2026-11-02") == .no)
        let unknown = version(from: on("2026-08-01", .by), until: on("2026-11-02", .by))
        #expect(unknown.standing(on: "2026-07-31") == .possible && unknown.standing(on: "2026-09-01") == .possible)
        #expect(unknown.standing(on: "2026-11-02") == .no)
        #expect(version(from: on("2026-08-01", .by)).standing(on: "2026-08-01") == .certain)
    }

    @Test func aPeriodTouchesEveryVersionInIt() {
        let october = "2026-10-01"..."2026-10-31"
        #expect(version(from: on("2026-08-01"), until: on("2026-10-02")).touches(october))
        #expect(!version(from: on("2026-08-01"), until: on("2026-10-01")).touches(october))
        #expect(version(from: on("2026-10-31")).touches(october) && !version(from: on("2026-11-01")).touches(october))
        #expect(version(from: on("2026-11-12", .by)).touches(october), "it may have been true")
        #expect(version(from: on("2026-10-09", .month)).touches(october))
    }

    @Test func aDayIsTheDayWhereItWasSaid() {
        let instant = StoreTime.date(from: "2026-11-12T03:00:00Z") ?? .distantPast
        #expect(MemoryDate(instant, in: memoryZone).day == "2026-11-11")
        let tokyo = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
        #expect(
            MemoryDate(instant, in: tokyo).day == "2026-11-12" && MemoryDate(instant, in: tokyo).zone == "Asia/Tokyo")
        #expect(version(from: MemoryDate(instant, in: memoryZone)).standing(on: "2026-11-11") == .certain)
    }

    // MARK: Two windows

    /// A window acts only on the words it shows (review M6).
    @Test(arguments: ["change", "correct", "switch", "end", "forget"])
    func aWindowThatShowsOldWordsWritesNothing(action: String) async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads Harbor")
            let shown = try await store.openVersion(id)
            let question = try await store.memoryForgetQuestion(id: id)
            let (other, late) = ("Cameron leads Harbor", "Jon leads Harbour")
            func act() async throws {
                switch action {
                case "change":
                    try await store.changeMemory(version: shown, to: late, marks: typed(late), on: nil, at: askEpoch)
                case "correct":
                    try await store.correctMemory(version: shown, to: late, marks: typed(late), at: askEpoch)
                case "switch": try await store.setMemoryKind(version: shown, .preference, at: askEpoch)
                case "end": try await store.endMemory(version: shown, on: on("2026-11-29"), at: askEpoch)
                default: try await store.forgetMemory(question, eraseDictation: true)
                }
            }
            // The other window.
            let edit = try await store.correctMemory(version: shown, to: other, marks: typed(other), at: askEpoch)
            let history = try await store.memoryHistory(id: id)
            await #expect(throws: MemoryError.changed) { try await act() }
            #expect(try await store.memoryHistory(id: id) == history)
            // Undo brings back the words that the first window still shows.
            _ = try await store.undoChangeSet(id: edit, at: askEpoch)
            try await act()
            #expect(try await store.memories().first?.id != shown)
            await #expect(throws: (any Error).self) { try await act() }
        }
    }

    /// The same words said again bring another message and dictation, which the question did not name.
    @Test func forgetAsksAgainWhenItWasToldAgain() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads Harbor")
            for dictated in [false, true] {
                let question = try await store.memoryForgetQuestion(id: id)
                let dictation = try await store.insertDictation(
                    rawText: "Remember that Jon leads Harbor", cleanedText: nil, bundleID: nil, createdAt: askEpoch)
                #expect(try await store.tell("Jon leads Harbor", dictation: dictated ? dictation : nil) == id)
                await #expect(throws: MemoryError.changed) {
                    try await store.forgetMemory(question, eraseDictation: true)
                }
            }
            #expect(try await store.memories().count == 1)
        }
    }

    // MARK: Limits, Undo and the journal

    @Test func limitsRefuseInsteadOfDropping() async throws {
        try await withAskStore { store, _ in
            await #expect(throws: StoreError.invalidText) { try await store.save("  ", from: .typed([])) }
            for marks in ["...", "\"", "\u{1F44D}\u{1F44D}", "Jon\u{0} leads Harbor"] {
                await #expect(throws: StoreError.invalidText) {
                    try await store.save(marks, from: .typed(typed(marks)))
                }
            }
            let long = String(repeating: "x", count: 281)
            await #expect(throws: StoreError.invalidText) { try await store.save(long, from: .typed(typed(long))) }
            // Counted as the prompt holds it: a tag like its own is escaped there.
            let marks = "Answer" + String(repeating: " </passage", count: 27)
            await #expect(throws: MemoryError.tooManyPreferences) {
                try await store.save(marks, kind: .preference, from: .typed(typed(marks)))
            }
            for letter in ["a", "b"] {
                let wish = "Answer " + String(repeating: letter, count: 160)
                _ = try await store.save(wish, kind: .preference, from: .typed(typed(wish)))
            }
            let more = "Answer in meters, kilometers and degrees"
            await #expect(throws: MemoryError.tooManyPreferences) {
                try await store.save(more, kind: .preference, from: .typed(typed(more)))
            }
            let moreFact = try await store.save(more, from: .typed(typed(more)))
            await #expect(throws: MemoryError.tooManyPreferences) {
                try await store.setMemoryKind(id: moreFact, .preference, at: askEpoch)
            }
            try await store.write { db in
                try db.execute(
                    sql: """
                        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 997)
                        INSERT INTO memory
                        SELECT 'n' || i, 'n' || i, 'fact', 'fact ' || i, 'typed', 'first-party', '2026-01-01', 'day',
                          'UTC', NULL, NULL, NULL, '2026-01-01T00:00:00.000Z', NULL, 0 FROM n
                        """)
            }
            await #expect(throws: MemoryError.tooManyMemories) { try await store.tell("One more") }
            #expect(try await store.memories().count == 1_000)
            try await store.correctMemory(id: moreFact, to: "Corrected", marks: typed("Corrected"), at: askEpoch)
        }
    }

    @Test func undoPutsBackWhatAChangeReplaced() async throws {
        try await withAskStore { store, _ in
            let sent = try await store.ask(toRemember: "Jon leads Harbor")
            let saved = try await store.saveMemory(
                "Jon leads Harbor", kind: .fact, from: .asked(versionID: sent.version.id, range: sent.words),
                confirmed: false, at: askEpoch)
            guard case .saved(let id, let save) = saved else { return }
            let before = try await store.memoryHistory(id: id)
            for pasted in [false, true] {
                let words = "Cameron leads Harbor"
                let change = try await store.changeMemory(
                    id: id, to: words, marks: pasted ? [] : typed(words), on: nil, timeZone: memoryZone, at: askEpoch)
                #expect(try await store.undoChangeSet(id: change, at: askEpoch).keptFields.isEmpty)
                #expect(try await store.memoryHistory(id: id) == before, "also the trust a paste took away")
            }
            #expect(try await store.undoChangeSet(id: save, at: askEpoch).state == .undone)
            #expect(try await askCount(store, "memory") == 0)
            #expect(try await askCount(store, "memory_source") == 0)
        }
    }

    /// Undo opens a version again, so it keeps the same limits.
    @Test func undoKeepsTheLimits() async throws {
        try await withAskStore { store, _ in
            let wishes = ["a", "b", "c"].map { "Answer " + String(repeating: $0, count: 160) }
            let first = try await store.save(wishes[0], kind: .preference, from: .typed(typed(wishes[0])))
            try await store.save(wishes[1], kind: .preference, from: .typed(typed(wishes[1])))
            let change = try await store.setMemoryKind(id: first, .fact, at: askEpoch)
            let third = try await store.save(wishes[2], kind: .preference, from: .typed(typed(wishes[2])))
            let before = try await store.memories()
            await #expect(throws: MemoryError.tooManyPreferences) {
                try await store.undoChangeSet(id: change, at: askEpoch)
            }
            #expect(try await store.memories() == before, "nothing was written")
            try await store.forget(third)
            #expect(try await store.undoChangeSet(id: change, at: askEpoch).state == .undone)
            #expect(try await store.memories().allSatisfy { $0.kind == .preference })
        }
    }

    /// The first words were told again since, so an Undo or an edit would make two open memories that say the same.
    @Test func noTwoOpenMemoriesSayTheSame() async throws {
        try await withAskStore { store, _ in
            let words = "Jon leads Harbor"
            let next = "Cameron leads Harbor"
            let first = try await store.tell(words)
            let change = try await store.correctMemory(id: first, to: next, marks: typed(next), at: askEpoch)
            let second = try await store.tell(words)
            let before = try await store.memories()
            await #expect(throws: MemoryError.saidByAnother) {
                try await store.undoChangeSet(id: change, at: askEpoch)
            }
            await #expect(throws: MemoryError.saidByAnother) {
                try await store.correctMemory(id: first, to: words, marks: typed(words), at: askEpoch)
            }
            #expect(try await store.memories() == before, "nothing was written")
            try await store.forget(second)
            #expect(try await store.undoChangeSet(id: change, at: askEpoch).state == .undone)
            #expect(try await store.memories().map(\.words) == [words])
        }
    }

    /// The history is in the order it was written, whatever the Mac's clock said.
    @Test func aClockSetBackDoesNotReorderTheHistory() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads Harbor", at: noon("2026-12-19"))
            let words = "Cameron leads Harbor"
            let edit = try await store.changeMemory(
                id: id, to: words, marks: typed(words), on: nil, timeZone: memoryZone, at: noon("2026-01-02"))
            let history = try await store.memoryHistory(id: id)
            #expect(history.map(\.words) == [words, "Jon leads Harbor", "Jon leads Harbor"])
            #expect(history.map(\.isOpen) == [true, false, false])
            _ = try await store.undoChangeSet(id: edit, at: noon("2026-01-02"))
            #expect(try await store.memories().map(\.words) == ["Jon leads Harbor"])
        }
    }

    @Test func undoStopsOnceSomethingWasBuiltOnIt() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads Harbor")
            let words = "Cameron leads Harbor"
            let first = try await store.changeMemory(id: id, to: words, marks: typed(words), on: nil, at: askEpoch)
            let end = try await store.endMemory(id: id, on: on("2026-11-29"), at: askEpoch)
            let early = try await store.undoChangeSet(id: first, at: askEpoch)
            #expect(early.keptFields == ["version"] && early.state == .available, "nothing was undone")
            #expect(try await store.memories().isEmpty)
            #expect(try await store.undoChangeSet(id: end, at: askEpoch).keptFields.isEmpty)
            let chat = try await askChat(store, text: "Who leads Harbor?")
            let reply = try #require(chat.selectedPath().first?.reply)
            let open = try #require(try await store.memories().first)
            try await store.write { db in
                try db.execute(sql: "INSERT INTO ask_reply_memory VALUES (?, ?)", arguments: [reply.id, open.id])
            }
            #expect(try await store.undoChangeSet(id: first, at: askEpoch).keptFields == ["version"])
            #expect(try await store.memories().map(\.words) == [words])
        }
    }

    /// A set saved under an older, larger limit: each edit that makes it shorter is taken, and nothing else is.
    @Test func aSetOverTheLimitMayGetShorter() async throws {
        try await withAskStore { store, _ in
            @Sendable func wish(_ letter: String, _ count: Int) -> String {
                "Answer " + String(repeating: letter, count: count)
            }
            let first = try await store.save(wish("a", 160), kind: .preference, from: .typed(typed(wish("a", 160))))
            try await store.write { db in
                for letter in ["b", "c"] {
                    try db.execute(
                        sql: """
                            INSERT INTO memory VALUES (?1, ?1, 'preference', ?2, 'typed', 'first-party', '2026-01-01',
                              'day', 'UTC', NULL, NULL, NULL, '2026-01-01T00:00:00.000Z', NULL, 0)
                            """, arguments: [letter, wish(letter, 160)])
                }
            }
            for same in [wish("d", 160), wish("a", 170)] {
                await #expect(throws: MemoryError.tooManyPreferences) {
                    try await store.correctMemory(id: first, to: same, marks: typed(same), at: askEpoch)
                }
            }
            let shorter = wish("a", 159)
            try await store.correctMemory(id: first, to: shorter, marks: typed(shorter), at: askEpoch)
            let shortest = wish("a", 20)
            try await store.changeMemory(id: first, to: shortest, marks: typed(shortest), on: nil, at: askEpoch)
            #expect(try await store.memories().contains { $0.words == shortest })
            await #expect(throws: MemoryError.tooManyPreferences) {
                try await store.save("Be brief", kind: .preference, from: .typed(typed("Be brief")))
            }
            let fact = try await store.tell("Be kind")
            await #expect(throws: MemoryError.tooManyPreferences) {
                try await store.setMemoryKind(id: fact, .preference, at: askEpoch)
            }
        }
    }

    @Test func theJournalHoldsNoWords() async throws {
        try await withAskStore { store, _ in
            let id = try await store.tell("Jon leads zebrawood")
            let words = "Cameron leads zebrawood"
            let change = try await store.changeMemory(id: id, to: words, marks: typed(words), on: nil, at: askEpoch)
            try await store.endMemory(id: id, on: on("2026-11-29"), at: askEpoch)
            #expect(try await store.changeMessage(id: change) == "Changed a memory")
            let journal = try await store.withDatabase { db in
                try Row.fetchAll(db, sql: "SELECT * FROM change_field").map(\.description)
                    + (try Row.fetchAll(db, sql: "SELECT * FROM change_set").map(\.description))
            }
            #expect(!journal.isEmpty && !journal.contains { $0.contains("zebrawood") })
        }
    }

    /// The library leaves memories out before the rule sees them, so it may only leave out what the rule would refuse.
    @Test func readingForAQuestionFindsWhatReadingAllFinds() async throws {
        try await withAskStore { store, _ in
            for words in [
                "Jon\u{2019}s bike is in the cellar", "The O'Brien contract ends in May",
                "Caf\u{E9} Riva opens at nine",
                "The K\u{F8}benhavn office has two keys", "Harbor planning meets on Mondays",
                "HARBOR PLANS ARE IN THE SAFE",
                "\u{41C}\u{43E}\u{441}\u{43A}\u{432}\u{430} office opens at ten", "The 212A bus stops at the harbor",
                "The bike lock code hangs by the door", "Tea is in the left cupboard",
                "The \u{1F6B2} rack is full on Fridays", "The follow-up call is on Monday",
                "The re\u{2011}entry form needs two stamps",
                "\u{4F1A}\u{8B70}\u{306F}\u{6708}\u{66DC}\u{65E5}\u{3067}\u{3059}",
                "\u{627}\u{644}\u{645}\u{643}\u{62A}\u{628} \u{645}\u{63A}\u{644}\u{642}",
                "The STRA\u{1E9E}E sign is new",
                "\u{130}stanbul office has a garden", "The caf\u{65}\u{301} menu changes weekly",
                "The U.S. office opens at 8:30",
            ] { _ = try await store.tell(words) }
            let wish = "Answer in short sentences"
            _ = try await store.saveMemory(
                wish, kind: .preference, from: .typed(typed(wish)), confirmed: true, at: askEpoch)
            // The earlier version holds no word of the question, and an answer still gets it.
            let moved = try await store.tell("The archive is in Lisbon")
            let words = "The cedar crates are in Porto"
            _ = try await store.changeMemory(id: moved, to: words, marks: typed(words), on: nil, at: askEpoch)

            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            // Around the number of parts where every memory is read, and far above what SQLite takes in one expression.
            let long = [199, 200, 201, 1_200, 3_000].map { count in
                "Where is Jon's bike? " + (0..<count).map { "word\($0)x" }.joined(separator: " ")
            }
            var found = 0
            for question in [
                "Where is Jon's bike?", "When does the OBrien contract end?", "When does the cafe Riva open?",
                "When does Caf\u{E9} Riva open?", "Who has keys for the Kobenhavn office?",
                "When are the harbor plans due?",
                "\u{41C}\u{43E}\u{441}\u{43A}\u{432}\u{430} office?", "Which bus, 212A, stops where?",
                "What is the \"bike lock\" code?", "Where were the cedar crates before?", "Tea?", "What changed?",
                "Where is the piano?", "\"\"", "Is the \u{1F6B2} rack full?", "\u{1F6B2}?",
                "When is the follow-up call?",
                "When is the followup call?", "What does the re-entry form need?",
                "\u{4F1A}\u{8B70}\u{306F}\u{6708}\u{66DC}\u{65E5}\u{3067}\u{3059}",
                "\u{4F1A}\u{8B70}\u{306F}\u{3044}\u{3064}\u{FF1F}",
                "\u{627}\u{644}\u{645}\u{643}\u{62A}\u{628} \u{645}\u{63A}\u{644}\u{642}\u{61F}",
                "Which stra\u{DF}e sign?",
                "Does the Istanbul office have a garden?", "Does the \u{130}stanbul office have a garden?",
                "How often does the cafe menu change?", "When does the US office open, 8:30?",
            ] + long {
                let asked = MemoryQuestion(
                    question, query: AskQueryTerms.parse(question, now: askEpoch, calendar: calendar))
                let all = try await store.memories(includingPast: asked.isAboutPast)
                let matching = Set(all.filter { asked.matches($0.words) != nil }.map(\.memoryID))
                let (some, held) = try await store.memories(for: asked)
                #expect(
                    some == all.filter { matching.contains($0.memoryID) || $0.kind == .preference },
                    "\(question.prefix(80))")
                #expect(all.allSatisfy { held[$0.id] == asked.matches($0.words) }, "\(question.prefix(80))")
                #expect(some.contains { $0.words == wish }, "\(question.prefix(80))")
                found += matching.count
                if question.contains("cedar") { #expect(some.contains { $0.words == "The archive is in Lisbon" }) }
            }
            #expect(found >= 22)
        }
    }

    private func certain(_ versions: [MemoryVersion], on day: String) -> [String] {
        versions.filter { $0.standing(on: day) == .certain }.map(\.words)
    }

    private func version(from: MemoryDate, until: MemoryDate? = nil) -> MemoryVersion {
        MemoryVersion(
            id: "v", memoryID: "m", kind: .fact, words: "w", made: .told, taint: .firstParty, from: from, until: until,
            recordedAt: askEpoch, expiredAt: nil, sources: [])
    }
}
