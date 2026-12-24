import AppKit
import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// "Teach Halo your words" end to end over a temporary library (add-word-calibration): a fake capture and speech
/// service, the real aligner, rules, dictionary and final-text pass. No microphone, model or service.
@Suite(.serialized) @MainActor struct WordCalibrationSessionTests {
    typealias S = WordCalibrationViewState
    typealias FakeCapture = OnboardingModelTests.FakeCapture

    /// The speech service: answers with what the test says the model heard, and records what it was asked.
    @MainActor final class FakeSpeech {
        var heard = ""
        var requests: [SpeechSessionRequest] = []
        var vocabularies: [BoostVocabularyRequest] = []
        var samples = 0
        var finished = 0
        var cancelled = 0
        var refuses = false
        /// Holds `finish` until the test lets it go.
        var hold = false
        var holdPrewarm = false
        var prewarms = 0
        /// The service's one dictation session, which a new `begin` replaces.
        var current: UUID?

        var transcriber: DictationTranscriber {
            DictationTranscriber(
                prewarm: { _, _ in
                    await MainActor.run { self.prewarms += 1 }
                    while await self.holdPrewarm { await Task.yield() }
                },
                begin: { request in
                    try await MainActor.run {
                        self.requests.append(request)
                        if self.refuses { throw SpeechServiceError.engineFailed(description: "refused") }
                        self.current = request.sessionID
                    }
                    return .ultra
                },
                append: { _, chunk in await MainActor.run { self.samples += chunk.count } },
                finish: { _ in
                    while await self.hold { await Task.yield() }
                    return await MainActor.run {
                        self.finished += 1
                        return Transcript(
                            text: self.heard, engine: .ultra, language: .en, mode: .batch, audioMilliseconds: 1_000,
                            decodeMilliseconds: 40)
                    }
                },
                cancel: { _ in await MainActor.run { self.cancelled += 1 } },
                setVocabulary: { request in await MainActor.run { self.vocabularies.append(request) } })
        }
    }

    @MainActor final class Rig {
        let library: TemporaryStore
        let capture = FakeCapture()
        let speech = FakeSpeech()
        let clock = TestClock()
        var glossary = AppGlossary.empty
        var block: S.Block?
        var hasInput = true
        var boostingMissing = false
        var language = DictationLanguage.en
        var log: [String] = []
        var completed = 0
        var closed = 0
        var failsSave = false
        /// Holds `undo` until the test lets it go.
        var holdUndo = false
        /// How many more undos work; nil for all.
        var undosLeft: Int?
        private(set) var store: PersonalizationStore!
        private(set) var session: WordCalibrationSession!
        private(set) var environment: WordCalibrationSession.Environment!

        static let common: Set<String> = [
            "pre", "please", "put", "on", "the", "list", "today", "and", "then", "free", "a", "cube", "cuttle",
        ]

        static func answers(_ words: Set<String>) -> CommonWords {
            SpellCheckerCommonWords(
                lookup: SpellLookup(languages: { ["en"] }, isCorrect: { word, _ in common.contains(word) })
            ).answers(for: words, language: .en)
        }

        init(word: String? = nil, dictionary: [String] = []) async throws {
            library = try await TemporaryStore()
            store = PersonalizationStore(
                backend: library.store,
                hooks: PersonalizationStore.Hooks(
                    publish: { [unowned self] published in
                        let words = published.glossary.entries.reduce(into: Set<String>()) {
                            $0.formUnion(SnapPass.lookupWords($1.canonical))
                        }
                        glossary = AppGlossary(glossary: published.glossary, termWords: Self.answers(words))
                    },
                    prepareBoosting: { _ in }, log: { [box] line in box.append(line) }))
            for word in dictionary { _ = try await store.teach(term: word, alias: nil) }
            environment = WordCalibrationSession.Environment(
                capture: { [unowned self] in hasInput ? capture : nil }, transcriber: speech.transcriber,
                block: { [unowned self] in block }, language: { [unowned self] in language },
                glossary: { [unowned self] in glossary }, commonWords: { words, _ in Self.answers(words) },
                removed: { [unowned self] in await store.removedSpellings(term: $0) },
                finalText: { [unowned self] transcript in
                    await DictationRetryCleanup.fields(
                        transcript, bundleID: nil, cleanup: nil,
                        vocabulary: RetryVocabulary(
                            glossary: glossary, commonWords: { words, _ in Self.answers(words) })
                    ).cleanedText ?? ""
                },
                save: { [unowned self] words, known in
                    if failsSave { throw StoreError.notOpen }
                    return try await store.teachWords(words, known: known)
                },
                undo: { [unowned self] id, words in
                    while holdUndo { await Task.yield() }
                    if let left = undosLeft {
                        guard left > 0 else { return false }
                        undosLeft = left - 1
                    }
                    return await store.undoTeachWords(id, words: words)
                },
                boostingMissing: { [unowned self] in boostingMissing },
                completed: { [unowned self] in completed += 1 }, close: { [unowned self] in closed += 1 },
                log: { [unowned self] in store.logTake($0, words: $1) }, clock: clock)
            session = WordCalibrationSession(word: word, environment: environment)
            capture.sample = 0.2
        }

