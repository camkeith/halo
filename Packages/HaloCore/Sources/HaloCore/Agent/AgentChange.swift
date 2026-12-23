import Foundation

/// One item of the library, by its row id. `kind` is an `AskSourceRecord.kind` (`note`, `meeting`, `dictation`, `chat`)
/// or `folder`, `action` (a line of a meeting's summary) or `person`.
public struct AgentItem: Codable, Hashable, Sendable {
    public var kind: String
    public var id: String

    public init(kind: String, id: String) {
        self.kind = kind
        self.id = id
    }
}

/// One call of a tool that edits, organizes or removes, with its numbers resolved to items (add-agent-tools D6). It is
/// what a waiting card freezes and what Do It runs. It holds the ids of what it changes and never their names, so the
/// deletion of one leaves none of its words in the card.
public enum AgentChange: Codable, Equatable, Sendable {
    public enum Folder: Codable, Equatable, Sendable {
        case existing(String)
        /// Created with the move, at the top level.
        case new(String)
    }

    /// The fields of an action item that change. Nil keeps one; an empty owner or day clears it.
    public struct ActionFields: Codable, Equatable, Sendable {
        public var text: String?
        public var owner: String?
        /// `YYYY-MM-DD`.
        public var dueDay: String?
        /// An `ActionItemStatus`, never `suggested`.
        public var status: String?

        public init(text: String? = nil, owner: String? = nil, dueDay: String? = nil, status: String? = nil) {
            self.text = text
            self.owner = owner
            self.dueDay = dueDay
            self.status = status
        }

        public var isEmpty: Bool { self == ActionFields() }
    }

    case edit(note: String, find: String, replace: String)
    case renameNote(String, to: String)
    case renameFolder(String, to: String)
    /// `to` nil takes the notes out of their folders.
    case move(notes: [String], to: Folder?)
    case tag(notes: [String], add: [String], remove: [String])
    case trash([AgentItem])
    case actionItem(line: String, meeting: String, ActionFields)
    case person(name: String, otherName: String?, company: String?)
    case company(name: String, otherName: String?)
    case word(String, heardAs: String?)
    case snippet(trigger: String, text: String)

    public var tool: AgentToolName {
        switch self {
        case .edit: .editNote
        case .renameNote, .renameFolder: .rename
        case .move: .moveNotes
        case .tag: .tagNotes
        case .trash: .moveToTrash
        case .actionItem: .changeActionItem
        case .person, .company: .savePerson
        case .word, .snippet: .saveWord
        }
    }

    /// What it changes: nothing runs from a card once one of them changed. Empty for a change that only adds.
    public var items: [AgentItem] {
        switch self {
        case .edit(let note, _, _), .renameNote(let note, _): [AgentItem(kind: "note", id: note)]
        case .renameFolder(let folder, _): [AgentItem(kind: "folder", id: folder)]
        case .move(let notes, _), .tag(let notes, _, _): notes.map { AgentItem(kind: "note", id: $0) }
        case .trash(let items): items
        case .actionItem(let line, _, _): [AgentItem(kind: "action", id: line)]
        case .person, .company, .word, .snippet: []
        }
    }

    /// The item of the step: what Open opens, and whose deletion closes the card. An action item goes with its meeting.
    public var stepItem: AgentItem? {
        if case .actionItem(_, let meeting, _) = self { return AgentItem(kind: "meeting", id: meeting) }
        return items.first
    }
}

/// What a waiting card keeps until the owner answers (add-agent-tools D6): the change, where the journal stood when it
/// was made, and whether the answer had read outside text, which labels the words it writes.
public struct AgentProposal: Codable, Equatable, Sendable {
    public var change: AgentChange
    /// The journal's last position. A later change of an item closes the card.
    public var since: Int
    public var hasReadOutsideText: Bool

    public init(change: AgentChange, since: Int, hasReadOutsideText: Bool) {
        self.change = change
        self.since = since
        self.hasReadOutsideText = hasReadOutsideText
    }

    /// The step's `arguments`.
    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    /// Nil for a call that this version of Halo cannot read; its card then closes as one that changed.
    public init?(arguments: String?) {
        guard let arguments, let read = try? JSONDecoder().decode(Self.self, from: Data(arguments.utf8)) else {
            return nil
        }
        self = read
    }
}
