import Foundation
import HaloCore

/// One library note the current-vault export may write. Dictations, audio and purged notes
/// are not part of this value, so they cannot appear in the snapshot.
public struct VaultExportNote: Sendable, Equatable {
    public var id: String
    public var title: String
    public var folder: String
    public var body: String
    public var attachments: [VaultExportAttachment]

    public init(id: String, title: String, folder: String, body: String, attachments: [VaultExportAttachment] = []) {
        self.id = id
        self.title = title
        self.folder = folder
        self.body = body
        self.attachments = attachments
    }
}

public struct VaultExportAttachment: Sendable, Equatable {
    public var name: String
    public var bytes: Data
    public var id: String?

    public init(name: String, bytes: Data, id: String? = nil) {
        self.name = name
        self.bytes = bytes
        self.id = id
    }
}

public struct VaultExportFile: Sendable, Equatable {
    public var path: String
    public var bytes: Data
    /// Links to an exported note or attachment that the file still has as the note wrote them.
    public var linksLeftAsWritten: Int

    public init(path: String, bytes: Data, linksLeftAsWritten: Int = 0) {
        self.path = path
        self.bytes = bytes
        self.linksLeftAsWritten = linksLeftAsWritten
    }
}

/// A link that the library recorded in a note, by its full source range and the identity of its target.
public struct VaultExportOccurrence: Sendable, Equatable {
    public enum Target: Sendable, Equatable {
        case note(String)
        case attachment(String)
    }

    public let range: NSRange
    /// Nil for a link to nothing that is exported.
    public let target: Target?

    public init(range: NSRange, target: Target?) {
        self.range = range
        self.target = target
    }
}

/// The current Obsidian snapshot as bytes. Nothing here chooses a destination folder.
/// `name` returns a file or folder name for one parent: `(parent, proposed, identity) -> name`.
/// `halo-id` is the library note id. A link becomes a path in this snapshot, and a tie stays as written.
public enum VaultMarkdownExport {
    public static func files(
        _ notes: [VaultExportNote], name: (String, String, String) -> String
    ) throws -> [VaultExportFile] {
        let placed = try placements(notes, name: name)
        return placed.flatMap { item in
            let rewritten = rewrite(item.note.body, from: item.path, notes: placed)
            let text = FrontMatterEditor.setValue(.scalar(item.note.id), for: "halo-id", in: rewritten.text)
            let file = VaultExportFile(
                path: item.path, bytes: Data(text.utf8), linksLeftAsWritten: rewritten.linksLeft)
            return [file] + item.attachments.map(\.file)
        }.sorted { $0.path < $1.path }
    }

    /// One collision-checked layout used by both the current snapshot and its retained history.
    public struct Plan: Sendable {
        public let notePaths: [String: String]
        public let attachmentPaths: [String: String]

        public func addingHistoricalAttachments(_ additions: [String: String]) throws -> Plan {
            var occupied = Set(notePaths.values).union(attachmentPaths.values)
            var combined = attachmentPaths
            for (id, path) in additions {
                guard combined[id] == nil, occupied.insert(path).inserted else {
                    throw VaultExportError.duplicateAttachment
                }
                combined[id] = path
            }
            return Plan(notePaths: notePaths, attachmentPaths: combined)
        }

        /// `occurrences` holds every link the library recorded for this text, one with an empty range or without a
        /// target too. `reviewed` holds the links of an import's review: the index leaves out one without a target.
        public func render(
            noteID: String, body: String, occurrences: [VaultExportOccurrence], reviewed: Set<NSRange> = []
        ) throws -> VaultExportFile {
            guard let source = notePaths[noteID] else { throw VaultExportError.invalidPath }
            func path(to target: VaultExportOccurrence.Target?, wiki: Bool = false) -> String? {
                switch target {
                case .note(let id):
                    return notePaths[id].map { relative(from: source, to: $0, droppingMarkdownExtension: wiki) }
                case .attachment(let id):
                    return attachmentPaths[id].map { relative(from: source, to: $0, droppingMarkdownExtension: false) }
                case nil:
                    return nil
                }
            }
            // The library records the links that have a target key.
            let links = HaloMarkdown.parse(body).links.filter { $0.targetKey?.isEmpty == false }
            let rewritten: (text: String, linksLeft: Int)
            if let targets = targets(of: links, occurrences: occurrences, reviewed: reviewed) {
                rewritten = rewrite(body, links: links) {
                    path(to: targets[$0.range] ?? nil, wiki: $0.syntax == .wikilink)
                }
            } else {
                rewritten = (body, min(links.count, occurrences.count { path(to: $0.target) != nil }))
            }
            let text = FrontMatterEditor.setValue(.scalar(noteID), for: "halo-id", in: rewritten.text)
            return VaultExportFile(
                path: source, bytes: Data(text.utf8), linksLeftAsWritten: rewritten.linksLeft)
        }
    }

