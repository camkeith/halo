import SwiftUI

/// What the card under an answer says about one change that Ask made to the library (add-agent-tools D14). It states
/// what the library holds now, whatever the answer above it says. A change is not proof of a source, so it has no gold.
public struct AskChangeCard: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case createdNote, addedToNote, editedNote, renamed, moved, tagged, trashed
        case actionItem, person, company, word, snippet

        var symbol: String {
            switch self {
            case .createdNote: "doc.badge.plus"
            case .addedToNote: "text.append"
            case .editedNote: "pencil"
            case .renamed: "character.cursor.ibeam"
            case .moved: "folder"
            case .tagged: "tag"
            case .trashed: "trash"
            case .actionItem: "checklist"
            case .person: "person.badge.plus"
            case .company: "building.2"
            case .word: "character.book.closed"
            case .snippet: "text.quote"
            }
        }
    }

    public enum State: Equatable, Sendable {
        /// The tool is writing.
        case working
        case done
        case undone
        /// Undone, and the merge kept what the owner wrote since.
        case undoneKeptEdits
        /// A frozen call waits for Do It or Not Now.
        case waiting
        /// Not Now, or the card's words were erased.
        case declined
        /// Do It found the item changed since the call was frozen.
        case changedSince
        case failed
    }

    public enum Action: String, Sendable {
        case open = "Open"
        case undo = "Undo"
        case doIt = "Do It"
        case notNow = "Not Now"
    }

    /// The step's id.
    public let id: String
    public var kind: Kind
    /// One sentence with the item's live title, such as "Created Harbor plan in Projects", or "Added to a note that
    /// was deleted".
    public var sentence: String
    /// The items of a change to several, by name. Empty for a change to one, which the sentence names.
    public var names: [String]
    /// How many items the change has in all: one that is gone has no name.
    public var count: Int
    /// The lines before and after a change of text, and every text that Do It on a waiting card would write. Empty for
    /// none.
    public var difference: [DiffLine]
    public var state: State
    /// The item can still be opened: it exists and is not in Trash.
    public var canOpen: Bool
    /// The journal can still undo the change.
    public var canUndo: Bool
    /// A waiting card can run: Let Ask change your library is on.
    public var canDo: Bool
    public var isBusy: Bool
    /// Why the last action did not work, such as "Couldn't undo. Try again."
    public var problem: String?
    /// Forget kept the changed text out of Ask: the card says so in place of its Changes.
    public var forgotten: Bool

    /// The line in place of Changes after Forget.
    public static let forgottenText = "The changed words were forgotten."
    public static let changedSinceText = "This changed since. Ask again."
    /// The line on a waiting card while Let Ask change your library is off.
    public static let changesOffText = "Changes are off in Settings › Ask."
    /// How many names a card lists before "and 4 more". One that waits lists them all.
    public static let shownNames = 5

    public init(
        id: String, kind: Kind, sentence: String, names: [String] = [], count: Int = 1, difference: [DiffLine] = [],
        state: State, canOpen: Bool, canUndo: Bool, canDo: Bool = true, isBusy: Bool = false, problem: String? = nil,
        forgotten: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.sentence = sentence
        self.names = names
        self.count = count
        self.difference = difference
        self.state = state
        self.canOpen = canOpen
        self.canUndo = canUndo
        self.canDo = canDo
        self.isBusy = isBusy
        self.problem = problem
        self.forgotten = forgotten
    }

    /// The line under the sentence.
    public var status: String? {
        switch state {
        case .working: "Writing…"
        case .waiting: canDo ? nil : Self.changesOffText
        case .done, .failed: nil
        case .undone: "Undone."
        case .undoneKeptEdits: "Undone. Your later edits are kept."
        case .declined: "Not done."
        case .changedSince: Self.changedSinceText
        }
    }

    public var actions: [Action] {
        switch state {
        case .working: []
        case .waiting: canDo ? [.doIt, .notNow] : [.notNow]
        case .done: (canOpen ? [.open] : []) + (canUndo ? [.undo] : [])
        case .undone, .undoneKeptEdits, .declined, .changedSince, .failed: canOpen ? [.open] : []
        }
    }

    /// The names of a change to several items, at most five: "Harbor plan, Groceries and 4 more". A card that waits has
    /// every name, because Do It would change every one of them.
    public var nameList: String? {
        let shown = names.prefix(state == .waiting || state == .working ? names.count : Self.shownNames)
        guard !shown.isEmpty else { return nil }
        let more = max(count, names.count) - shown.count
        return shown.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
    }

    /// What VoiceOver reads for the card as one group; its buttons follow.
    public var accessibilityLabel: String {
        // A part that already ends a sentence gets no second period.
        ([sentence] + [nameList, status, problem, forgotten ? Self.forgottenText : nil].compactMap { $0 }).reduce("") {
            spoken, part in
            guard !spoken.isEmpty else { return part }
            return spoken + (spoken.hasSuffix(".") || spoken.hasSuffix("…") ? " " : ". ") + part
        }
    }

    /// The difference folded like a version in History, then cut to `limit` rows until Show All.
    public func rows(showingAll: Bool, limit: Int = AskChangeCard.foldedRows) -> (rows: [DiffRow], isCut: Bool) {
        let rows = DiffState.fold(difference)
        guard !showingAll, rows.count > limit else { return (rows, false) }
        return (Array(rows.prefix(limit)), true)
    }

    public static let foldedRows = 12
}

