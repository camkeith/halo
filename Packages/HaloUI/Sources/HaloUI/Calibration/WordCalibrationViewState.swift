import Foundation

/// What the Teach Halo Your Words window draws (add-word-calibration D2). The app maps its session into this; every
/// sentence the window says is here, so tests read them without a view.
public struct WordCalibrationViewState: Equatable, Sendable {
    public enum Screen: Equatable, Sendable {
        /// The entry step: up to five words.
        case words(Words)
        /// One thing to read aloud, for learning or for the check.
        case read(Read)
        case review(Review)
        case outcome(Outcome)
        case finish(Finish)
    }

    // MARK: Words

    public struct Words: Equatable, Sendable {
        public static let title = "Teach Halo your words"
        private static let sentence = "Type names, companies, products or other words Halo gets wrong."
        public static let prompts = ["A name", "A company", "A product", "A work term", "Another word"]
        public static let continueTitle = "Continue"
        public static let invalidNote = "A word needs a letter or digit and can be up to 60 characters."
        public static let repeatedNote = "That word is already in the list."
        /// "C#" beside "C++": the dictionary compares letters and digits only.
        public static func sameLettersNote(_ other: String) -> String {
            "Halo can't tell this from \(other) yet. It compares only letters and digits."
        }

        public var fields: [String]
        /// The message under a field, by its index.
        public var notes: [Int: String]
        /// Whether the dictation language has sentences; otherwise each word is said alone.
        public var hasSentences: Bool

        public init(fields: [String], notes: [Int: String] = [:], hasSentences: Bool = true) {
            self.fields = fields
            self.notes = notes
            self.hasSentences = hasSentences
        }

        public var sentence: String {
            Self.sentence
                + (hasSentences
                    ? " You'll read them aloud in two or three short sentences." : " You'll say each one aloud.")
        }

        public var canContinue: Bool {
            notes.isEmpty && fields.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
    }

    // MARK: Read

    public struct Piece: Equatable, Sendable {
        public var text: String
        /// One of the person's words, drawn heavier.
        public var isWord: Bool

        public init(_ text: String, isWord: Bool = false) {
            self.text = text
            self.isWord = isWord
        }
    }

    /// Why a take cannot start.
    public enum Block: Equatable, Sendable {
        case microphone(denied: Bool)
        case modelMissing
        case modelLoading
        case libraryClosed
        case dictating
        /// A take would end up in the meeting's recording.
        case meeting

        public var line: String {
            switch self {
            case .microphone(false): "Halo needs your microphone to listen."
            case .microphone(true): "Halo can't use your microphone. Turn it on in System Settings."
            case .modelMissing: "Halo's speech model isn't ready. Check it in Settings."
            case .modelLoading: "The speech model is getting ready. This can take a minute."
            case .libraryClosed: "Your library isn't open, so Halo can't save words right now."
            case .dictating: "Finish your dictation first."
            case .meeting: "A meeting is recording, and it would record this too. Stop the meeting first."
            }
        }

        /// It passes when something else ends, so it is a fact, not a warning.
        public var isWait: Bool { self == .modelLoading || self == .dictating || self == .meeting }

        /// The button that fixes it, when one can.
        public var actionTitle: String? {
            switch self {
            case .microphone(false): "Allow Microphone"
            case .microphone(true): "Open System Settings"
            case .modelMissing: "Show Models"
            case .modelLoading, .libraryClosed, .dictating, .meeting: nil
            }
        }
    }

    /// Why the last take was not used.
    public enum Problem: Equatable, Sendable, CaseIterable {
        case nothingHeard, tooLoud, interrupted, meeting, noInputDevice, failed

        public var line: String {
            switch self {
            case .nothingHeard: "Halo didn't hear anything. Check your microphone, then read it again."
            case .tooLoud: "That was too loud to use. Move back a little, then read it again."
            case .interrupted:
                "Your dictation took over, so Halo stopped listening here. Read it again when you're ready."
            case .meeting:
                "A meeting started recording, so Halo stopped listening here. Read it again after the meeting."
            case .noInputDevice: "No microphone is connected. Connect one, then press Start."
            case .failed: "Halo couldn't use that recording. Read it again."
            }
        }
    }