    /// The recorded target at each range, or nil when the ranges are not those of the note's links. 0.0.2 misplaced
    /// some Markdown links, and a library keeps its ranges until a note is saved again. Another link can be at such a
    /// range, so then no target of the note can be trusted.
    private static func targets(
        of links: [Link], occurrences: [VaultExportOccurrence], reviewed: Set<NSRange>
    ) -> [NSRange: VaultExportOccurrence.Target?]? {
        var targets: [NSRange: VaultExportOccurrence.Target?] = [:]
        for occurrence in occurrences {
            if let previous = targets.updateValue(occurrence.target, forKey: occurrence.range),
                previous != occurrence.target
            {
                return nil
            }
        }
        let ranges = Set(links.map(\.range))
        let recorded = Set(targets.keys)
        guard recorded.isSubset(of: ranges), ranges.isSubset(of: recorded.union(reviewed)) else { return nil }
        return targets
    }

    public static func plan(
        _ notes: [VaultExportNote], name: (String, String, String) -> String
    ) throws -> Plan {
        let placed = try placements(notes, name: name)
        let notePaths = Dictionary(uniqueKeysWithValues: placed.map { ($0.note.id, $0.path) })
        var attachmentPaths: [String: String] = [:]
        for item in placed {
            for attachment in item.attachments {
                guard let id = attachment.id else { throw VaultExportError.invalidPath }
                guard attachmentPaths.updateValue(attachment.file.path, forKey: id) == nil else {
                    throw VaultExportError.duplicateAttachment
                }
            }
        }
        return Plan(notePaths: notePaths, attachmentPaths: attachmentPaths)
    }

    public enum VaultExportError: Error, Equatable {
        case duplicateNote
        case duplicateAttachment
        case invalidPath
    }

    private struct Placed {
        var note: VaultExportNote
        var path: String
        var attachments: [(id: String?, file: VaultExportFile)]
    }

    private static func placements(
        _ notes: [VaultExportNote], name: (String, String, String) -> String
    ) throws -> [Placed] {
        var seen: Set<String> = []
        for note in notes {
            guard seen.insert(note.id).inserted else { throw VaultExportError.duplicateNote }
        }
        return try placement(notes, folders: folderPaths(notes, name: name), name: name)
    }

    private static func placement(
        _ notes: [VaultExportNote], folders: [String: String], name: (String, String, String) -> String
    ) throws -> [Placed] {
        var placed: [Placed] = []
        for note in notes.sorted(by: { ($0.folder, $0.title, $0.id) < ($1.folder, $1.title, $1.id) }) {
            let folder = folders[note.folder] ?? ""
            let fileName = try component(name(folder, note.title + ".md", note.id))
            let directory = try component(name(folder, String(fileName.dropLast(3)), note.id + "/attachments"))
            let notePath = joining(folder, fileName)
            let attachmentRoot = joining(folder, directory)
            var attachments: [(String?, VaultExportFile)] = []
            for attachment in note.attachments.sorted(by: { $0.name < $1.name }) {
                let identity = attachment.id ?? note.id + "/" + attachment.name
                let name = try component(name(attachmentRoot, attachment.name, identity))
                let output = VaultExportFile(path: joining(attachmentRoot, name), bytes: attachment.bytes)
                attachments.append((attachment.id, output))
            }
            placed.append(Placed(note: note, path: notePath, attachments: attachments))
        }
        return placed
    }

