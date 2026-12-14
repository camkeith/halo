import Foundation

/// What the Settings window's Snippets pane shows (add-personalization D14, D16), as values with every string the
/// pane reads. The App maps the library's snippets into it with their `SnippetFold.key` search keys; the edit sheet
/// takes the App's key and preview functions, so `HaloUI` needs no package.
public struct SnippetsSettingsViewState: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public var id: String
        public var trigger: String
        public var expansion: String
        public var uses: Int
        /// The folded keys of the trigger and of the expansion's text.
        public var searchKeys: [String]

        public init(id: String, trigger: String, expansion: String, uses: Int = 0, searchKeys: [String] = []) {
            self.id = id
            self.trigger = trigger
            self.expansion = expansion
            self.uses = uses
            self.searchKeys = searchKeys
        }

        /// The Expansion column: the first line, with an ellipsis when more lines follow.
        public var firstLine: String {
            let lines = expansion.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let first = String(lines.first ?? "")
            return lines.count > 1 ? first + " \u{2026}" : first
        }

        /// The Expansion column's one-line forms, longest first: `firstLine`, then the first line cut at each word
        /// boundary with "…". The column draws the first that fits, so a cut never splits a word; the tooltip and
        /// VoiceOver have the whole expansion.
        public var expansionCuts: [String] {
            let line = (expansion.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                .prefix(Self.longestCut)
            var cuts = [firstLine]
            for end in line.indices.reversed() where line[end].isWhitespace {
                let kept = line[..<end].trimmingCharacters(in: .whitespaces)
                guard !kept.isEmpty else { continue }
                let cut = kept + "\u{2026}"
                if cut != cuts.last { cuts.append(cut) }
            }
            return cuts
        }

        /// Cuts are made within this many characters; a wider column shows the first line in full anyway.
        static let longestCut = 240
    }

    public var rows: [Row]
    public var search: String
    public var searchKey: String
    /// The import waiting for its confirmation.
    public var pendingImport: ImportSummary?
    public var importRefusal: ImportRefusal?
    public var failure: String?
    /// The library is not open (locked, or still opening): the pane says so and offers no edit.
    public var locked: Bool

    public init(
        rows: [Row] = [], search: String = "", searchKey: String = "", pendingImport: ImportSummary? = nil,
        importRefusal: ImportRefusal? = nil, failure: String? = nil, locked: Bool = false
    ) {
        self.rows = rows
        self.search = search
        self.searchKey = searchKey
        self.pendingImport = pendingImport
        self.importRefusal = importRefusal
        self.failure = failure
        self.locked = locked
    }

    public static let headerLine = "Say a phrase, and Halo types the text you saved."
    public static let searchPrompt = "Search"
    public static let addTitle = "Add Snippet"
    public static let importTitle = "Import…"
    public static let triggerTitle = "Trigger"
    public static let expansionTitle = "Expansion"
    public static let usedTitle = "Used"
    public static let editTitle = "Edit…"
    public static let removeTitle = "Remove"
    public static let removeSelectedTitle = "Remove Selected Snippets"
    public static let lockedTitle = "The library is locked."
    public static let lockedSentence =
        "Halo can't open its encrypted library on this Mac, so your snippets can't be shown or changed right now."
    public static let clearSearchTitle = "Clear Search"
    public static let noMatchesSentence = "Check the spelling, or clear the search to see every snippet."
    public static let footnote =
        "Snippets work in every app and language. In terminals they're pasted on one line and never run."

    public static let emptyTitle = "Say it once, type it always."
    public static let emptySentence =
        "Save text you type often, like an address or a link, and say a short phrase to insert it."

    public var isEmpty: Bool { rows.isEmpty }

    /// "No snippets match “addr”."
    public var noMatchesTitle: String { "No snippets match \u{201C}\(search)\u{201D}." }

    /// What the table area shows.
    public enum Content: Sendable, Equatable {
        case locked, empty, noMatches, table
    }

    public var content: Content {
        if locked { return .locked }
        if isEmpty { return .empty }
        return visibleRows.isEmpty ? .noMatches : .table
    }

    /// The snippets the search shows, most used first, then by trigger.
    public var visibleRows: [Row] {
        rows.filter { searchKey.isEmpty || $0.searchKeys.contains { $0.contains(searchKey) } }.sorted { lhs, rhs in
            if lhs.uses != rhs.uses { return lhs.uses > rhs.uses }
            return lhs.trigger.localizedStandardCompare(rhs.trigger) == .orderedAscending
        }
    }
}

/// The Add and Edit sheet (D16): the trigger with a live duplicate check through `triggerKey` (the store's own key,
/// so both agree), the expansion with its character count, and the preview line from `preview`.
public struct SnippetEditorState: Sendable {
    /// The edited snippet's id; nil for Add.
    public var id: String?
    public var trigger: String
    public var expansion: String
    /// The keys of every other snippet's trigger.
    public var takenKeys: Set<String>
    public var triggerKey: @Sendable (String) -> String
    public var preview: @Sendable (String) -> String

