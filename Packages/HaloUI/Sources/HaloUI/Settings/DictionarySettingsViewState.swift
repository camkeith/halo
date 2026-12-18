import Foundation
import HaloCore

/// What the Settings window's Dictionary pane shows (add-personalization D16), as values with every string the pane
/// reads. The App maps the library's rows into it, with each row's search keys and the search text's key already
/// folded (`TermFold.key`), so `HaloUI` needs no package.
public struct DictionarySettingsViewState: Sendable, Equatable {
    /// The segmented filter.
    public enum Filter: String, Sendable, Equatable, CaseIterable, Identifiable {
        case all, learned

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .all: "All"
            case .learned: "Learned"
            }
        }
    }

    /// Where an entry came from, as the Added column reads in All.
    public enum Source: String, Sendable, Equatable {
        case manual, learned, imported

        public var title: String {
            switch self {
            case .manual: "Added by you"
            case .learned: "Learned"
            case .imported: "Imported"
            }
        }
    }

    /// How Halo learned a word (D11 to D13).
    public enum LearnedPath: String, Sendable, Equatable {
        case correction, field, teach
    }

    /// When and how an entry was learned; nil for an entry with nothing learned.
    public struct Learned: Sendable, Equatable {
        public var date: Date
        /// Nil for a learned casing or accent fix, which keeps no spelling to say how.
        public var path: LearnedPath?

        public init(date: Date, path: LearnedPath?) {
            self.date = date
            self.path = path
        }
    }

    /// One dictionary entry.
    public struct Row: Sendable, Equatable, Identifiable {
        public var id: String
        public var word: String
        public var aliases: [String]
        public var starred: Bool
        public var source: Source
        public var learned: Learned?
        public var uses: Int
        /// When the entry was added, for the Added column's sort.
        public var addedAt: Date
        /// The folded keys of the word and of each alias.
        public var searchKeys: [String]
        /// A manual alias that is a common word: Halo writes the word every time it hears it (D5).
        public var commonAlias: String?

        public init(
            id: String, word: String, aliases: [String] = [], starred: Bool = false, source: Source = .manual,
            learned: Learned? = nil, uses: Int = 0, addedAt: Date = .distantPast, searchKeys: [String] = [],
            commonAlias: String? = nil
        ) {
            self.id = id
            self.word = word
            self.aliases = aliases
            self.starred = starred
            self.source = source
            self.learned = learned
            self.uses = uses
            self.addedAt = addedAt
            self.searchKeys = searchKeys
            self.commonAlias = commonAlias
        }

        /// The Sounds like column.
        public var soundsLike: String { aliases.joined(separator: ", ") }

        /// The inline note under a row whose manual alias is a common word.
        public var commonAliasNote: String? {
            commonAlias.map { "Halo will write “\(word)” every time you say “\($0)”." }
        }
    }

    /// A pair seen once in the same field, waiting for a second sighting or the user's Add (D12).
    public struct Suggestion: Sendable, Equatable, Identifiable {
        public var id: String
        public var wrong: String
        public var right: String
        public var count: Int
        public var searchKeys: [String]

        public init(id: String, wrong: String, right: String, count: Int = 1, searchKeys: [String] = []) {
            self.id = id
            self.wrong = wrong
            self.right = right
            self.count = count
            self.searchKeys = searchKeys
        }

        /// "cube cuttle → kubectl"
        public var pair: String { "\(wrong) → \(right)" }

        /// "seen once", "seen 3 times"
        public var seen: String { count == 1 ? "seen once" : "seen \(count) times" }

        /// "cube cuttle → kubectl, seen once": the row as one line, which VoiceOver reads.
        public var title: String { "\(pair), \(seen)" }
    }

    /// The word-boosting model, from the model store and the speech service.
    public enum Boosting: Sendable, Equatable {
        case missing
        case downloading(percent: Int)
        case checking
        case downloadFailed(DownloadFailure)
        /// Downloaded; the speech service is loading it.
        case starting
        case ready
        /// The speech service could not load it.
        case serviceFailed
    }

    /// Why a download of the boosting model stopped, from the model store's failure.
    public enum DownloadFailure: Sendable, Equatable {
        case offline
        /// Hugging Face could not be reached, or the transfer broke off.
        case network
        /// Not enough space on this Mac.
        case space
        /// The download could not be saved.
        case fileSystem
        /// A file failed its size or SHA-256 check.
        case integrity
    }

    /// The footer's one action.
    public enum BoostingAction: String, Sendable, Equatable {
        case download, downloadAgain, cancel

        public var title: String {
            switch self {
            case .download: "Download"
            case .downloadAgain: "Download again"
            case .cancel: "Cancel"
            }
        }
    }

    public var rows: [Row]
    public var suggestions: [Suggestion]
    public var filter: Filter
    /// The search field's text.
    public var search: String
    /// `search` folded the way the rows' keys are; empty shows every row.
    public var searchKey: String
    public var boosting: Boosting
    /// The boosting model's download size in bytes.
    public var boostingBytes: Int64
    /// The entry an Add or edit duplicated, by its word; the row is selected and the message shows under the new row.
    public var duplicate: Row?
    /// The import waiting for its confirmation.
    public var pendingImport: ImportSummary?
    /// A write that failed, in words.
    public var failure: String?
    /// For the Learned filter's dates.
    public var now: Date
    public var calendar: Calendar
    /// The library is not open (locked, or still opening): the pane says so and offers no edit.
    public var locked: Bool

    public init(
        rows: [Row] = [], suggestions: [Suggestion] = [], filter: Filter = .all, search: String = "",
        searchKey: String = "", boosting: Boosting = .missing, boostingBytes: Int64 = 102_802_455,
        duplicate: Row? = nil, pendingImport: ImportSummary? = nil,
        failure: String? = nil, now: Date = Date(), calendar: Calendar = .current, locked: Bool = false
    ) {
        self.rows = rows
        self.suggestions = suggestions
        self.filter = filter
        self.search = search
        self.searchKey = searchKey
        self.boosting = boosting
        self.boostingBytes = boostingBytes
        self.duplicate = duplicate
        self.pendingImport = pendingImport
        self.failure = failure
        self.now = now
        self.calendar = calendar
        self.locked = locked
    }

    // MARK: Header

    public static let headerLine = "Halo spells these words your way, on this Mac."
    public static let searchPrompt = "Search"
    public static let addTitle = "Add Word"
    public static let importTitle = "Import…"
    public static let moreTitle = "More"
    public static let clearLearnedTitle = "Clear Learned Words…"
    public static let deleteAllTitle = "Delete All Words…"
    public static let clearLearnedConfirmTitle = "Clear Learned Words"
    public static let deleteAllConfirmTitle = "Delete All Words"
    public static let clearLearnedConfirm =
        "Move the words and spellings Halo learned, and its suggestions, to Trash? Words you added stay. "
        + "Trash keeps them for 30 days, and you can put them back."
    public static let deleteAllConfirm =
        "Move every word in your dictionary, with its spellings and suggestions, to Trash? "
        + "Trash keeps them for 30 days, and you can put them back."

    // MARK: Table

    public static let starTitle = "Star"
    public static let starHint = "Starred words are listened for first."
    public static let wordTitle = "Word"
    public static let soundsLikeTitle = "Sounds like"
    public static let addedTitle = "Added"
    public static let usedTitle = "Used"
    public static let suggestionsTitle = "Suggestions"
    public static let suggestionAddTitle = "Add"
    public static let dismissTitle = "Dismiss"
    public static let removeTitle = "Remove"
    public static let editTitle = "Edit"
    public static let teachTitle = "Teach Halo Your Words…"
    public static let teachShortTitle = "Teach…"
    public static let sayItTitle = "Say It…"
    public static let wordPlaceholder = "Word or phrase"
    public static let soundsLikePlaceholder = "Optional"
    public static let saveTitle = "Save"
    public static let cancelTitle = "Cancel"
    public static let removeSelectedTitle = "Remove Selected Words"
    public static let learnedSectionTitle = "Learned words"

    /// "Suggestions (2)": the Learned filter's section header above the fixes Halo has seen once.
    public var suggestionsHeader: String { "\(Self.suggestionsTitle) (\(visibleSuggestions.count))" }

    /// VoiceOver's label for a suggestion's Add: "Add Neil for Neal".
    public static func addSuggestionLabel(_ suggestion: Suggestion) -> String {
        "Add \(suggestion.right) for \(suggestion.wrong)"
    }

    /// VoiceOver's label for a suggestion's Dismiss.
    public static func dismissSuggestionLabel(_ suggestion: Suggestion) -> String {
        "Dismiss \(suggestion.pair)"
    }

    /// "Already in your dictionary as “pgvector”."
    public var duplicateMessage: String? {
        duplicate.map { "Already in your dictionary as “\($0.word)”." }
    }

    /// The entries the filter and the search show: in All, by use, most used first; in Learned, the learned entries,
    /// newest first.
    public var visibleRows: [Row] {
        let matching = rows.filter { matches($0.searchKeys) }
        switch filter {
        case .all:
            return matching.sorted { lhs, rhs in
                if lhs.uses != rhs.uses { return lhs.uses > rhs.uses }
                return lhs.word.localizedStandardCompare(rhs.word) == .orderedAscending
            }
        case .learned:
            return matching.filter { $0.learned != nil }.sorted { lhs, rhs in
                let left = lhs.learned?.date ?? .distantPast
                let right = rhs.learned?.date ?? .distantPast
                if left != right { return left > right }
                return lhs.word.localizedStandardCompare(rhs.word) == .orderedAscending
            }
        }
    }

    /// The suggestions, shown first in Learned only.
    public var visibleSuggestions: [Suggestion] {
        filter == .learned ? suggestions.filter { matches($0.searchKeys) } : []
    }

    private func matches(_ keys: [String]) -> Bool {
        searchKey.isEmpty || keys.contains { $0.contains(searchKey) }
    }

    /// The Added column: the source in All; in Learned, when and how ("Today, from a correction").
    public func addedText(_ row: Row) -> String {
        guard filter == .learned, let learned = row.learned else { return row.source.title }
        let day = dayText(learned.date)
        switch learned.path {
        case .correction: return "\(day), from a correction"
        case .field: return "\(day), from the same field"
        case .teach: return "From Teach Halo"
        case nil: return day
        }
    }

    private func dayText(_ date: Date) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return "Yesterday"
        }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        style.locale = calendar.locale ?? .current
        return date.formatted(style)
    }

    /// The Used column.
    public func usesText(_ row: Row) -> String { "\(row.uses)" }

    /// VoiceOver's label for a row.
    public func accessibilityLabel(_ row: Row) -> String {
        var parts = [row.word]
        if row.starred { parts.append("starred") }
        if !row.aliases.isEmpty { parts.append("sounds like \(row.soundsLike)") }
        parts.append(addedText(row))
        parts.append(row.uses == 1 ? "used once" : "used \(row.uses) times")
        return parts.joined(separator: ", ")
    }

    // MARK: Empty state

    public static let emptyTitle = "Teach Halo your words."
    public static let emptySentence = "Halo spells the names and terms you add here, in every app."
    public static let emptyFootnote =
        "You can also select a word in any app and choose Services › Add to Halo Dictionary."

    /// No entry and no suggestion: the pane shows the empty state under its header.
    public var isEmpty: Bool { rows.isEmpty && suggestions.isEmpty }

    public static let lockedTitle = "The library is locked."
    public static let lockedSentence =
        "Halo can't open its encrypted library on this Mac, so your dictionary can't be shown or changed right now."
    public static let clearSearchTitle = "Clear Search"
    public static let noMatchesSentence = "Check the spelling, or clear the search to see every word."
    public static let learnedEmptyTitle = "Nothing learned yet."
    public static let learnedEmptySentence =
        HaloEdition.isAppStore
        ? "Halo learns a spelling when you correct a dictation in Dictations or use Teach Halo."
        : "Halo learns a spelling when you correct a dictation in Dictations, use Teach Halo, or fix the same word "
            + "twice in a field it typed into."
    public static let learnedEmptyFootnote = "Learn from my corrections is in Settings \u{203A} Dictation."

    /// "No words match “pgvector”."
    public var noMatchesTitle: String { "No words match \u{201C}\(search)\u{201D}." }

    /// All with no entry yet but suggestions waiting: "Halo has 2 suggestions for you."
    public var suggestionsWaitingTitle: String {
        suggestions.count == 1 ? "Halo has a suggestion for you." : "Halo has \(suggestions.count) suggestions for you."
    }
    public static let suggestionsWaitingSentence =
        "Halo saw you fix a word once. Add it to your dictionary or dismiss it under Learned."
    public static let showSuggestionsTitle = "Show Suggestions"

    /// What the table area shows.
    public enum Content: Sendable, Equatable {
        case locked, empty, table
        /// The search finds no word or suggestion.
        case noMatches
        /// The Learned filter with nothing learned and no suggestion.
        case learnedEmpty
        /// All with no entry and no search, while suggestions wait under Learned.
        case suggestionsWaiting
    }

    public var content: Content {
        if locked { return .locked }
        if isEmpty { return .empty }
        if visibleRows.isEmpty && visibleSuggestions.isEmpty {
            guard searchKey.isEmpty else { return .noMatches }
            // With no search, All is empty only when every item is a suggestion, which Learned shows.
            return filter == .learned ? .learnedEmpty : .suggestionsWaiting
        }
        return .table
    }

    // MARK: Footer

    /// The footer shows once the dictionary has an entry.
    public var showsFooter: Bool { !rows.isEmpty && !locked }

    public static let boostingTitle = "Word boosting"

    /// The boosting line for the model's state.
    public var boostingLine: String {
        switch boosting {
        case .missing:
            let megabytes = Int((Double(boostingBytes) / 1_000_000).rounded())
            return "Halo can also listen for these words while it transcribes, with a \(megabytes) MB model from "
                + "Hugging Face. Downloading leaves this Mac."
        case .downloading: return "Downloading from Hugging Face."
        case .checking: return "Checking the download."
        case .downloadFailed(let reason):
            let megabytes = Int((Double(boostingBytes) / 1_000_000).rounded())
            let why =
                switch reason {
                case .offline: ModelDownloadCopy.offlineLine
                case .network: "Halo couldn't reach Hugging Face."
                case .space: "This Mac doesn't have room for the \(megabytes) MB model."
                case .fileSystem: "Halo couldn't save the download."
                case .integrity: "The download did not pass its check."
                }
            return why + " Downloading again from Hugging Face leaves this Mac."
        case .starting: return "Starting on this Mac."
        case .ready: return "Listens for up to 50 of these words in English dictation."
        case .serviceFailed:
            return "Word boosting could not start. Spelling still applies."
        }
    }

    /// The download's progress from 0 to 1 while it downloads, for the footer's bar.
    public var boostingProgress: Double? {
        if case .downloading(let percent) = boosting { return Double(percent) / 100 }
        return nil
    }

    /// "42%" in Martian Mono beside the bar.
    public var boostingPercentText: String? {
        if case .downloading(let percent) = boosting { return "\(percent)%" }
        return nil
    }

    public var boostingAction: BoostingAction? {
        switch boosting {
        case .missing: .download
        case .downloadFailed: .downloadAgain
        case .downloading: .cancel
        case .checking, .starting, .ready, .serviceFailed: nil
        }
    }

    public var boostingStatus: HealthStatus {
        switch boosting {
        case .ready: .ready
        case .downloadFailed, .serviceFailed: .attention
        case .missing, .downloading, .checking, .starting: .info
        }
    }
}

