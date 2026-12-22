import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Observation

/// "Teach Halo your words" and Say It (add-word-calibration D1): one take at a time, from the words to what Halo
/// heard, the save, and the check. A learning take reads the speech model's plain transcript; a check take goes
/// through what a dictation goes through (D3). Audio and transcripts live in memory only, until the window closes.
@MainActor @Observable final class WordCalibrationSession {
    typealias State = WordCalibrationViewState

    struct Environment {
        /// A new capture client for one take; nil without an input device.
        var capture: @MainActor () -> (any MicrophoneCapturing)?
        var transcriber: DictationTranscriber
        /// Why a take cannot start now.
        var block: @MainActor () -> State.Block?
        var language: @MainActor () -> DictationLanguage
        var preferredEngine: @MainActor () -> SpeechEngineID? = { nil }
        var glossary: @MainActor () -> AppGlossary
        var commonWords: @MainActor (Set<String>, DictationLanguage) -> CommonWords
        /// The folds of a word's spellings the person removed before.
        var removed: @MainActor (String) async -> Set<String> = { _ in [] }
        /// The text dictation would insert for a check take's transcript.
        var finalText: @MainActor (Transcript) async -> String
        /// Saves the first words; the second are already in the dictionary and are only kept for good.
        var save: @MainActor ([LocalStore.TaughtWord], [LocalStore.TaughtWord]) async throws -> String?
        var undo: @MainActor (String, [LocalStore.TaughtWord]) async -> Bool
        /// The optional boosting model could help this language and is not on this Mac.
        var boostingMissing: @MainActor () -> Bool = { false }
        var fixBlock: @MainActor (State.Block) -> Void = { _ in }
        var showDictionary: @MainActor () -> Void = {}
        /// The person saved something, or finished with nothing to save: Home stops offering the session.
        var completed: @MainActor () -> Void = {}
        var close: @MainActor () -> Void = {}
        var log: @MainActor (PersonalizationLogLine.CalibrationTake, Int) -> Void = { _, _ in }
        /// A take began (true) or ended: Always-on does not keep what is read aloud (add-always-on D6.8).
        var listening: @MainActor (Bool) -> Void = { _ in }
        var clock: any Clock<Duration> = ContinuousClock()
    }

    private enum Step: Equatable {
        case words
        case read
        case review
        case outcome(State.Outcome)
        case finish(State.Finish)
    }

    private enum Activity: Equatable { case idle, listening, writing }

    /// A take longer than this is stopped and used as it is, as in Try it.
    static let cap: Duration = .seconds(15)
    static let longestWord = 60

    private var step: Step
    private var activity = Activity.idle {
        didSet {
            let listens = activity == .listening
            if listens != (oldValue == .listening) { environment.listening(listens) }
        }
    }
    private var problem: State.Problem?
    private var fields = Array(repeating: "", count: CalibrationPrompts.maximumWords)
    /// The words this round reads, as the dictionary spells them.
    private var words: [String] = []
    private var prompts: [CalibrationPrompt] = []
    private var index = 0
    private var isCheck = false
    private var heard: [String: [HeardWord]] = [:]
    /// By word of this round, the folds of the spellings the person removed before.
    private var removed: [String: Set<String>] = [:]
    /// The checkboxes the person changed, by finding id.
    private var choices: [String: Bool] = [:]
    private var isSaving = false
    private var saveFailed = false
    /// Every save of this window, oldest first; Undo takes all of them back.
    private var saves: [(id: String, words: [LocalStore.TaughtWord])] = []
    /// Words with a new spelling that no check has read yet.
    private var unchecked: [String] = []
    /// Counts changes to what can block a take that nothing observable carries (the library opening).
    private var blockChanges = 0