    public enum Stage: Equatable, Sendable {
        case ready
        case listening
        case writing
        case blocked(Block)
        case problem(Problem)
    }

    public struct Read: Equatable, Sendable {
        public static let startTitle = "Start"
        public static let stopTitle = "Stop"

        public var pieces: [Piece]
        /// 1-based, for "Sentence 1 of 3".
        public var number: Int
        public var count: Int
        public var isCheck: Bool
        public var stage: Stage
        /// Spellings just saved, named on the check's screen.
        public var saved: Int

        public init(
            pieces: [Piece], number: Int = 1, count: Int = 1, isCheck: Bool = false, stage: Stage, saved: Int = 0
        ) {
            self.pieces = pieces
            self.number = number
            self.count = count
            self.isCheck = isCheck
            self.stage = stage
            self.saved = saved
        }

        public var text: String { pieces.map(\.text).joined() }
        private var isWordAlone: Bool { pieces.count == 1 }

        public var title: String {
            if isCheck { return isWordAlone ? "Now say it to check" : "Now read this to check" }
            return isWordAlone ? "Say this word" : "Read this aloud"
        }

        public var progress: String? {
            if isCheck { return saved == 0 ? nil : "Saved \(WordCalibrationViewState.spellings(saved))" }
            return count > 1 ? "\(isWordAlone ? "Word" : "Sentence") \(number) of \(count)" : nil
        }

        public var line: String {
            switch stage {
            case .ready: "Press Start, then speak the way you normally do."
            case .listening: "Listening. Press Stop when you've finished."
            case .writing: "Working out what Halo heard."
            case .blocked(let block): block.line
            case .problem(let problem): problem.line
            }
        }
    }

    // MARK: Review

    public enum Result: Equatable, Sendable {
        case right
        /// Heard as something else; on by default.
        case misheard(String)
        /// Heard as everyday words; off by default.
        case common(String)
        /// A spelling the person removed before; off by default.
        case removed(String)
        case saved(String)
        case undone(String)
        case otherWord(String)
        case unreadable(String)
        case symbols(String)
        case tooLong(String)
        case unclear
        case missing
    }

    public struct Finding: Equatable, Sendable, Identifiable {
        public var id: String
        public var word: String
        public var result: Result
        public var isOn: Bool

        public init(id: String, word: String, result: Result, isOn: Bool = false) {
            self.id = id
            self.word = word
            self.result = result
            self.isOn = isOn
        }

        /// Whether the row has a checkbox.
        public var canSave: Bool {
            switch result {
            case .misheard, .common, .removed: true
            default: false
            }
        }

        public var line: String {
            switch result {
            case .right: "Heard correctly."
            case .misheard(let heard), .common(let heard): "Halo heard \u{201C}\(heard)\u{201D}."
            case .removed(let heard):
                "Halo heard \u{201C}\(heard)\u{201D}. You removed that spelling before, so it's off."
            case .saved(let heard): "Halo heard \u{201C}\(heard)\u{201D}. That spelling is already saved."
            case .undone(let heard):
                "Halo heard \u{201C}\(heard)\u{201D}. You undid this one before, so Halo won't save it."
            case .otherWord(let heard):
                "Halo heard \u{201C}\(heard)\u{201D}, which belongs to another word in your dictionary."
            case .unreadable(let heard):
                "Halo heard \u{201C}\(heard)\u{201D}. It can't correct words in this alphabet yet."
            case .symbols(let heard):
                "Halo heard \u{201C}\(heard)\u{201D}. Only the symbols differ, and a spelling can't fix that."
            case .tooLong(let heard):
                "Halo heard \u{201C}\(heard)\u{201D}. A spelling can be three words at most."
            case .unclear: "Halo couldn't tell what it heard here."
            case .missing: "Halo didn't hear this word."
            }
        }