/// An import waiting for its confirmation (D15), with the counts the sheet states.
public struct ImportSummary: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case words, snippets
    }

    /// Binds the presented confirmation to this preview, including when two files have identical counts.
    public let confirmationID: UUID
    public var kind: Kind
    /// The words or snippets Import adds.
    public var adding: Int
    /// The "sounds like" spellings Import adds; a spelling of a new word also counts that word in `adding`.
    public var spellings: Int
    public var duplicates: Int
    public var tooLong: Int
    public var empty: Int
    /// Snippet triggers left out because they start or end with punctuation (";email").
    public var typedShortcuts: Int
    /// Rows past the first 1,000, left out.
    public var overLimit: Int

    public init(
        kind: Kind, adding: Int, spellings: Int = 0, duplicates: Int = 0, tooLong: Int = 0, empty: Int = 0,
        typedShortcuts: Int = 0, overLimit: Int = 0
    ) {
        confirmationID = UUID()
        self.kind = kind
        self.adding = adding
        self.spellings = spellings
        self.duplicates = duplicates
        self.tooLong = tooLong
        self.empty = empty
        self.typedShortcuts = typedShortcuts
        self.overLimit = overLimit
    }

    public static let importTitle = "Import"
    public static let refusedTitle = "Halo can't import this file."

    /// "Import 212 words.", "Import 2 words and 1 sounds-like spelling." or, with nothing new, "Nothing new to import."
    public var title: String {
        guard canImport else { return "Nothing new to import." }
        var parts: [String] = []
        if adding > 0 {
            let noun =
                switch kind {
                case .words: adding == 1 ? "word" : "words"
                case .snippets: adding == 1 ? "snippet" : "snippets"
                }
            parts.append("\(Self.number(adding)) \(noun)")
        }
        if spellings > 0 {
            parts.append("\(Self.number(spellings)) sounds-like \(spellings == 1 ? "spelling" : "spellings")")
        }
        return "Import \(parts.joined(separator: " and "))."
    }

    /// "3 are already in your dictionary; 1 is longer than 60 characters." with the over-limit sentence after it.
    public var message: String {
        var reasons: [String] = []
        let place = kind == .words ? "your dictionary" : "your snippets"
        if duplicates > 0 { reasons.append("\(Self.count(duplicates)) already in \(place)") }
        if tooLong > 0 {
            let limit = kind == .words ? "longer than 60 characters" : "too long"
            reasons.append("\(Self.count(tooLong)) \(limit)")
        }
        if empty > 0 { reasons.append("\(Self.count(empty)) empty") }
        if typedShortcuts > 0 {
            reasons.append(
                typedShortcuts == 1
                    ? "1 is a typed shortcut that starts or ends with punctuation"
                    : "\(Self.number(typedShortcuts)) are typed shortcuts that start or end with punctuation")
        }
        var sentences: [String] = []
        if !reasons.isEmpty { sentences.append(reasons.joined(separator: "; ") + ".") }
        if typedShortcuts > 0 {
            let pronoun = typedShortcuts == 1 ? "it" : "they"
            sentences.append("Halo hears words, not punctuation, so \(pronoun) would expand ordinary speech.")
        }
        if overLimit > 0 {
            let rows = overLimit == 1 ? "1 row was" : "\(Self.number(overLimit)) rows were"
            sentences.append("Halo imports up to 1,000 at a time. \(rows) left out; import the file again to add them.")
        }
        return sentences.joined(separator: " ")
    }

    public var canImport: Bool { adding > 0 || spellings > 0 }

    /// "1 is", "3 are".
    private static func count(_ value: Int) -> String {
        value == 1 ? "1 is" : "\(number(value)) are"
    }

    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }
}