    @ObservationIgnored private let environment: Environment
    @ObservationIgnored private var mentionedBoosting = false
    /// Sentences read so far, so the next ones differ.
    @ObservationIgnored private var used = 0
    /// Counts takes, so an answer for a take that ended some other way is dropped.
    @ObservationIgnored private var take = 0
    @ObservationIgnored private var sessionID: UUID?
    @ObservationIgnored private var capture: (any MicrophoneCapturing)?
    /// Forwards the audio in order; the level of what it sent, or nil when the speech session did not open.
    @ObservationIgnored private var forward: Task<TakeLevel?, Never>?
    @ObservationIgnored private var capTask: Task<Void, Never>?

    /// - Parameter word: the one word Say It teaches; nil starts with the person's own words.
    init(word: String? = nil, environment: Environment) {
        self.environment = environment
        step = word == nil ? .words : .read
        if let word { startLearning([word]) }
    }

    isolated deinit { stopTake() }

    // MARK: State

    var state: WordCalibrationViewState {
        switch step {
        case .words:
            State(
                .words(
                    State.Words(
                        fields: fields, notes: notes,
                        hasSentences: CalibrationPrompts.hasSentences(environment.language()))))
        case .read: State(.read(read))
        case .review: State(.review(review))
        case .outcome(let outcome): State(.outcome(outcome))
        case .finish(let finish): State(.finish(finish))
        }
    }

    var actions: WordCalibrationActions {
        WordCalibrationActions(
            setField: { [weak self] in self?.setField($0, $1) }, begin: { [weak self] in self?.begin() },
            toggleTake: { [weak self] in self?.toggleTake() }, cancelTake: { [weak self] in self?.cancelTake() },
            fixBlock: { [weak self] in
                guard let self, let block = environment.block() else { return }
                environment.fixBlock(block)
            },
            setOn: { [weak self] in self?.choices[$0] = $1 },
            save: { [weak self] in Task { await self?.save() } }, readAgain: { [weak self] in self?.readAgain() },
            undo: { [weak self] in Task { await self?.undo() } },
            tryAnother: { [weak self] in self?.tryAnother() }, checkMore: { [weak self] in self?.startCheck() },
            showBoosting: { [weak self] in self?.environment.showDictionary() },
            close: { [weak self] in self?.environment.close() },
            level: { [weak self] in self?.capture?.level ?? MicrophoneCapture.floor })
    }

    /// The library opened: draws the screen again, so it no longer says it is closed.
    func blockChanged() { blockChanges += 1 }

    private var read: State.Read {
        _ = blockChanges
        let stage: State.Stage =
            switch activity {
            case .listening: .listening
            case .writing: .writing
            case .idle: environment.block().map { .blocked($0) } ?? problem.map { .problem($0) } ?? .ready
            }
        return State.Read(
            pieces: prompts[index].pieces.map { piece in
                switch piece {
                case .text(let text): State.Piece(text)
                case .word(let word): State.Piece(word, isWord: true)
                }
            },
            number: index + 1, count: prompts.count, isCheck: isCheck, stage: stage,
            saved: isCheck ? saves.flatMap(\.words).flatMap(\.spellings).count : 0)
    }

    // MARK: Words

    private func setField(_ index: Int, _ text: String) {
        guard fields.indices.contains(index) else { return }
        fields[index] = text
    }

    private var notes: [Int: String] {
        var typed: [String: String] = [:]
        var notes: [Int: String] = [:]
        for (index, field) in fields.enumerated() {
            let word = field.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            if word.count > Self.longestWord || !word.contains(where: { $0.isLetter || $0.isNumber }) {
                notes[index] = State.Words.invalidNote
            } else if let other = typed[TermFold.key(word)] ?? entry(word), !Self.sameMarks(other, word) {
                notes[index] = State.Words.sameLettersNote(other)
            } else if typed.updateValue(word, forKey: TermFold.key(word)) != nil {
                notes[index] = State.Words.repeatedNote
            }
        }
        return notes
    }

    private static func sameMarks(_ one: String, _ other: String) -> Bool {
        CalibrationRules.marks(one) == CalibrationRules.marks(other)
    }