        let box = LogBox()
        var lines: [String] { box.lines }

        var screen: S.Screen { session.state.screen }
        var read: S.Read? { if case .read(let read) = screen { read } else { nil } }
        var review: S.Review? { if case .review(let review) = screen { review } else { nil } }
        var outcome: S.Outcome? { if case .outcome(let outcome) = screen { outcome } else { nil } }

        /// Types the words and continues.
        func enter(_ words: String...) {
            for (index, word) in words.enumerated() { session.actions.setField(index, word) }
            session.actions.begin()
        }

        /// Reads the sentence on screen aloud; the model hears `forms` where the person's words stand.
        func say(_ forms: String...) async {
            guard let read else { return }
            var forms = forms
            speech.heard = read.pieces.map { $0.isWord && !forms.isEmpty ? forms.removeFirst() : $0.text }.joined()
            await take()
        }

        /// One take with whatever `speech.heard` holds.
        func take() async {
            let before = session.state
            session.actions.toggleTake()
            _ = await eventually { self.speech.samples >= 16_000 }
            speech.samples = 0
            session.actions.toggleTake()
            _ = await eventually { self.session.state != before && !self.isBusy }
        }

        var isBusy: Bool { read?.stage == .writing || read?.stage == .listening }

        func save() async {
            let before = session.state
            session.actions.save()
            _ = await eventually {
                if self.review?.isSaving == true { return false }
                return self.session.state != before || self.closed > 0
            }
        }

        func aliases() async throws -> [DictionaryAliasRecord] { try await library.store.aliases(entryID: nil) }
    }