/// The Dictionary pane's actions; defaults do nothing, for fixtures. Each write is one journaled change set that the
/// App registers with the window's undo manager.
public struct DictionarySettingsActions: Sendable {
    /// Adds a word with its sounds-like spellings; true when it was written, false for a duplicate or a failure.
    public var add:
        @MainActor @Sendable (_ word: String, _ aliases: [String], _ editorIsOpen: @MainActor () -> Bool) async -> Bool
    /// Changes an entry's word and sounds-like spellings; true when it was written or nothing changed.
    public var edit:
        @MainActor @Sendable (_ id: String, _ word: String, _ aliases: [String], _ editorIsOpen: @MainActor () -> Bool)
            async -> Bool
    public var setStarred: @MainActor @Sendable (_ id: String, _ starred: Bool) -> Void
    public var remove: @MainActor @Sendable (_ ids: [String]) -> Void
    public var setFilter: @MainActor @Sendable (DictionarySettingsViewState.Filter) -> Void
    public var setSearch: @MainActor @Sendable (String) -> Void
    /// Clears the duplicate message (the new row was cancelled or changed).
    public var clearDuplicate: @MainActor @Sendable () -> Void
    /// Opens the file panel; the App parses the file and retains a positive preview until confirmed.
    public var chooseImport: @MainActor @Sendable () -> Void
    public var confirmImport: @MainActor @Sendable (UUID) -> Void
    public var cancelImport: @MainActor @Sendable (UUID) -> Void
    public var clearLearned: @MainActor @Sendable () -> Void
    public var deleteAll: @MainActor @Sendable () -> Void
    public var addSuggestion: @MainActor @Sendable (String) -> Void
    public var dismissSuggestion: @MainActor @Sendable (String) -> Void
    public var downloadBoosting: @MainActor @Sendable () -> Void
    public var cancelBoosting: @MainActor @Sendable () -> Void
    public var dismissFailure: @MainActor @Sendable () -> Void
    /// Opens Teach Halo Your Words (add-word-calibration).
    public var teachWords: @MainActor @Sendable () -> Void
    /// Opens it for one entry.
    public var sayIt: @MainActor @Sendable (_ id: String) -> Void