    private func begin() {
        guard step == .words, notes.isEmpty else { return }
        let typed = fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !typed.isEmpty else { return }
        startLearning(typed)
    }

    /// The dictionary's own spelling of a word it already has, so the check asks for what Halo will write.
    private func entry(_ word: String) -> String? {
        environment.glossary().glossary.entries(forFold: TermFold.key(word)).first { $0.source == .dictionary }?
            .canonical
    }

    private func startLearning(_ words: [String]) {
        self.words = words.map { entry($0) ?? $0 }
        heard = [:]
        choices = [:]
        saveFailed = false
        start(CalibrationPrompts.learning(self.words, language: environment.language(), used: used), isCheck: false)
    }

    private func start(_ prompts: [CalibrationPrompt], isCheck: Bool) {
        self.prompts = prompts
        self.isCheck = isCheck
        used += prompts.count
        index = 0
        problem = nil
        step = .read
    }

    private func readAgain() {
        guard step == .review, !isSaving else { return }
        startLearning(words)
    }

    private func tryAnother() {
        guard case .outcome(let outcome) = step, !outcome.wrong.isEmpty, !isSaving else { return }
        startLearning(outcome.wrong)
    }

    private func startCheck() {
        guard !unchecked.isEmpty, !isSaving else { return }
        let language = environment.language()
        start([CalibrationPrompts.check(unchecked, language: language, used: used)], isCheck: true)
    }

    // MARK: A take

    private func toggleTake() {
        switch activity {
        case .idle: startTake()
        case .listening: finishTake()
        case .writing: break
        }
    }

    private func startTake() {
        // Not while Undo is still writing: its result takes the screen.
        guard step == .read, !isSaving, environment.block() == nil else { return }
        guard let capture = environment.capture() else {
            problem = .noInputDevice
            return
        }
        do {
            try capture.start()
        } catch {
            return end(.failed, log: .failed)
        }
        let chunks = capture.beginRecording()
        let id = UUID()
        take += 1
        let current = take
        self.capture = capture
        sessionID = id
        problem = nil
        activity = .listening
        let request = SpeechSessionRequest(
            sessionID: id, language: environment.language(), preferredEngine: environment.preferredEngine())
        // A learning take never sends a vocabulary: boosting would hide the mishearing it looks for (D3).
        let terms =
            isCheck
            ? BoostVocabulary.make(glossary: environment.glossary().glossary, language: request.language) : []
        forward = Task { [weak self, transcriber = environment.transcriber] in
            await transcriber.prewarm(request.language, request.preferredEngine)
            // The service has one dictation session and a new one replaces it, so this is asked with nothing in
            // between: a dictation that came first keeps its session (D11).
            guard self?.mayBegin(current) == true else { return nil }
            do {
                _ = try await transcriber.begin(request)
            } catch {
                return nil
            }
            if !terms.isEmpty { await transcriber.setVocabulary(BoostVocabularyRequest(sessionID: id, terms: terms)) }
            var level = TakeLevel()
            for await chunk in chunks {
                level.add(chunk)
                await transcriber.append(id, chunk)
            }
            return level
        }
        capTask = Task { [weak self, clock = environment.clock] in
            try? await clock.sleep(for: Self.cap)
            guard !Task.isCancelled else { return }
            self?.finishTake()
        }
    }

    /// Whether the take that started is still the one to open a speech session. One that was blocked meanwhile ends.
    private func mayBegin(_ current: Int) -> Bool {
        guard !Task.isCancelled, take == current else { return false }
        guard let block = environment.block() else { return true }
        switch block {
        case .dictating: end(.interrupted, log: .interrupted)
        case .meeting: end(.meeting, log: .interrupted)
        default: end(nil, log: .failed)
        }
        return false
    }