        /// What turning on an ordinary word would do.
        public var risk: String? {
            guard case .common(let heard) = result else { return nil }
            let what = heard.contains(" ") ? "are everyday words or names" : "is an everyday word or name"
            return
                "\u{201C}\(heard)\u{201D} \(what). If you turn this on, Halo writes \(word) every time it hears \u{201C}\(heard)\u{201D}."
        }

        public var checkboxLabel: String {
            switch result {
            case .misheard(let heard), .common(let heard), .removed(let heard): "Write \(word) for \(heard)"
            default: word
            }
        }
    }

    public struct Review: Equatable, Sendable {
        public static let title = "What Halo heard"
        public static let againTitle = "Read Again"
        public static let failure = "Halo couldn't save that. Your dictionary is as it was."

        public var findings: [Finding]
        /// Words that are not in the dictionary yet; a save adds them.
        public var newWords: Int
        public var isSaving: Bool
        public var failed: Bool

        public init(findings: [Finding], newWords: Int = 0, isSaving: Bool = false, failed: Bool = false) {
            self.findings = findings
            self.newWords = newWords
            self.isSaving = isSaving
            self.failed = failed
        }

        public var chosen: Int { findings.count { $0.canSave && $0.isOn } }
        public var sentence: String {
            let added =
                newWords == 0
                ? ""
                : " Halo will also add \(newWords == 1 ? "1 new word" : "\(newWords) new words") to your dictionary."
            return finding + added
        }

        private var finding: String {
            if findings.contains(where: \.canSave) {
                return "Turn on the ones Halo should correct from now on."
            }
            if findings.allSatisfy({ $0.result == .right }) {
                return findings.count == 1 ? "Halo already hears this right." : "Halo already hears these right."
            }
            if findings.contains(where: { $0.result == .unclear || $0.result == .missing }) {
                return "Halo didn't catch everything. You can read it again."
            }
            return "There is nothing new to correct."
        }

        /// Save names what it saves; with nothing to save it is Done.
        public var primaryTitle: String {
            if chosen > 0 { return "Save \(WordCalibrationViewState.spellings(chosen).capitalized)" }
            if newWords > 0 { return "Add \(WordCalibrationViewState.words(newWords).capitalized)" }
            return "Done"
        }
    }

    // MARK: Outcome

    public struct Checked: Equatable, Sendable, Identifiable {
        public var word: String
        public var isRight: Bool
        public var id: String { word }

        public init(word: String, isRight: Bool) {
            self.word = word
            self.isRight = isRight
        }
    }

    public struct Outcome: Equatable, Sendable {
        public static let tryTitle = "Try Another Take"
        public static let boostingLine =
            "Halo can also listen for how your words sound. That needs an optional download in Settings."
        public static let boostingTitle = "Show in Settings"

        public var checked: [Checked]
        /// What Halo wrote for the whole sentence.
        public var wrote: String
        /// Saved words this check did not read.
        public var unchecked: Int
        public var offersBoosting: Bool

        public init(checked: [Checked], wrote: String, unchecked: Int = 0, offersBoosting: Bool = false) {
            self.checked = checked
            self.wrote = wrote
            self.unchecked = unchecked
            self.offersBoosting = offersBoosting
        }

        public var wrong: [String] { checked.filter { !$0.isRight }.map(\.word) }

        public var title: String {
            switch wrong.count {
            case 0: "That came out right"
            case 1: "\(wrong[0]) is still wrong"
            default: "These are still wrong"
            }
        }

        public var sentence: String {
            if wrong.isEmpty {
                return unchecked == 0
                    ? "Halo wrote what you said."
                    : "Halo wrote what you said. \(WordCalibrationViewState.words(unchecked)) still to check."
            }
            return "What you saved did not fix it this time. Another take may show Halo a different mishearing."
        }

        public var checkMoreTitle: String { "Check \(WordCalibrationViewState.words(unchecked).capitalized)" }
    }

    // MARK: Finish

    public enum Finish: Equatable, Sendable {
        case added(Int)
        case undone
        /// The newest saves were taken back, an earlier one was not.
        case undonePartly
        case undoFailed

        public var title: String {
            switch self {
            case .added(let count): "\(WordCalibrationViewState.words(count)) added"
            case .undone: "Undone"
            case .undonePartly: "Halo undid only part of it"
            case .undoFailed: "Halo couldn't undo that"
            }
        }