    public init(
        add: @escaping @MainActor @Sendable (String, [String], @MainActor () -> Bool) async -> Bool = { _, _, _ in true
        },
        edit: @escaping @MainActor @Sendable (String, String, [String], @MainActor () -> Bool) async -> Bool = {
            _, _, _, _ in true
        },
        setStarred: @escaping @MainActor @Sendable (String, Bool) -> Void = { _, _ in },
        remove: @escaping @MainActor @Sendable ([String]) -> Void = { _ in },
        setFilter: @escaping @MainActor @Sendable (DictionarySettingsViewState.Filter) -> Void = { _ in },
        setSearch: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        clearDuplicate: @escaping @MainActor @Sendable () -> Void = {},
        chooseImport: @escaping @MainActor @Sendable () -> Void = {},
        confirmImport: @escaping @MainActor @Sendable (UUID) -> Void = { _ in },
        cancelImport: @escaping @MainActor @Sendable (UUID) -> Void = { _ in },
        clearLearned: @escaping @MainActor @Sendable () -> Void = {},
        deleteAll: @escaping @MainActor @Sendable () -> Void = {},
        addSuggestion: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        dismissSuggestion: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        downloadBoosting: @escaping @MainActor @Sendable () -> Void = {},
        cancelBoosting: @escaping @MainActor @Sendable () -> Void = {},
        dismissFailure: @escaping @MainActor @Sendable () -> Void = {},
        teachWords: @escaping @MainActor @Sendable () -> Void = {},
        sayIt: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) {
        self.add = add
        self.edit = edit
        self.setStarred = setStarred
        self.remove = remove
        self.setFilter = setFilter
        self.setSearch = setSearch
        self.clearDuplicate = clearDuplicate
        self.chooseImport = chooseImport
        self.confirmImport = confirmImport
        self.cancelImport = cancelImport
        self.clearLearned = clearLearned
        self.deleteAll = deleteAll
        self.addSuggestion = addSuggestion
        self.dismissSuggestion = dismissSuggestion
        self.downloadBoosting = downloadBoosting
        self.cancelBoosting = cancelBoosting
        self.dismissFailure = dismissFailure
        self.teachWords = teachWords
        self.sayIt = sayIt
    }
}
