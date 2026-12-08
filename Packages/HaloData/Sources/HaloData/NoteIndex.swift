import Foundation

/// Turns a note's title and body into the rows the store keeps beside it (add-notes-editor D6). The App registers
/// one backed by HaloNotes; HaloData has no Markdown knowledge of its own. Must be pure and cheap to call off the
/// main thread.
public protocol NoteIndexing: Sendable {
    func index(title: String, body: String) -> NoteIndexInput
}

/// What one parse of a note body yields for the store.
public struct NoteIndexInput: Sendable, Equatable {
    /// Every link occurrence, in source order.
    public var links: [IndexedLink]
    /// Body `#tags` and front matter `tags`, as paths without `#`. `note_tag` is rebuilt from them (D13).
    public var tagPaths: [String]
    /// Front matter `aliases`, as written.
    public var aliases: [String]
    public var properties: [IndexedProperty]

    public init(
        links: [IndexedLink] = [], tagPaths: [String] = [], aliases: [String] = [],
        properties: [IndexedProperty] = []
    ) {
        self.links = links
        self.tagPaths = tagPaths
        self.aliases = aliases
        self.properties = properties
    }
}

/// One link occurrence in a body. Ranges are UTF-16 offsets into the body.
public struct IndexedLink: Sendable, Equatable {
    public enum Kind: Sendable, Hashable {
        /// A wikilink or a Markdown link to a note: edge `LINKS_TO`.
        case link
        /// `![[...]]`: edge `EMBEDS`.
        case embed
        /// A link-valued front matter property: edge `PROPERTY:<nameKey>`.
        case property(nameKey: String)
    }

    public var kind: Kind
    /// The target as written. Kept on the edge so a purge can leave a ghost labelled with it.
    public var targetText: String
    /// `TitleKey.make` of the target. An empty key is not indexed.
    public var targetKey: String
    /// `Heading` for a heading link, `^id` for a block link, nil otherwise.
    public var anchor: String?
    public var start: Int
    public var end: Int

    public init(kind: Kind, targetText: String, targetKey: String, anchor: String? = nil, start: Int, end: Int) {
        self.kind = kind
        self.targetText = targetText
        self.targetKey = targetKey
        self.anchor = anchor
        self.start = start
        self.end = end
    }

    var edgeType: String {
        switch kind {
        case .link: "LINKS_TO"
        case .embed: "EMBEDS"
        case .property(let nameKey): "PROPERTY:\(nameKey)"
        }
    }
}

/// The type of a front matter property, one per name across the library (add-notes-editor D4).
public enum StoredPropertyType: String, Sendable, CaseIterable {
    case text
    case list
    case number
    case checkbox
    case date
    case link
}

/// One front matter property of a note: its name as written, its `TitleKey`, and the type its value suggests.
public struct IndexedProperty: Sendable, Equatable {
    public var name: String
    public var nameKey: String
    public var inferredType: StoredPropertyType

    public init(name: String, nameKey: String, inferredType: StoredPropertyType) {
        self.name = name
        self.nameKey = nameKey
        self.inferredType = inferredType
    }
}

/// One row of `property_type`.
public struct PropertyTypeRow: Sendable, Equatable {
    public var name: String
    public var nameKey: String
    public var type: StoredPropertyType
}

/// One link occurrence between two notes, read from a layer A edge and its evidence.
public struct NoteLinkRow: Sendable, Equatable {
    public var sourceNoteID: String
    /// Nil when the target is a ghost (no note holds the title).
    public var targetNoteID: String?
    /// The target as first written on the edge.
    public var targetText: String
    /// `LINKS_TO`, `EMBEDS` or `PROPERTY:<name key>`.
    public var type: String
    public var anchor: String?
    /// The occurrence's UTF-16 span in the source version the row was read from. Nil when the edge has no evidence.
    public var spanStart: Int?
    public var spanEnd: Int?
    /// The live title of the other end: the target for outgoing links, the source for backlinks.
    public var title: String?
    /// The target is an attachment (an image or PDF embed), not a note.
    public var targetIsAttachment = false
}

/// A note whose body FTS5 matched the title or an alias of the note asked about.
public struct MentionCandidate: Sendable, Equatable {
    public var versionID: String?
    public var noteID: String
    public var body: String
}