    /// Done: the recording ends at this instant, then the words are read.
    private func finishTake() {
        guard activity == .listening, let id = sessionID, let forward, let capture else { return }
        activity = .writing
        capTask?.cancel()
        let current = take
        let release = mach_absolute_time()
        Task { [weak self, transcriber = environment.transcriber] in
            await capture.finishRecording(through: release)
            capture.stop()
            var transcript: Transcript?
            let level = await forward.value
            if level != nil { transcript = try? await transcriber.finish(id) }
            guard let self, self.take == current else { return }
            await self.use(transcript, level: level, take: current)
        }
    }

    private func use(_ transcript: Transcript?, level: TakeLevel?, take current: Int) async {
        guard let transcript, let level else { return end(.failed, log: .failed) }
        // The service answered, so there is no session left to cancel.
        sessionID = nil
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if level.quality == .silent || text.isEmpty { return end(.nothingHeard, log: .silent) }
        if level.quality == .clipped { return end(.tooLoud, log: .clipped) }
        let prompt = prompts[index]
        guard isCheck else {
            if index + 1 == prompts.count {
                var found: [String: Set<String>] = [:]
                for word in words { found[word] = await environment.removed(word) }
                guard take == current else { return }
                removed = found
            }
            for (word, form) in zip(prompt.words, CalibrationAligner.heard(prompt, transcript: text)) {
                heard[word, default: []].append(form)
            }
            end(nil, log: .heard)
            if index + 1 < prompts.count { index += 1 } else { step = .review }
            return
        }
        let wrote = await environment.finalText(transcript)
        guard take == current else { return }
        let checked = zip(prompt.words, CalibrationRules.checked(prompt, wrote: wrote)).map {
            State.Checked(word: $0, isRight: $1)
        }
        let wrong = checked.contains { !$0.isRight }
        end(nil, log: wrong ? .checkedWrong : .checkedRight)
        unchecked.removeAll { prompt.words.contains($0) }
        let offer = !mentionedBoosting && environment.boostingMissing()
        if offer { mentionedBoosting = true }
        step = .outcome(
            State.Outcome(checked: checked, wrote: wrote, unchecked: unchecked.count, offersBoosting: offer))
    }

    /// The take is over: its audio is gone, and the screen says why when it was not used.
    private func end(_ problem: State.Problem?, log result: PersonalizationLogLine.CalibrationTake) {
        stopTake()
        self.problem = problem
        environment.log(result, prompts.isEmpty ? 0 : prompts[index].words.count)
    }

    /// Esc, or the window closing.
    func cancelTake() {
        guard activity != .idle else { return }
        end(nil, log: .cancelled)
    }

    /// A dictation began: it has the microphone and the speech service from here (D11).
    func dictationStarted() {
        guard activity != .idle else { return }
        end(.interrupted, log: .interrupted)
    }

    /// A meeting is about to record, and its microphone track would hold the take (D18).
    func meetingStarted() {
        guard activity != .idle else { return }
        end(.meeting, log: .interrupted)
    }

    /// The window is out of sight, or the Mac is going to sleep: Halo never listens unseen.
    func hidden() {
        guard activity == .listening else { return }
        end(nil, log: .cancelled)
    }

    /// Releases the microphone and drops a speech session nobody finished.
    private func stopTake() {
        take += 1
        capTask?.cancel()
        capTask = nil
        capture?.stop()
        capture = nil
        if let forward, let id = sessionID, activity != .idle {
            forward.cancel()
            Task { [transcriber = environment.transcriber] in
                if await forward.value != nil { await transcriber.cancel(id) }
            }
        }
        forward = nil
        sessionID = nil
        activity = .idle
    }

    // MARK: Review

    /// What each word of this round came out as, judged against the dictionary as it is now.
    private var verdicts: [(word: String, verdict: CalibrationVerdict)] {
        let glossary = environment.glossary()
        let language = environment.language()
        return words.flatMap { word in
            let takes = (heard[word] ?? []).map { form -> CalibrationVerdict in
                var common = CommonWords()
                if case .form(let text) = form {
                    common = environment.commonWords(SnapPass.lookupWords(text), language)
                }
                return CalibrationRules.verdict(
                    form, word: word, words: words, glossary: glossary.glossary, commonWords: common,
                    removed: removed[word] ?? [])
            }
            return CalibrationRules.merged(takes).map { (word, $0) }
        }
    }