    private static func folderPaths(
        _ notes: [VaultExportNote], name: (String, String, String) -> String
    ) throws -> [String: String] {
        var mapped = ["": ""]
        let originals = Set(notes.map(\.folder)).sorted { lhs, rhs in
            let left = lhs.split(separator: "/").count
            let right = rhs.split(separator: "/").count
            if left != right { return left < right }
            return lhs < rhs
        }
        for original in originals where !original.isEmpty {
            let parts = original.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && !$0.contains("\0") }) else {
                throw VaultExportError.invalidPath
            }
            var built = ""
            for index in parts.indices {
                let prefix = parts[0...index].joined(separator: "/")
                if let known = mapped[prefix] {
                    built = known
                    continue
                }
                let component = try component(name(built, parts[index], "folder/" + prefix))
                built = joining(built, component)
                mapped[prefix] = built
            }
        }
        return mapped
    }

    private static func rewrite(
        _ body: String, from source: String, notes: [Placed]
    ) -> (text: String, linksLeft: Int) {
        let attachments = notes.flatMap(\.attachments).map(\.file)
        return rewrite(body, links: HaloMarkdown.parse(body).links) { link in
            guard let target = linkTarget(link) else { return nil }
            if let note = unique(notes, matching: target) {
                return relative(from: source, to: note.path, droppingMarkdownExtension: link.syntax == .wikilink)
            }
            if let path = uniqueAttachment(target, in: attachments) {
                return relative(from: source, to: path, droppingMarkdownExtension: false)
            }
            return nil
        }
    }

    private static func rewrite(
        _ body: String, links: [Link], destination: (Link) -> String?
    ) -> (text: String, linksLeft: Int) {
        let units = Array(body.utf16)
        var linksLeft = 0
        var edits: [(range: NSRange, replacement: String)] = []
        for link in links {
            guard link.scheme == nil, var written = destination(link) else { continue }
            guard safe(written), link.holdsTarget(in: units) else {
                linksLeft += 1
                continue
            }
            if link.syntax == .wikilink {
                if link.target.lowercased().hasSuffix(".md"), !written.lowercased().hasSuffix(".md") {
                    written += ".md"
                }
                if case .property = link.kind {
                    written = LinkRewriter.quoted(written, before: link.range.location, in: units)
                }
                edits.append((link.targetRange, written))
            } else {
                let fragment = link.target.split(separator: "#", maxSplits: 1).dropFirst().first.map { "#\($0)" } ?? ""
                let replacement = percent(written) + fragment
                let angled = units[link.targetRange.location - 1] == Unit.lessThan
                if Link.destination(replacement, angled: angled) == replacement {
                    edits.append((link.targetRange, replacement))
                } else {
                    linksLeft += 1
                }
            }
        }
        return (VaultLinks.rewriting(edits, in: body).text, linksLeft)
    }

    private static func unique(_ notes: [Placed], matching target: String) -> Placed? {
        let name = target.split(separator: "/").last.map(String.init) ?? target
        let bare = name.lowercased().hasSuffix(".md") ? String(name.dropLast(3)) : name
        let title = TitleKey.make(bare)
        let hits: [Placed]
        if target.contains("/") {
            let folder = target.split(separator: "/").dropLast().joined(separator: "/")
            let folderKey = TitleKey.make(folder)
            hits = notes.filter {
                TitleKey.make($0.note.title) == title && TitleKey.make($0.note.folder) == folderKey
            }
        } else {
            hits = notes.filter { TitleKey.make($0.note.title) == title }
        }
        return hits.count == 1 ? hits[0] : nil
    }

    private static func uniqueAttachment(_ target: String, in files: [VaultExportFile]) -> String? {
        let name = TitleKey.make(target.split(separator: "/").last.map(String.init) ?? target)
        let hits = files.filter { TitleKey.make(($0.path as NSString).lastPathComponent) == name }
        return hits.count == 1 ? hits[0].path : nil
    }

    private static func linkTarget(_ link: Link) -> String? {
        if link.scheme != nil { return nil }
        switch link.syntax {
        case .autolink, .url:
            return nil
        case .wikilink:
            return link.target.isEmpty ? nil : link.target
        case .markdown:
            let path = link.target.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
            let decoded = path.removingPercentEncoding ?? path
            return decoded.isEmpty ? nil : decoded
        }
    }

    private static func relative(from source: String, to target: String, droppingMarkdownExtension: Bool) -> String {
        let from = source.split(separator: "/").dropLast().map(String.init)
        var toParts = target.split(separator: "/").map(String.init)
        if droppingMarkdownExtension, let last = toParts.last, last.lowercased().hasSuffix(".md") {
            toParts[toParts.count - 1] = String(last.dropLast(3))
        }
        var shared = 0
        while shared < from.count, shared < toParts.count, from[shared] == toParts[shared] { shared += 1 }
        return (Array(repeating: "..", count: from.count - shared) + toParts[shared...]).joined(separator: "/")
    }

    private static func component(_ name: String) throws -> String {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\0"), name != ".", name != ".." else {
            throw VaultExportError.invalidPath
        }
        return name
    }

    private static func joining(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : parent + "/" + name
    }

    private static func safe(_ text: String) -> Bool {
        !text.isEmpty && !text.contains { "[]|#\n\r".contains($0) }
    }

    private static func percent(_ path: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~/")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }
}
