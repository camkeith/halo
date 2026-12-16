import Foundation

/// One read-only classification of a vault listing. The source folder is not opened here.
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

public enum VaultImportPlanner {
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