    public init(
        id: String? = nil, trigger: String = "", expansion: String = "", takenKeys: Set<String> = [],
        triggerKey: @escaping @Sendable (String) -> String, preview: @escaping @Sendable (String) -> String
    ) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
        self.takenKeys = takenKeys
        self.triggerKey = triggerKey
        self.preview = preview
    }

    public static let maximumTrigger = 60
    public static let maximumExpansion = 4_000

    public static let addTitle = "New Snippet"
    public static let editTitle = "Edit Snippet"
    public static let triggerTitle = "Say"
    public static let triggerPrompt = "my address"
    public static let expansionTitle = "Halo types"
    public static let insertVariableTitle = "Insert Variable"
    public static let saveTitle = "Save"
    public static let deleteTitle = "Delete Snippet"
    public static let cancelTitle = "Cancel"
    public static let duplicateMessage = "Another snippet uses this phrase."
    public static let noLetterMessage = "A trigger needs at least one letter or digit."
    public static let edgePunctuationMessage =
        "A trigger can't start or end with punctuation. Halo hears words, not punctuation."
    public static let triggerTooLongMessage = "A trigger can be up to 60 characters."

    /// The Insert Variable menu's items and what each inserts.
    public enum Variable: String, Sendable, CaseIterable, Identifiable {
        case date, time, clipboard

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .date: "Date"
            case .time: "Time"
            case .clipboard: "Clipboard"
            }
        }

        public var token: String { "{\(rawValue)}" }
    }

    public var title: String { id == nil ? Self.addTitle : Self.editTitle }

    /// The message under the trigger, or nil while it is fine or still empty.
    public var triggerMessage: String? {
        guard !trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if trigger.count > Self.maximumTrigger { return Self.triggerTooLongMessage }
        let key = triggerKey(trigger)
        if key.isEmpty { return Self.noLetterMessage }
        if hasEdgePunctuation { return Self.edgePunctuationMessage }
        if takenKeys.contains(key) { return Self.duplicateMessage }
        return nil
    }

    /// The trigger starts with a character `triggerKey` drops, or ends with one other than sentence punctuation, like
    /// a typed shortcut (";email", "C++"), which would match the bare word in ordinary speech (the same rule as
    /// `SnippetFold.hasEdgePunctuation`).
    private var hasEdgePunctuation: Bool {
        let trimmed = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, let last = trimmed.last else { return false }
        return triggerKey(String(first)).isEmpty || (triggerKey(String(last)).isEmpty && !".!?,".contains(last))
    }

    /// "12 / 4,000"; past the limit it shows the overflow ("4,001 / 4,000").
    public var countText: String {
        "\(ImportSummary.number(expansion.count)) / \(ImportSummary.number(Self.maximumExpansion))"
    }

    public var expansionTooLong: Bool { expansion.count > Self.maximumExpansion }

    /// "1 character over the limit." when the expansion is too long.
    public var overflowMessage: String? {
        let over = expansion.count - Self.maximumExpansion
        guard over > 0 else { return nil }
        return over == 1 ? "1 character over the limit." : "\(ImportSummary.number(over)) characters over the limit."
    }

    /// "Today it would type: …", nil with an empty expansion.
    public var previewLine: String? {
        guard !expansion.isEmpty else { return nil }
        return "Today it would type: \(preview(expansion))"
    }

    public var canSave: Bool {
        !trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && triggerMessage == nil
            && !expansion.isEmpty && !expansionTooLong
    }
}

/// The Snippets pane's actions; defaults do nothing, for fixtures.
public struct SnippetsSettingsActions: Sendable {
    public var setSearch: @MainActor @Sendable (String) -> Void
    /// The sheet for a new snippet, or for the snippet with this id.
    public var editor: @MainActor @Sendable (_ id: String?) -> SnippetEditorState
    /// Saves the sheet; true when it was written (or nothing changed), and the sheet closes.
    public var save: @MainActor @Sendable (SnippetEditorState) async -> Bool
    public var remove: @MainActor @Sendable (_ ids: [String]) -> Void
    public var chooseImport: @MainActor @Sendable () -> Void
    public var confirmImport: @MainActor @Sendable (UUID) -> Void
    public var cancelImport: @MainActor @Sendable (UUID) -> Void
    public var dismissImportRefusal: @MainActor @Sendable (UUID) -> Void
    public var dismissFailure: @MainActor @Sendable () -> Void

    public init(
        setSearch: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        editor: @escaping @MainActor @Sendable (String?) -> SnippetEditorState = { id in
            SnippetEditorState(id: id, triggerKey: { $0.lowercased() }, preview: { $0 })
        },
        save: @escaping @MainActor @Sendable (SnippetEditorState) async -> Bool = { _ in true },
        remove: @escaping @MainActor @Sendable ([String]) -> Void = { _ in },
        chooseImport: @escaping @MainActor @Sendable () -> Void = {},
        confirmImport: @escaping @MainActor @Sendable (UUID) -> Void = { _ in },
        cancelImport: @escaping @MainActor @Sendable (UUID) -> Void = { _ in },
        dismissImportRefusal: @escaping @MainActor @Sendable (UUID) -> Void = { _ in },
        dismissFailure: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.setSearch = setSearch
        self.editor = editor
        self.save = save
        self.remove = remove
        self.chooseImport = chooseImport
        self.confirmImport = confirmImport
        self.cancelImport = cancelImport
        self.dismissImportRefusal = dismissImportRefusal
        self.dismissFailure = dismissFailure
    }
}