    /// The store's log lines, from any thread.
    final class LogBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func append(_ line: String) { lock.withLock { stored.append(line) } }
        var lines: [String] { lock.withLock { stored } }
    }

    private func rig(word: String? = nil, dictionary: [String] = []) async throws -> Rig {
        try await Rig(word: word, dictionary: dictionary)
    }

    @Test func aMishearingIsSavedAndTheCheckUsesTheWholeDictationPath() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.enter("Szaphir", "kubectl")
        #expect(rig.read?.count == 2)
        await rig.say("Saffeer")
        await rig.say("cube cuttle")
        #expect(rig.speech.vocabularies.isEmpty)
        let review = try #require(rig.review)
        #expect(review.findings.map(\.result) == [.misheard("Saffeer"), .common("cube cuttle")])
        // "Cube" and "cuttle" are both in the dictionary, so the person decides.
        #expect(review.findings.map(\.isOn) == [true, false])
        rig.session.actions.setOn(review.findings[1].id, true)
        #expect(rig.review?.primaryTitle == "Save 2 Spellings")

        await rig.save()
        let aliases = try await rig.aliases()
        #expect(Set(aliases.map(\.text)) == ["Saffeer", "cube cuttle"])
        #expect(aliases.allSatisfy { $0.learnedVia == .teach })
        #expect(rig.completed == 1)
        #expect(rig.read?.isCheck == true)
        #expect(rig.read?.progress == "Saved 2 spellings")

        // The model mishears both again; the saved spellings put them right.
        await rig.say("Saffeer", "cube cuttle")
        #expect(rig.speech.vocabularies.count == 1)
        let outcome = try #require(rig.outcome)
        #expect(outcome.wrong.isEmpty)
        #expect(outcome.wrote.contains("Szaphir") && outcome.wrote.contains("kubectl"))
        #expect(outcome.title == "That came out right")
    }

    @Test func aWordStillWrongIsSaidAndOffersAnotherTake() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.boostingMissing = true
        rig.enter("Szaphir")
        #expect(rig.read?.count == 2)
        await rig.say("Saffeer")
        await rig.say("Szaphir")
        #expect(rig.review?.findings.map(\.result) == [.misheard("Saffeer")])
        await rig.save()
        await rig.say("sapphire")
        var outcome = try #require(rig.outcome)
        #expect(outcome.wrong == ["Szaphir"])
        #expect(outcome.title == "Szaphir is still wrong")
        #expect(outcome.wrote.contains("sapphire"))
        #expect(outcome.offersBoosting)

        rig.session.actions.tryAnother()
        #expect(rig.read?.isCheck == false)
        await rig.say("sapphire")
        await rig.say("sapphire")
        #expect(rig.review?.findings.map(\.result) == [.misheard("sapphire")])
        await rig.save()
        await rig.say("sapphire")
        outcome = try #require(rig.outcome)
        #expect(outcome.wrong.isEmpty)
        // The download is mentioned once.
        #expect(!outcome.offersBoosting)
    }

    @Test func ordinaryWordsStayOffUntilThePersonDecides() async throws {
        let rig = try await rig(word: "Priya", dictionary: ["Priya"])
        defer { rig.library.remove() }
        #expect(rig.read?.count == 2)
        await rig.say("pre")
        await rig.say("pre")
        let finding = try #require(rig.review?.findings.first)
        #expect(finding.result == .common("pre"))
        #expect(!finding.isOn)
        #expect(finding.risk?.contains("every time it hears") == true)
        #expect(rig.review?.primaryTitle == "Done")

        rig.session.actions.setOn(finding.id, true)
        #expect(rig.review?.primaryTitle == "Save 1 Spelling")
        await rig.save()
        #expect(try await rig.aliases().map(\.source) == [.manual])
        await rig.say("pre")
        #expect(rig.outcome?.wrong.isEmpty == true)
    }

    @Test func doneWithAnOrdinaryWordOffSavesNothing() async throws {
        let rig = try await rig(word: "Priya", dictionary: ["Priya"])
        defer { rig.library.remove() }
        await rig.say("pre")
        await rig.say("pre")
        await rig.save()
        #expect(rig.closed == 1)
        #expect(rig.completed == 1)
        #expect(try await rig.aliases().isEmpty)
    }

    /// Halo had learned the word from a dictation. Teaching it by hand keeps it when that dictation is deleted, even
    /// when there was nothing new to save (add-small-requests D2).
    @Test(arguments: ["heard right", "saved spelling", "with a new word"])
    func aTaughtWordOutlivesTheDictationThatTaughtIt(_ path: String) async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        let dictation = try await rig.library.store.insertDictation(
            rawText: "ask Saffeer", cleanedText: nil, bundleID: nil, createdAt: Date())
        _ = try await rig.store.learnCorrection([LearnedPair(wrong: "Saffeer", right: "Szaphir")], from: dictation)
        let form = path == "heard right" ? "Szaphir" : "Saffeer"
        if path == "with a new word" {
            rig.enter("Szaphir", "Priya")
            await rig.say(form, "Priya")
            await rig.say("Priya", form)
        } else {
            rig.enter("Szaphir")
            await rig.say(form)
            await rig.say(form)
        }
        await rig.save()
        try await rig.library.store.deleteDictation(id: dictation)
        #expect(try await rig.library.store.dictionaryEntries().map(\.term).contains("Szaphir"))
        #expect(try await rig.aliases().map(\.text) == (path == "heard right" ? [] : ["Saffeer"]))
    }

    @Test func undoTakesItBackAndThePairIsNotOfferedAgain() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.enter("Szaphir")
        await rig.say("Saffeer")
        await rig.say("Saffeer")
        await rig.save()
        rig.session.actions.undo()
        #expect(await eventually { rig.screen == .finish(.undone) })
        #expect(try await rig.aliases().isEmpty)
        #expect(try await rig.library.store.dictionaryEntries().isEmpty)

        #expect(
            rig.glossary.glossary.isTombstoned(spanFold: TermFold.key("Saffeer"), termFold: TermFold.key("Szaphir")))
    }

    /// Undo takes the screen when it is done, so a take that started meanwhile would run unseen.
    @Test func nothingStartsWhileUndoIsWriting() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.enter("Szaphir")
        await rig.say("Saffeer")
        await rig.say("Saffeer")
        await rig.save()
        #expect(rig.read?.isCheck == true)
        rig.holdUndo = true
        rig.session.actions.undo()
        for _ in 0..<20 { await Task.yield() }
        rig.session.actions.toggleTake()
        #expect(rig.capture.startAttempts == 2)
        rig.holdUndo = false
        #expect(await eventually { rig.screen == .finish(.undone) })
        #expect(rig.capture.startAttempts == 2)
    }

    /// Two saves are undone newest first. When the second undo fails, the first one still happened.
    @Test(arguments: [0, 1]) func aFailedUndoSaysWhatHappened(undosThatWork: Int) async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.enter("Grafana")
        await rig.say("Graphana")
        await rig.say("Graphana")
        await rig.save()
        await rig.say("giraffe")
        #expect(rig.outcome?.wrong == ["Grafana"])
        rig.session.actions.tryAnother()
        await rig.say("giraffe")
        await rig.say("giraffe")
        await rig.save()
        #expect(Set(try await rig.aliases().map(\.text)) == ["Graphana", "giraffe"])
        rig.undosLeft = undosThatWork
        rig.session.actions.undo()
        let isPart = undosThatWork == 1
        #expect(await eventually { rig.screen == .finish(isPart ? .undonePartly : .undoFailed) })
        #expect(Set(try await rig.aliases().map(\.text)) == (isPart ? ["Graphana"] : ["Graphana", "giraffe"]))
    }

    @Test func aSpellingRemovedByHandComesBackOff() async throws {
        let rig = try await rig(word: "Szaphir", dictionary: ["Szaphir"])
        defer { rig.library.remove() }
        let words = [LocalStore.TaughtWord(term: "Szaphir", spellings: [.init(text: "Saffeer", isCommon: false)])]
        _ = try await rig.store.teachWords(words)
        let entry = try #require(try await rig.library.store.dictionaryEntries().first)
        _ = try await rig.library.store.editWord(id: entry.id, term: "Szaphir", aliases: [])
        await rig.store.rebuild()
        await rig.say("Saffeer")
        await rig.say("Saffeer")
        let finding = try #require(rig.review?.findings.first)
        #expect(finding.result == .removed("Saffeer"))
        #expect(!finding.isOn && finding.canSave)
        #expect(rig.review?.primaryTitle == "Done")
        rig.session.actions.setOn(finding.id, true)
        await rig.save()
        #expect(try await rig.aliases().map(\.text) == ["Saffeer"])
    }

    /// The Mac's own spell checker, as the app asks it: these are written with a capital and still everyday words.
    @Test(arguments: [
        (DictationLanguage.en, "Mundey", "Monday"), (.en, "Mae", "May"), (.en, "Lundin", "London"),
        (.en, "Shaun", "Sean"), (.en, "Jon", "John"), (.en, "kubectl", "cube cuttle"), (.de, "Kunda", "Kunde"),
        (.de, "Arbeid", "Arbeit"),
        // No spell checker: nothing there is saved without the person.
        (.sk, "Kvistad", "Kvistod"),
    ])
    func everydayWordsAreNeverOnByThemselves(language: DictationLanguage, word: String, heard: String) throws {
        let source = SpellCheckerCommonWords()
        try #require(language == .sk || source.hasChecker(for: language))
        let answers = WordCalibrationSession.commonWords(source)(SnapPass.lookupWords(heard), language)
        #expect(
            CalibrationRules.verdict(
                .form(heard), word: word, words: [], glossary: .empty, commonWords: answers) == .common(heard))
    }

    @Test func aPairUndoneEarlierIsShownButCannotBeSaved() async throws {
        let rig = try await rig(word: "Szaphir", dictionary: ["Szaphir"])
        defer { rig.library.remove() }
        let words = [LocalStore.TaughtWord(term: "Szaphir", spellings: [.init(text: "Saffeer", isCommon: false)])]
        let id = try #require(try await rig.store.teachWords(words))
        #expect(await rig.store.undoTeachWords(id, words: words))
        await rig.say("Saffeer")
        await rig.say("Saffeer")
        let finding = try #require(rig.review?.findings.first)
        #expect(finding.result == .undone("Saffeer"))
        #expect(!finding.canSave)
        #expect(rig.review?.primaryTitle == "Done")
    }

    @Test func aWordHeardCorrectlyIsOnlyAdded() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.enter("Szaphir")
        await rig.say("Szaphir")
        await rig.say("Szaphir")
        #expect(rig.review?.findings.map(\.result) == [.right])
        #expect(rig.review?.primaryTitle == "Add 1 Word")
        await rig.save()
        #expect(rig.screen == .finish(.added(1)))
        #expect(try await rig.aliases().isEmpty)
        #expect(try await rig.library.store.dictionaryEntries().map(\.term) == ["Szaphir"])
    }

    @Test func silentClippedAndFailedTakesTeachNothing() async throws {
        let rig = try await rig(word: "Szaphir", dictionary: ["Szaphir"])
        defer { rig.library.remove() }
        rig.capture.sample = 0
        await rig.say("Saffeer")
        #expect(rig.read?.stage == .problem(.nothingHeard))
        rig.capture.sample = 1
        await rig.say("Saffeer")
        #expect(rig.read?.stage == .problem(.tooLoud))
        rig.capture.sample = 0.2
        rig.speech.heard = ""
        await rig.take()
        #expect(rig.read?.stage == .problem(.nothingHeard))
        rig.speech.refuses = true
        rig.session.actions.toggleTake()
        #expect(await eventually { rig.speech.requests.count == 4 })
        rig.session.actions.toggleTake()
        #expect(await eventually { rig.read?.stage == .problem(.failed) })
        #expect(rig.read?.number == 1)
        rig.hasInput = false
        rig.session.actions.toggleTake()
        #expect(rig.read?.stage == .problem(.noInputDevice))
    }

    @Test func aDictationEndsTheTakeAndReleasesTheMicrophone() async throws {
        let rig = try await rig(word: "Szaphir", dictionary: ["Szaphir"])
        defer { rig.library.remove() }
        rig.session.actions.toggleTake()
        #expect(await eventually { rig.speech.samples >= 16_000 })
        #expect(rig.read?.stage == .listening)
        rig.session.dictationStarted()
        #expect(rig.read?.stage == .problem(.interrupted))
        #expect(rig.capture.stops == 1)
        #expect(await eventually { rig.speech.cancelled == 1 })
        #expect(rig.speech.finished == 0)
    }

    /// The speech service has one dictation session, and a new one replaces it. A dictation that begins while the
    /// take still warms the model up keeps its session, whether or not the take has heard of it yet.
    @Test(arguments: [false, true]) func aDictationThatCameFirstKeepsItsSession(signalled: Bool) async throws {
        let rig = try await rig(word: "Szaphir", dictionary: ["Szaphir"])
        defer { rig.library.remove() }
        rig.speech.holdPrewarm = true
        rig.session.actions.toggleTake()
        #expect(await eventually { rig.speech.prewarms == 1 })
        let dictation = UUID()
        rig.block = .dictating
        if signalled { rig.session.dictationStarted() }
        _ = try await rig.speech.transcriber.begin(SpeechSessionRequest(sessionID: dictation, language: .en))
        rig.speech.holdPrewarm = false
        #expect(
            await eventually { rig.read?.stage == .problem(.interrupted) || rig.read?.stage == .blocked(.dictating) })
        for _ in 0..<200 { await Task.yield() }
        #expect(rig.speech.requests.map(\.sessionID) == [dictation])
        #expect(rig.speech.current == dictation)
        #expect(rig.speech.cancelled == 0)
        #expect(rig.capture.stops == 1)
    }

    /// The take ends before the meeting's microphone opens, so none of it is in the recording (D18).
    @Test func aMeetingEndsTheTakeBeforeItRecords() async throws {
        let rig = try await rig(word: "Szaphir", dictionary: ["Szaphir"])
        defer { rig.library.remove() }
        let meeting = try await MeetingRig()
        defer { meeting.remove() }
        var micsWhenEnded: [Int] = []
        meeting.coordinator.willCapture = {
            rig.session.meetingStarted()
            micsWhenEnded.append(meeting.mics.reduce(0) { $0 + $1.startCount })
        }
        rig.session.actions.toggleTake()
        #expect(await eventually { rig.speech.samples >= 16_000 })
        await meeting.coordinator.start(source: .manual)
        #expect(micsWhenEnded == [0])
        #expect(rig.capture.stops == 1)
        #expect(rig.read?.stage == .problem(.meeting))
        #expect(await eventually { rig.speech.cancelled == 1 })
        #expect(rig.speech.finished == 0)
        await meeting.coordinator.stop(reason: .owner)
        _ = await meeting.until { meeting.coordinator.postPass.isIdle }
    }

    @Test func aTakeEndsWhenTheWindowIsOutOfSight() async throws {
        let rig = try await rig(word: "Szaphir", dictionary: ["Szaphir"])
        defer { rig.library.remove() }
        rig.session.actions.toggleTake()
        #expect(await eventually { rig.speech.samples >= 16_000 })
        rig.session.hidden()
        #expect(rig.read?.stage == .ready)
        #expect(rig.capture.stops == 1)
        #expect(await eventually { rig.speech.cancelled == 1 })
    }

    @Test func sayItKeepsTheOpenWindowInPlace() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        let controller = WordCalibrationWindowController(environment: rig.environment)
        controller.start(nil)
        let window = try #require(controller.window)
        defer { window.close() }
        window.setFrameOrigin(NSPoint(x: 200, y: 60))
        let before = window.frame
        controller.start("Szaphir")
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(controller.window === window)
        #expect(window.frame == before)
    }

    enum OutOfSight: CaseIterable { case minimized, hidden, asleep, closed, meeting }

    /// The window's own signals reach the take. The window is never put on screen.
    @Test(arguments: OutOfSight.allCases) func theWindowEndsTheTake(_ way: OutOfSight) async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        let controller = WordCalibrationWindowController(environment: rig.environment)
        controller.start("Szaphir")
        let session = try #require(controller.session)
        let window = try #require(controller.window)
        session.actions.toggleTake()
        #expect(await eventually { rig.speech.samples >= 16_000 })
        #expect(rig.capture.stops == 0)
        switch way {
        case .minimized: controller.windowWillMiniaturize(Notification(name: NSWindow.willMiniaturizeNotification))
        case .hidden: NotificationCenter.default.post(name: NSApplication.didHideNotification, object: nil)
        case .asleep:
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        case .closed: window.close()
        case .meeting: controller.meetingStarted()
        }
        #expect(rig.capture.stops == 1)
        #expect(await eventually { rig.speech.cancelled == 1 })
        window.close()
    }

    /// The library opens after the window: the screen draws again and no longer says it is closed.
    @Test func theScreenFollowsTheLibraryOpening() async throws {
        let rig = try await rig(word: "Szaphir", dictionary: ["Szaphir"])
        defer { rig.library.remove() }
        rig.block = .libraryClosed
        let changed = LogBox()
        withObservationTracking {
            #expect(rig.read?.stage == .blocked(.libraryClosed))
        } onChange: {
            changed.append("drawn")
        }
        rig.block = nil
        #expect(changed.lines.isEmpty)
        rig.session.blockChanged()
        #expect(changed.lines == ["drawn"])
        #expect(rig.read?.stage == .ready)
    }

    /// A dictation that begins while the last take is still being transcribed: the late answer changes nothing.
    @Test func anAnswerAfterADictationBeganIsDropped() async throws {
        let rig = try await rig(word: "Szaphir", dictionary: ["Szaphir"])
        defer { rig.library.remove() }
        rig.speech.hold = true
        rig.speech.heard = "Please put Saffeer on the list today."
        rig.session.actions.toggleTake()
        #expect(await eventually { rig.speech.samples >= 16_000 })
        rig.session.actions.toggleTake()
        #expect(rig.read?.stage == .writing)
        rig.session.dictationStarted()
        rig.speech.hold = false
        #expect(await eventually { rig.speech.finished == 1 })
        for _ in 0..<50 { await Task.yield() }
        #expect(rig.read?.stage == .problem(.interrupted))
        #expect(rig.read?.number == 1)
    }

    @Test func aTakeCannotStartWhileBlocked() async throws {
        let rig = try await rig(word: "Szaphir", dictionary: ["Szaphir"])
        defer { rig.library.remove() }
        for block in [
            S.Block.dictating, .meeting, .modelLoading, .modelMissing, .microphone(denied: true), .libraryClosed,
        ] {
            rig.block = block
            rig.session.actions.toggleTake()
            #expect(rig.read?.stage == .blocked(block))
        }
        #expect(rig.capture.startAttempts == 0)
    }

    @Test func aFailedSaveSaysSoAndKeepsTheChoices() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.enter("Szaphir")
        await rig.say("Saffeer")
        await rig.say("Saffeer")
        rig.failsSave = true
        await rig.save()
        #expect(rig.review?.failed == true)
        #expect(rig.review?.chosen == 1)
        #expect(rig.completed == 0)
    }

    @Test func invalidAndRepeatedWordsAreNamedAndDoNotContinue() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.enter("Szaphir", "szaphir", "!!!", String(repeating: "q", count: 61))
        guard case .words(let words) = rig.screen else { return #expect(Bool(false)) }
        #expect(words.notes == [1: S.Words.repeatedNote, 2: S.Words.invalidNote, 3: S.Words.invalidNote])
        #expect(!words.canContinue)
    }

    @Test func wordsThatDifferOnlyInSymbolsAreNamed() async throws {
        let rig = try await rig(dictionary: ["C#"])
        defer { rig.library.remove() }
        rig.enter("C++", "F#", "F")
        guard case .words(let words) = rig.screen else { return #expect(Bool(false)) }
        #expect(words.notes == [0: S.Words.sameLettersNote("C#"), 2: S.Words.sameLettersNote("F#")])
        #expect(!words.canContinue)
    }

    @Test func fiveWordsCheckTwoAtATimeAndSayWhatIsLeft() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.enter("Szaphir", "Nguyen", "Xiomara", "Kvistad", "Oyelaran")
        #expect(rig.read?.count == 3)
        await rig.say("Saffeer", "Nuwin")
        await rig.say("Seomara", "Kvistod")
        await rig.say("Oyelarin")
        #expect(rig.review?.chosen == 5)
        await rig.save()
        await rig.say("Saffeer", "Nuwin")
        #expect(rig.outcome?.unchecked == 3)
        #expect(rig.outcome?.checkMoreTitle == "Check 3 Words")
        rig.session.actions.checkMore()
        #expect(rig.read?.pieces.filter { $0.isWord }.map(\.text) == ["Xiomara", "Kvistad"])
    }

    /// The log holds codes and counts only: no word, spelling or sentence.
    @Test func theLogHoldsNoWords() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        rig.enter("Szaphir")
        await rig.say("Saffeer")
        await rig.say("Saffeer")
        await rig.save()
        await rig.say("Saffeer")
        #expect(rig.lines.contains("calibration take result=heard words=1"))
        #expect(rig.lines.contains("calibration take result=checkedRight words=1"))
        #expect(rig.lines.contains("calibration saved words=1 spellings=1 common=0"))
        for word in ["Szaphir", "Saffeer", "Please", "list"] {
            #expect(!rig.lines.contains { $0.localizedCaseInsensitiveContains(word) })
        }
    }

    @Test func blockNamesTheFirstThingInTheWay() {
        func block(
            open: Bool = true, microphone: MicrophoneAccess = .granted, route: SpeechEngineID? = .ultra,
            status: SpeechServiceStatus? = nil, dictating: Bool = false, meeting: Bool = false
        ) -> S.Block? {
            WordCalibrationWindowController.block(
                libraryOpen: open, microphone: microphone, route: route, status: status, dictating: dictating,
                meeting: meeting)
        }
        #expect(block() == nil)
        #expect(block(open: false) == .libraryClosed)
        #expect(block(microphone: .notDetermined) == .microphone(denied: false))
        #expect(block(microphone: .denied) == .microphone(denied: true))
        #expect(block(route: nil) == .modelLoading)
        #expect(
            block(route: nil, status: SpeechServiceStatus(engines: [.ultra: .loading], appleLanguages: []))
                == .modelLoading)
        #expect(
            block(route: nil, status: SpeechServiceStatus(engines: [.ultra: .notInstalled], appleLanguages: []))
                == .modelMissing)
        #expect(block(dictating: true) == .dictating)
        #expect(block(meeting: true) == .meeting)
    }
}
