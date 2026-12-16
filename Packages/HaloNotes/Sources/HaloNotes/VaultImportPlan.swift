import Foundation

/// One read-only classification of a vault listing. The source folder is not opened here.
/// One note ready to copy into Halo: its source path, the title that avoids collisions,
/// and the body with links rewritten to those titles.
public struct VaultPreparedNote: Sendable, Equatable {
    public var path: String
    public var title: String
    public var body: String

    public init(path: String, title: String, body: String) {
        self.path = path
        self.title = title
        self.body = body
    }
}

public struct VaultImportPlan: Sendable, Equatable {
    /// Markdown notes, relative to the vault root.
    public var notes: [String]
    /// Attachment folder path to the note it belongs to. Apple Notes exports a folder
    /// with the note's name beside the Markdown file.
    public var attachmentFolders: [String: String]
    /// `.canvas` and `.base` files kept as inert bytes.
    public var opaque: [String]
    /// Everything else, including hidden and control trees.
    public var skipped: [String]

    public init(
        notes: [String], attachmentFolders: [String: String], opaque: [String], skipped: [String]
    ) {
        self.notes = notes
        self.attachmentFolders = attachmentFolders
        self.opaque = opaque
        self.skipped = skipped
    }
}

/// Prepared notes plus the paths refused for size or for bytes that are not UTF-8.
/// Nothing here is written to the library.
public struct VaultPreparation: Sendable, Equatable {
    public var notes: [VaultPreparedNote]
    public var oversized: [String]
    public var unreadable: [String]

    public init(notes: [VaultPreparedNote], oversized: [String], unreadable: [String] = []) {
        self.notes = notes
        self.oversized = oversized
        self.unreadable = unreadable
    }
}

public enum VaultImportPlanner {
    /// A note larger than this is skipped before title assignment. Matches the editor's
    /// per-file ceiling.
    public static let noteByteLimit = 100_000_000

    /// Classifies the listing, drops notes that are not strict UTF-8 or that exceed the
    /// byte ceiling, assigns titles, then rewrites links. Invalid bytes are not replaced.
    public static func prepare(
        files: [String: Data], directories: [String] = [], taken: Set<String> = [],
        byteLimit: Int = noteByteLimit
    ) -> VaultPreparation {
        let plan = plan(files: Array(files.keys), directories: directories)
        var text: [String: String] = [:]
        var unreadable: [String] = []
        for path in plan.notes {
            guard let data = files[path], let decoded = decode(data) else {
                unreadable.append(path)
                continue
            }
            text[path] = decoded
        }
        let prepared = prepare(
            files: text, directories: directories, taken: taken, byteLimit: byteLimit)
        return VaultPreparation(
            notes: prepared.notes, oversized: prepared.oversized, unreadable: unreadable)
    }

    /// Classifies the listing, drops oversized notes, assigns titles, then rewrites links.
    /// `files` maps a relative path to its text. Hidden trees are ignored.
    public static func prepare(
        files: [String: String], directories: [String] = [], taken: Set<String> = [],
        byteLimit: Int = noteByteLimit
    ) -> VaultPreparation {
        let plan = plan(files: Array(files.keys), directories: directories)
        let accepted = plan.notes.filter { (files[$0]?.utf8.count ?? 0) <= byteLimit }
        let oversized = plan.notes.filter { (files[$0]?.utf8.count ?? 0) > byteLimit }
        let titles = Dictionary(
            uniqueKeysWithValues: VaultTitles.assign(accepted, taken: taken).map { ($0.path, $0.title) })
        let notes = accepted.map { path in
            let body = files[path] ?? ""
            let rewritten = VaultLinks.rewritingImport(
                in: body, from: path, notes: accepted, taken: taken)
            return VaultPreparedNote(path: path, title: titles[path] ?? path, body: rewritten.text)
        }
        return VaultPreparation(notes: notes, oversized: oversized)
    }

    public static func plan(files: [String], directories: [String]) -> VaultImportPlan {
        var notes: [String] = []
        var opaque: [String] = []
        var skipped: [String] = []
        var noteByFolder: [String: String] = [:]
        for file in files.sorted() {
            guard let relative = cleaned(file) else {
                skipped.append(file)
                continue
            }
            if isHiddenTree(relative) {
                skipped.append(relative)
            } else if relative.lowercased().hasSuffix(".md") {
                notes.append(relative)
                noteByFolder[parentKey(relative) + "/" + stem(relative)] = relative
            } else if isOpaque(relative) {
                opaque.append(relative)
            } else {
                skipped.append(relative)
            }
        }
        var attachments: [String: String] = [:]
        for directory in directories.sorted() {
            guard let relative = cleaned(directory), !isHiddenTree(relative) else { continue }
            let key = parentKey(relative) + "/" + (relative.split(separator: "/").last.map(String.init) ?? "")
            if let note = noteByFolder[key] { attachments[relative] = note }
        }
        return VaultImportPlan(
            notes: notes, attachmentFolders: attachments, opaque: opaque, skipped: skipped)
    }

    /// Strict UTF-8. A leading byte order mark is kept, because `String`'s UTF-8
    /// decoder drops that signature and a later rewrite must still see it.
    private static func decode(_ data: Data) -> String? {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if data.starts(with: [0xEF, 0xBB, 0xBF]), !text.hasPrefix("\u{FEFF}") {
            text.insert("\u{FEFF}", at: text.startIndex)
        }
        return text
    }

    private static func cleaned(_ path: String) -> String? {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        if trimmed.isEmpty || trimmed.hasPrefix("/") || trimmed.contains("\0") || trimmed.contains("..") {
            return nil
        }
        return trimmed
    }

    private static func isHiddenTree(_ path: String) -> Bool {
        path.split(separator: "/").contains { part in
            part.hasPrefix(".") || part.caseInsensitiveCompare(".git") == .orderedSame
                || part.caseInsensitiveCompare(".obsidian") == .orderedSame
        }
    }

    private static func isOpaque(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.hasSuffix(".canvas") || lower.hasSuffix(".base")
    }

    private static func stem(_ path: String) -> String {
        var name = path.split(separator: "/").last.map(String.init) ?? path
        if name.lowercased().hasSuffix(".md") { name.removeLast(3) }
        return name
    }

    private static func parentKey(_ path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }
}
