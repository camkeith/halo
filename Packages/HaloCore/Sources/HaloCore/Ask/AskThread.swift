import Foundation

/// One attachment as a message version lists it (add-ask D3). The bytes live once per content hash in the library;
/// each version holds its own ordered list of references, so editing one version never changes another.
public struct AskAttachmentRef: Codable, Hashable, Sendable {
    /// SHA-256 of the content, lowercase hex.
    public var blobHash: String
    public var name: String
    /// The paste editor's "This is my own writing" (D10).
    public var ownWriting: Bool

    public init(blobHash: String, name: String, ownWriting: Bool = false) {
        self.blobHash = blobHash
        self.name = name
        self.ownWriting = ownWriting
    }
}

public enum AskReplyState: String, Codable, Hashable, Sendable {
    case waiting, writing, done, stopped, failed, searchOnly

    /// A final state: streaming stops and the words are indexed. Erasing an input can clear them later.
    public var isFinal: Bool {
        switch self {
        case .waiting, .writing: false
        case .done, .stopped, .failed, .searchOnly: true
        }
    }
}

/// Halo's reply to one message version.
public struct AskReply: Codable, Hashable, Sendable {
    public var id: String
    public var text: String
    public var state: AskReplyState
    public var startedAt: Date
    public var finishedAt: Date?
    public var modelID: String?

    public init(
        id: String = UUID().uuidString, text: String = "", state: AskReplyState, startedAt: Date,
        finishedAt: Date? = nil, modelID: String? = nil
    ) {
        self.id = id
        self.text = text
        self.state = state
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.modelID = modelID
    }
}

/// One version of a message: the first send, an edit or a retry. Each owns its text, attachments, Look in and reply.
public struct AskVersion: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var turnID: String
    /// 1 for the first version of a turn.
    public var ordinal: Int
    public var text: String
    /// Where the parts of `text` came from (add-agent-memory D4). A part without a mark is of unknown origin.
    public var origins: [AskInputSpan]
    public var sentAt: Date
    public var lookIn: AskScope
    public var attachments: [AskAttachmentRef]
    public var reply: AskReply?

    public init(
        id: String = UUID().uuidString, turnID: String, ordinal: Int, text: String, origins: [AskInputSpan] = [],
        sentAt: Date, lookIn: AskScope, attachments: [AskAttachmentRef] = [], reply: AskReply? = nil
    ) {
        self.id = id
        self.turnID = turnID
        self.ordinal = ordinal
        self.text = text
        self.origins = origins
        self.sentAt = sentAt
        self.lookIn = lookIn
        self.attachments = attachments
        self.reply = reply
    }
}

/// One exchange. A turn hangs off the version of the previous turn it follows (nil for the first turn), so each
/// version keeps its own later turns.
public struct AskTurn: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var parentVersionID: String?
    public var createdAt: Date
    /// Ordered by ordinal.
    public var versions: [AskVersion]
    public var selectedVersionID: String

    public init(
        id: String = UUID().uuidString, parentVersionID: String?, createdAt: Date, versions: [AskVersion],
        selectedVersionID: String
    ) {
        self.id = id
        self.parentVersionID = parentVersionID
        self.createdAt = createdAt
        self.versions = versions
        self.selectedVersionID = selectedVersionID
    }

    public var selectedVersion: AskVersion? { versions.first { $0.id == selectedVersionID } }
}

/// The pure conversation tree (add-ask D3). Editing or retrying adds a version and selects it; switching selects;
/// the model's context and the screen show the selected path only.
public struct AskThread: Codable, Hashable, Sendable, Identifiable {
    /// The longest title a new chat takes from its first message (D14).
    public static let titleLimit = 60

    public var id: String
    public var title: String
    public var createdAt: Date
    public var turns: [AskTurn]