    /// The spell checker's answers; none for a language it does not know, so that every form there counts as common
    /// and waits for the person (D6).
    static func commonWords(
        _ source: SpellCheckerCommonWords
    ) -> @MainActor (Set<String>, DictationLanguage) -> CommonWords {
        { words, language in
            source.hasChecker(for: language) ? source.answers(for: words, language: language) : CommonWords()
        }
    }

    private static func id(_ word: String, _ verdict: CalibrationVerdict) -> String {
        TermFold.key(word) + "\u{1F}" + TermFold.key(verdict.form ?? "")
    }

    private func isOn(_ word: String, _ verdict: CalibrationVerdict) -> Bool {
        if let choice = choices[Self.id(word, verdict)] { return choice }
        if case .spelling = verdict { return true }
        return false
    }

    private var review: State.Review {
        State.Review(
            findings: verdicts.map { word, verdict in
                State.Finding(
                    id: Self.id(word, verdict), word: word, result: Self.result(verdict), isOn: isOn(word, verdict))
            },
            newWords: words.count { entry($0) == nil }, isSaving: isSaving, failed: saveFailed)
    }

    private static func result(_ verdict: CalibrationVerdict) -> State.Result {
        switch verdict {
        case .right: .right
        case .spelling(let form): .misheard(form)
        case .common(let form): .common(form)
        case .removed(let form): .removed(form)
        case .saved(let form): .saved(form)
        case .undone(let form): .undone(form)
        case .otherWord(let form, _): .otherWord(form)
        case .unreadable(let form): .unreadable(form)
        case .symbols(let form): .symbols(form)
        case .tooLong(let form): .tooLong(form)
        case .unclear: .unclear
        case .missing: .missing
        }
    }

    private func save() async {
        guard step == .review, !isSaving else { return }
        let chosen = verdicts.filter { isOn($0.word, $0.verdict) }
        let taught = words.map { word in
            LocalStore.TaughtWord(
                term: word,
                spellings: chosen.filter { $0.word == word }.compactMap { _, verdict in
                    switch verdict {
                    case .spelling(let form), .removed(let form): .init(text: form, isCommon: false)
                    case .common(let form): .init(text: form, isCommon: true)
                    default: nil
                    }
                })
        }.filter { !$0.spellings.isEmpty || entry($0.term) == nil }
        // What Halo already has may be only learned: teaching it by hand keeps it when its dictation is deleted.
        let known = words.filter { entry($0) != nil }.map { word in
            LocalStore.TaughtWord(
                term: word,
                spellings: verdicts.compactMap {
                    guard $0.word == word, case .saved(let form) = $0.verdict else { return nil }
                    return .init(text: form, isCommon: false)
                })
        }
        isSaving = true
        saveFailed = false
        let added = taught.count { entry($0.term) == nil }
        let id: String?
        do {
            id = try await environment.save(taught, known)
        } catch {
            isSaving = false
            saveFailed = true
            return
        }
        isSaving = false
        environment.completed()
        if taught.isEmpty { return environment.close() }
        // Nil: the library already had all of it, so there is nothing to undo but still something to check.
        if let id { saves.append((id, taught)) }
        let spelled = taught.filter { !$0.spellings.isEmpty }.map(\.term)
        unchecked = spelled + unchecked.filter { !spelled.contains($0) }
        if spelled.isEmpty { step = .finish(.added(added)) } else { startCheck() }
    }

    private func undo() async {
        guard activity == .idle, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        let count = saves.count
        while let last = saves.last {
            guard await environment.undo(last.id, last.words) else {
                step = .finish(saves.count < count ? .undonePartly : .undoFailed)
                return
            }
            saves.removeLast()
        }
        unchecked = []
        step = .finish(.undone)
    }
}
