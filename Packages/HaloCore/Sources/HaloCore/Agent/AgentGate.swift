import Foundation

/// The words the owner typed or dictated in this chat (add-agent-tools D6). Parts that came from somewhere else, and
/// parts without a mark, are left out: a name that only a passage, a pasted block or Halo's own answer holds is not
/// the owner naming it.
public struct AgentOwnWords: Equatable, Sendable {
    /// Every own part of every message, folded as `TitleKey` folds a title, joined by one space so that two parts
    /// never form a word together.
    private let folded: [String]

    /// - Parameter path: the messages of the selected path of the chat, the current one included.
    public init(path: [AskVersion]) {
        self.init(
            parts: path.flatMap { version -> [String] in
                let units = Array(version.text.utf16)
                return version.origins.filter { $0.origin != .outside }.compactMap { span -> String? in
                    let range = span.range.clamped(to: 0..<units.count)
                    guard !range.isEmpty else { return nil }
                    return String(decoding: units[range], as: UTF16.self)
                }
            })
    }

    /// For tests and for callers that hold the owner's words already.
    public init(parts: [String]) {
        folded = parts.map(TitleKey.make).filter { !$0.isEmpty }
    }

    public var isEmpty: Bool { folded.isEmpty }

    /// Whether the owner's own words hold `name`, whole words only. In a script without spaces any position counts,
    /// because such a script writes no word boundary.
    public func contains(_ name: String) -> Bool {
        let name = TitleKey.make(name)
        guard !name.isEmpty else { return false }
        let needle = Array(name)
        let openEnds = (Self.runsOn(needle.first), Self.runsOn(needle.last))
        for part in folded {
            let hay = Array(part)
            guard hay.count >= needle.count else { continue }
            for start in 0...(hay.count - needle.count) where Array(hay[start..<start + needle.count]) == needle {
                let before = start == 0 || openEnds.0 || !Self.isWordCharacter(hay[start - 1])
                let end = start + needle.count
                let after = end == hay.count || openEnds.1 || !Self.isWordCharacter(hay[end])
                if before, after { return true }
            }
        }
        return false
    }

    /// A character of a script that writes no spaces between words, so a boundary cannot be asked for beside it.
    static func runsOn(_ character: Character?) -> Bool {
        guard let scalar = character?.unicodeScalars.first else { return false }
        return switch scalar.value {
        // Han, Hiragana, Katakana, Hangul syllables and the Kangxi radicals.
        case 0x2E80...0x2FDF, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF,
            0xF900...0xFAFF, 0x20000...0x2FA1F:
            true
        // Thai, Lao, Myanmar, Khmer and Tibetan.
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x0F00...0x0FFF:
            true
        default: false
        }
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}

/// Whether one call runs now, waits for the owner, or does not run at all (add-agent-tools D6). It is pure: the app
/// gives it the call, what the call changes and the owner's own words, and never asks the model for an intent.
public enum AgentGate {
    /// One item a call changes, as the library holds it now.
    public struct Item: Equatable, Sendable {
        /// Its current name: a note's title, a folder's name, a person's name, an action item's text.
        public var name: String
        /// Halo created or changed it earlier in this chat, so the owner has seen it named (D6).
        public var isChangedEarlier: Bool
        /// The message named it with @ or Ask About This (D15).
        public var isNamedInMessage: Bool

        public init(name: String, isChangedEarlier: Bool = false, isNamedInMessage: Bool = false) {
            self.name = name
            self.isChangedEarlier = isChangedEarlier
            self.isNamedInMessage = isNamedInMessage
        }
    }

    public enum Decision: Equatable, Sendable {
        /// Run it now.
        case run
        /// Freeze it and show a card that waits for Do It (D6).
        case card
        /// Do not run it, and tell the model this.
        case refuse(AgentCallError, AgentLogLine.Refusal)
    }

    /// At most this many items in one call (D6).
    public static let maximumItems = 50
    /// What the model is told when a card waits.
    public static let waiting =
        "waiting for the owner: a card under the answer asks them, and nothing has changed yet. Say that it waits"

    /// - Parameters:
    ///   - call: the tool.
    ///   - target: what it changes, empty for a call that only adds.
    ///   - newNames: names the call introduces: a new title, a person, a dictionary word, a snippet trigger.
    ///   - run: the answer so far, for the outside mark and the cards that already wait.
    ///   - ownWords: the words the owner typed or dictated in this chat.
    public static func decide(
        call: AgentToolName, target: [Item] = [], newNames: [String] = [], run: AgentRun, ownWords: AgentOwnWords
    ) -> Decision {
        if target.count > maximumItems {
            return .refuse(
                AgentCallError(
                    "that is \(target.count) items, and one call takes at most \(maximumItems). Ask for fewer"),
                .tooManyItems)
        }
        let decision: Decision
        switch call.waiting {
        case .never:
            decision = .run
        case .always:
            decision = .card
        case .whenNotNamed:
            let ownNames = newNames.allSatisfy { ownWords.contains($0) }
            decision =
                if run.hasReadOutsideText {
                    ownNames && target.allSatisfy { named($0, ownWords) } ? .run : .card
                } else {
                    ownNames || !call.savesNamesAsOwners ? .run : .card
                }
        }
        guard decision == .card else { return decision }
        if run.hasCard(for: call) {
            return .refuse(
                AgentCallError("a \(call.rawValue) card is already waiting for the owner, so this one was not made"),
                .tooManyCards)
        }
        if run.cardCount >= AgentRun.maximumCards {
            return .refuse(
                AgentCallError(
                    "this answer already waits for the owner on \(AgentRun.maximumCards) changes, so this one was not "
                        + "made"), .tooManyCards)
        }
        return .card
    }

    /// Whether the owner named one item: by its current name in their own words, because Halo changed it earlier in
    /// this chat, or with @ or Ask About This.
    static func named(_ item: Item, _ ownWords: AgentOwnWords) -> Bool {
        item.isChangedEarlier || item.isNamedInMessage || ownWords.contains(item.name)
    }
}

extension AgentToolName {
    /// When a call of this tool waits for the owner (add-agent-tools D6).
    public enum Waiting: Equatable, Sendable {
        /// Reads, and adds, which destroy nothing and are labelled, shown and undoable.
        case never
        /// Changes and removals: at once in a run without outside text, and else when the owner named the item.
        case whenNotNamed
        /// Remember: always the Save card.
        case always
    }

    /// People, companies, dictionary words and snippets are saved as the owner's own (D7), so a name that the owner
    /// never said waits also when nothing outside was read.
    var savesNamesAsOwners: Bool { self == .savePerson || self == .saveWord }

    public var waiting: Waiting {
        switch self {
        case .searchLibrary, .openItem, .listItems, .createNote, .addToNote, .findMemories: .never
        case .editNote, .rename, .moveNotes, .tagNotes, .moveToTrash, .changeActionItem, .savePerson, .saveWord:
            .whenNotNamed
        case .offerToRemember: .always
        }
    }
}