    public init(id: String = UUID().uuidString, title: String, createdAt: Date, turns: [AskTurn] = []) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.turns = turns
    }

    /// A new chat with its first message; the title comes from that message.
    public static func start(
        text: String, origins: [AskInputSpan] = [], attachments: [AskAttachmentRef] = [], lookIn: AskScope,
        at date: Date
    ) -> AskThread {
        var thread = AskThread(title: title(from: text, attachments: attachments), createdAt: date)
        thread.append(text: text, origins: origins, attachments: attachments, lookIn: lookIn, at: date)
        return thread
    }

    /// The first line, cut at a word boundary at 60 characters; the first attachment's name when there is no text.
    public static func title(from text: String, attachments: [AskAttachmentRef] = []) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard !line.isEmpty else { return attachments.first?.name ?? "New Chat" }
        guard line.count > titleLimit else { return line }
        let cut = line.prefix(titleLimit)
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > titleLimit / 2 {
            return String(cut[..<space]) + "…"
        }
        return String(cut) + "…"
    }

    /// The selected version of each turn, from the first turn to the end of the selected path (rule 7).
    public func selectedPath() -> [AskVersion] {
        var path: [AskVersion] = []
        var parent: String?
        while let turn = turns.first(where: { $0.parentVersionID == parent }), let version = turn.selectedVersion {
            path.append(version)
            parent = version.id
        }
        return path
    }

    public func version(id: String) -> AskVersion? {
        for turn in turns {
            if let version = turn.versions.first(where: { $0.id == id }) { return version }
        }
        return nil
    }

    /// Sends a new message after the end of the selected path.
    @discardableResult
    public mutating func append(
        text: String, origins: [AskInputSpan] = [], attachments: [AskAttachmentRef] = [], lookIn: AskScope,
        at date: Date
    ) -> AskVersion {
        let turnID = UUID().uuidString
        let version = AskVersion(
            turnID: turnID, ordinal: 1, text: text, origins: origins, sentAt: date, lookIn: lookIn,
            attachments: attachments)
        turns.append(
            AskTurn(
                id: turnID, parentVersionID: selectedPath().last?.id, createdAt: date, versions: [version],
                selectedVersionID: version.id))
        return version
    }

    /// Rules 1, 2 and 6: a new version of the edited version's turn with the edited text, the edited attachment list
    /// (the version's own when nil) and the editor's Look in (the version's own when nil), selected. Nil when nothing
    /// changed or the version is unknown. Turns that followed the edited version stay attached to it.
    @discardableResult
    public mutating func edit(
        versionID: String, text: String, origins: [AskInputSpan] = [], attachments: [AskAttachmentRef]? = nil,
        lookIn: AskScope? = nil, at date: Date
    ) -> AskVersion? {
        guard let source = version(id: versionID) else { return nil }
        let attachments = attachments ?? source.attachments
        let lookIn = lookIn ?? source.lookIn
        if text == source.text, attachments == source.attachments, lookIn == source.lookIn { return nil }
        return addVersion(
            to: source.turnID, text: text, origins: origins, attachments: attachments, lookIn: lookIn, at: date)
    }

    /// Retry adds a version with the same text, attachments and Look in, so one counter covers edits and retries.
    @discardableResult
    public mutating func retry(versionID: String, at date: Date) -> AskVersion? {
        guard let source = version(id: versionID) else { return nil }
        return addVersion(
            to: source.turnID, text: source.text, origins: source.origins, attachments: source.attachments,
            lookIn: source.lookIn, at: date)
    }

    /// Shows a version and its own later turns.
    public mutating func select(versionID: String) {
        guard let index = turns.firstIndex(where: { turn in turn.versions.contains { $0.id == versionID } }) else {
            return
        }
        turns[index].selectedVersionID = versionID
    }

    /// Sets a version's reply.
    public mutating func setReply(_ reply: AskReply?, versionID: String) {
        for turnIndex in turns.indices {
            if let index = turns[turnIndex].versions.firstIndex(where: { $0.id == versionID }) {
                turns[turnIndex].versions[index].reply = reply
                return
            }
        }
    }

    /// "2/2" for the selected version of a turn with two or more versions, else nil.
    public func versionLabel(turnID: String) -> String? {
        guard let turn = turns.first(where: { $0.id == turnID }), turn.versions.count > 1,
            let position = turn.versions.firstIndex(where: { $0.id == turn.selectedVersionID })
        else { return nil }
        return "\(position + 1)/\(turn.versions.count)"
    }

    /// Rule 8, Branch into New Chat: a new chat holding the selected path through `throughVersionID`, with new ids,
    /// the same texts, replies and attachment references (no byte copy). Active replies are copied as stopped.
    /// Nil when that version is not on the path.
    public func branch(throughVersionID: String, at date: Date) -> AskThread? {
        let path = selectedPath()
        guard let end = path.firstIndex(where: { $0.id == throughVersionID }) else { return nil }
        var copy = AskThread(
            title: Self.title(from: path[0].text, attachments: path[0].attachments), createdAt: date)
        var parent: String?
        for source in path[...end] {
            let turnID = UUID().uuidString
            var version = source
            version.id = UUID().uuidString
            version.turnID = turnID
            version.ordinal = 1
            version.reply = source.reply.map { reply in
                var reply = reply
                reply.id = UUID().uuidString
                if !reply.state.isFinal {
                    reply.state = .stopped
                    reply.finishedAt = date
                }
                return reply
            }
            copy.turns.append(
                AskTurn(
                    id: turnID, parentVersionID: parent, createdAt: source.sentAt, versions: [version],
                    selectedVersionID: version.id))
            parent = version.id
        }
        return copy
    }

    private mutating func addVersion(
        to turnID: String, text: String, origins: [AskInputSpan], attachments: [AskAttachmentRef], lookIn: AskScope,
        at date: Date
    ) -> AskVersion? {
        guard let index = turns.firstIndex(where: { $0.id == turnID }) else { return nil }
        let ordinal = (turns[index].versions.map(\.ordinal).max() ?? 0) + 1
        let version = AskVersion(
            turnID: turnID, ordinal: ordinal, text: text, origins: origins, sentAt: date, lookIn: lookIn,
            attachments: attachments)
        turns[index].versions.append(version)
        turns[index].selectedVersionID = version.id
        return version
    }
}