/// What the owner can do with the changes of one answer.
public enum AskChangeAction: Equatable, Sendable {
    case card(String, AskChangeCard.Action)
    /// Every change of the answer, newest first.
    case undoAll
}

public struct AskChangeCardView: View {
    let card: AskChangeCard
    let appearance: AskAppearance
    let perform: (AskChangeCard.Action) -> Void
    @State private var showsDifference: Bool
    @State private var showsAll = false

    public init(
        card: AskChangeCard, appearance: AskAppearance, showsDifference: Bool = false,
        perform: @escaping (AskChangeCard.Action) -> Void
    ) {
        self.card = card
        self.appearance = appearance
        self.perform = perform
        _showsDifference = State(initialValue: showsDifference)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                Image(systemName: card.kind.symbol).foregroundStyle(HaloTokens.Color.ink2.color)
                    .accessibilityHidden(true)
                Text(card.sentence).haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color).fixedSize(horizontal: false, vertical: true)
            }
            if let names = card.nameList {
                Text(names).font(.system(size: 12)).foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let status = card.status {
                Text(status).font(.system(size: 12)).foregroundStyle(HaloTokens.Color.ink2.color)
            }
            if let problem = card.problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if card.forgotten {
                Text(AskChangeCard.forgottenText).font(.system(size: 12))
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            } else if !card.difference.isEmpty {
                DisclosureGroup("Changes", isExpanded: $showsDifference) { difference }
                    .disclosureGroupStyle(
                        HaloDisclosureStyle(ink: HaloTokens.Color.ink2, reduceMotion: appearance.reduceMotion)
                    )
                    .font(.system(size: 12)).foregroundStyle(HaloTokens.Color.ink2.color).askRowFocus(fills: true)
            }
            if !card.actions.isEmpty {
                HStack(spacing: HaloTokens.Spacing.xs) {
                    ForEach(card.actions, id: \.self) { action in
                        Button(action.rawValue) { perform(action) }
                            .askControlStyle(AskPlainButtonStyle(appearance: appearance)).askRowFocus()
                    }
                }
                // The labels, not their hover fills, align with the text above.
                .padding(.leading, -HaloTokens.Spacing.sm)
            }
        }
        .disabled(card.isBusy)
        .padding(HaloTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .askCardBackground(appearance)
        .accessibilityElement(children: .contain).accessibilityLabel(card.accessibilityLabel)
    }

    private var difference: some View {
        let shown = card.rows(showingAll: showsAll)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(shown.rows) { row in
                switch row {
                case .line(_, let line): DiffLineView(line: line)
                case .folded(_, let count): FoldedRunView(count: count)
                }
            }
            if shown.isCut {
                Button("Show All") { showsAll = true }
                    .askControlStyle(AskPlainButtonStyle(appearance: appearance)).askRowFocus()
                    .padding(.leading, -HaloTokens.Spacing.sm)
            }
        }
        .padding(.top, HaloTokens.Spacing.xs)
    }
}

/// The cards of one answer in one column, with Undo All when two or more changes can be undone.
public struct AskChangeList: View {
    let cards: [AskChangeCard]
    let note: String?
    let shown: Set<String>
    let appearance: AskAppearance
    let perform: (AskChangeAction) -> Void

    public init(
        cards: [AskChangeCard], note: String? = nil, shown: Set<String> = [], appearance: AskAppearance,
        perform: @escaping (AskChangeAction) -> Void
    ) {
        self.cards = cards
        self.note = note
        self.shown = shown
        self.appearance = appearance
        self.perform = perform
    }

    public static func offersUndoAll(_ cards: [AskChangeCard]) -> Bool {
        cards.filter { $0.actions.contains(.undo) }.count >= 2
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            ForEach(cards) { card in
                AskChangeCardView(card: card, appearance: appearance, showsDifference: shown.contains(card.id)) {
                    perform(.card(card.id, $0))
                }
            }
            if Self.offersUndoAll(cards) || note != nil {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    if Self.offersUndoAll(cards) {
                        Button("Undo All") { perform(.undoAll) }
                            .askControlStyle(AskPlainButtonStyle(appearance: appearance)).askRowFocus()
                            .padding(.leading, -HaloTokens.Spacing.sm)
                            .disabled(cards.contains(where: \.isBusy))
                    }
                    if let note {
                        Text(note).font(.system(size: 12)).foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                }
            }
        }
    }
}