        public var sentence: String {
            switch self {
            case .added: "You can change them any time in Settings \u{203A} Dictionary."
            case .undone:
                "Halo took back what you saved here and won't learn those spellings again. You can still add one yourself in Settings \u{203A} Dictionary."
            case .undonePartly:
                "Halo took back what you saved last, but not what you saved before it. That is still in Settings \u{203A} Dictionary, where you can change it."
            case .undoFailed:
                "Something you saved here is still in Settings \u{203A} Dictionary, where you can change it."
            }
        }
    }

    public static let windowTitle = "Teach Halo Your Words"
    public static let undoTitle = "Undo"
    public static let doneTitle = "Done"
    public static let privacyLine = "Your voice stays on this Mac. Halo doesn't keep the recording."

    public var screen: Screen

    public init(_ screen: Screen) {
        self.screen = screen
    }

    static func spellings(_ count: Int) -> String { count == 1 ? "1 spelling" : "\(count) spellings" }
    static func words(_ count: Int) -> String { count == 1 ? "1 word" : "\(count) words" }

    /// What VoiceOver hears when the screen or a take's stage changes.
    public var announcement: String {
        switch screen {
        case .words: ""
        case .read(let read):
            switch read.stage {
            case .ready: [read.progress, read.title, read.text].compactMap(\.self).joined(separator: ". ")
            case .listening, .writing: ""
            case .blocked, .problem: read.line
            }
        case .review(let review):
            ([Review.title] + review.findings.map { "\($0.word). \($0.line)" }
                + (review.failed ? [Review.failure] : [])).joined(separator: " ")
        case .outcome(let outcome): "\(outcome.title). \(outcome.sentence) Halo wrote: \(outcome.wrote)"
        case .finish(let finish): "\(finish.title). \(finish.sentence)"
        }
    }
}

/// What the window's controls do.
public struct WordCalibrationActions {
    public var setField: @MainActor (Int, String) -> Void
    public var begin: @MainActor () -> Void
    /// Start or Done on a read screen.
    public var toggleTake: @MainActor () -> Void
    /// Esc while listening.
    public var cancelTake: @MainActor () -> Void
    public var fixBlock: @MainActor () -> Void
    public var setOn: @MainActor (_ id: String, _ isOn: Bool) -> Void
    public var save: @MainActor () -> Void
    public var readAgain: @MainActor () -> Void
    public var undo: @MainActor () -> Void
    public var tryAnother: @MainActor () -> Void
    public var checkMore: @MainActor () -> Void
    public var showBoosting: @MainActor () -> Void
    public var close: @MainActor () -> Void
    /// The capture's live level in dBFS.
    public var level: @MainActor () -> Double

    public init(
        setField: @escaping @MainActor (Int, String) -> Void = { _, _ in },
        begin: @escaping @MainActor () -> Void = {}, toggleTake: @escaping @MainActor () -> Void = {},
        cancelTake: @escaping @MainActor () -> Void = {}, fixBlock: @escaping @MainActor () -> Void = {},
        setOn: @escaping @MainActor (String, Bool) -> Void = { _, _ in }, save: @escaping @MainActor () -> Void = {},
        readAgain: @escaping @MainActor () -> Void = {}, undo: @escaping @MainActor () -> Void = {},
        tryAnother: @escaping @MainActor () -> Void = {}, checkMore: @escaping @MainActor () -> Void = {},
        showBoosting: @escaping @MainActor () -> Void = {}, close: @escaping @MainActor () -> Void = {},
        level: @escaping @MainActor () -> Double = { -100 }
    ) {
        self.setField = setField
        self.begin = begin
        self.toggleTake = toggleTake
        self.cancelTake = cancelTake
        self.fixBlock = fixBlock
        self.setOn = setOn
        self.save = save
        self.readAgain = readAgain
        self.undo = undo
        self.tryAnother = tryAnother
        self.checkMore = checkMore
        self.showBoosting = showBoosting
        self.close = close
        self.level = level
    }
}
