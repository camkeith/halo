import Foundation
import HaloCore

/// One read-only classification of a vault listing. The source folder is not opened here.
/// One note ready to copy into Halo: its source path, the title that avoids collisions,
/// and the body with links rewritten to those titles.
public struct VaultPreparedNote: Sendable, Equatable {
    public var path: String
    public var title: String
    public var body: String
    /// Note links in `body`, including ones left unresolved.
    public var occurrences: [VaultOccurrence]

    public init(path: String, title: String, body: String, occurrences: [VaultOccurrence] = []) {
        self.path = path
        self.title = title
        self.body = body
        self.occurrences = occurrences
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
    public var skipped: [String]
    public var opaque: [String]
    /// Source paths whose allocated title is not the file's own name.
    public var conflicts: [String]
    public var attachmentFolders: [String: String]
    /// Local images and PDFs the editor can store, named by the note that references them.
    public var attachments: [VaultAttachment]
    /// Referenced files that are missing, ambiguous, the wrong type, or over the byte ceiling.
    public var rejectedAttachments: [String]

    public init(
        notes: [VaultPreparedNote], oversized: [String], unreadable: [String] = [],
        skipped: [String] = [], opaque: [String] = [], conflicts: [String] = [],
        attachmentFolders: [String: String] = [:], attachments: [VaultAttachment] = [],
        rejectedAttachments: [String] = []
    ) {
        self.notes = notes
        self.oversized = oversized
        self.unreadable = unreadable
        self.skipped = skipped
        self.opaque = opaque
        self.conflicts = conflicts
        self.attachmentFolders = attachmentFolders
        self.attachments = attachments
        self.rejectedAttachments = rejectedAttachments
    }
}

/// One supported file a note embeds or that sits in that note's Apple Notes attachment folder.
public struct VaultAttachment: Sendable, Equatable {
    public var path: String
    public var notePath: String
    public var contentType: String

    public init(path: String, notePath: String, contentType: String) {
        self.path = path
        self.notePath = notePath
        self.contentType = contentType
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
        prepare(
            listing: Array(files.keys), directories: directories, noteBytes: files, taken: taken, byteLimit: byteLimit
        ) { files[$0] }
    }

    /// The listing can be resolved without loading its payloads. Read attachment bytes only when a note claims them.
    public static func prepare(
        listing: [String], directories: [String], noteBytes: [String: Data], taken: Set<String> = [],
        byteLimit: Int = noteByteLimit, attachmentBytes: (String) throws -> Data?
    ) rethrows -> VaultPreparation {
        let (prepared, claims) = prepareListing(listing, directories, noteBytes, taken, byteLimit)
        var attachments: [VaultAttachment] = []
        var rejected = claims.rejected
        for claim in claims.files {
            if let attachment = checkedAttachment(claim, bytes: try attachmentBytes(claim.path), limit: byteLimit) {
                attachments.append(attachment)
            } else {
                rejected.append(claim.path)
            }
        }
        return finishAttachments(prepared, attachments, rejected)
    }

    /// The app can pause file reading between chunks while continuing to use the same review rules.
    public static func prepare(
        listing: [String], directories: [String], noteBytes: [String: Data], taken: Set<String>,
        byteLimit: Int = noteByteLimit, readAttachment: (String) async throws -> Data?
    ) async rethrows -> VaultPreparation {
        let (prepared, claims) = VaultWorkTrace.measure {
            prepareListing(listing, directories, noteBytes, taken, byteLimit)
        }
        var attachments: [VaultAttachment] = []
        var rejected = claims.rejected
        for claim in claims.files {
            let bytes = try await readAttachment(claim.path)
            if let attachment = checkedAttachment(claim, bytes: bytes, limit: byteLimit) {
                attachments.append(attachment)
            } else {
                rejected.append(claim.path)
            }
        }
        return VaultWorkTrace.measure { finishAttachments(prepared, attachments, rejected) }
    }

    private static func prepareListing(
        _ listing: [String], _ directories: [String], _ noteBytes: [String: Data], _ taken: Set<String>,
        _ byteLimit: Int
    ) -> (VaultPreparation, AttachmentClaims) {
        let plan = plan(files: listing, directories: directories)
        var text: [String: String] = [:]
        var unreadable: [String] = []
        for path in plan.notes {
            guard let data = noteBytes[path], let decoded = decode(data) else {
                unreadable.append(path)
                continue
            }
            text[path] = decoded
        }
        let prepared = finish(plan: plan, text: text, taken: taken, byteLimit: byteLimit, unreadable: unreadable)
        return (prepared, attachmentClaims(files: listing, plan: plan, notes: text))
    }

    private static func finishAttachments(
        _ preparation: VaultPreparation, _ attachments: [VaultAttachment], _ rejected: [String]
    ) -> VaultPreparation {
        var prepared = preparation
        prepared.attachments = attachments.sorted { ($0.path, $0.notePath) < ($1.path, $1.notePath) }
        prepared.rejectedAttachments = Array(Set(rejected)).sorted()
        let attachmentPaths = Set(attachments.map(\.path))
        prepared.skipped.removeAll { attachmentPaths.contains($0) }
        let byNote = Dictionary(grouping: attachments, by: \.notePath)
        prepared.notes = prepared.notes.map { note in
            let paths = (byNote[note.path] ?? []).map(\.path)
            guard !paths.isEmpty else { return note }
            let index = VaultLinks.SourceIndex(paths)
            let units = Array(note.body.utf16)
            let attachmentRanges = Set(
                HaloMarkdown.parse(note.body).links.compactMap { link -> NSRange? in
                    // A link the import leaves as written stays among the unresolved ones.
                    guard link.holdsTarget(in: units), let target = VaultLinks.resolvableTarget(link),
                        case .note = index.resolveAttachment(target, from: note.path, syntax: link.syntax)
                    else { return nil }
                    return link.targetRange
                })
            var note = note
            note.occurrences.removeAll { occurrence in
                if case .unresolved = occurrence.status { return attachmentRanges.contains(occurrence.range) }
                return false
            }
            return note
        }
        return prepared
    }

    /// Classifies the listing, drops oversized notes, assigns titles, then rewrites links.
    /// `files` maps a relative path to its text. Hidden trees are ignored.
    public static func prepare(
        files: [String: String], directories: [String] = [], taken: Set<String> = [],
        byteLimit: Int = noteByteLimit
    ) -> VaultPreparation {
        let plan = plan(files: Array(files.keys), directories: directories)
        return finish(plan: plan, text: files, taken: taken, byteLimit: byteLimit, unreadable: [])
    }

    private static func finish(
        plan: VaultImportPlan, text: [String: String], taken: Set<String>, byteLimit: Int, unreadable: [String]
    ) -> VaultPreparation {
        let accepted = plan.notes.filter { path in
            guard let body = text[path] else { return false }
            return body.utf8.count <= byteLimit
        }
        let oversized = plan.notes.filter { path in
            guard let body = text[path] else { return false }
            return body.utf8.count > byteLimit
        }
        let titles = Dictionary(
            uniqueKeysWithValues: VaultTitles.assign(accepted, taken: taken).map { ($0.path, $0.title) })
        let index = VaultLinks.SourceIndex(accepted)
        let notes = accepted.map { path in
            let imported = VaultLinks.importing(
                in: text[path] ?? "", from: path, index: index, titles: titles)
            return VaultPreparedNote(
                path: path, title: titles[path] ?? path, body: imported.change.text,
                occurrences: imported.occurrences)
        }
        return VaultPreparation(
            notes: notes, oversized: oversized, unreadable: unreadable, skipped: plan.skipped,
            opaque: plan.opaque, conflicts: notes.filter { $0.title != stem($0.path) }.map(\.path),
            attachmentFolders: plan.attachmentFolders)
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

    private typealias AttachmentClaim = (path: String, notePath: String)

    private struct AttachmentClaims {
        var files: [AttachmentClaim] = []
        var rejected: [String] = []
    }

    private static func attachmentClaims(files: [String], plan: VaultImportPlan, notes: [String: String])
        -> AttachmentClaims
    {
        let notePaths = Set(plan.notes)
        let candidates = files.filter { path in
            guard let relative = cleaned(path), !isHiddenTree(relative), !notePaths.contains(relative) else {
                return false
            }
            return !isOpaque(relative)
        }.sorted()
        let notesIndex = VaultLinks.SourceIndex(plan.notes)
        let attachmentIndex = VaultLinks.SourceIndex(candidates)
        var result = AttachmentClaims()
        var seen = Set<String>()

        func claim(_ path: String, note: String) {
            let key = note + "\0" + path
            if seen.insert(key).inserted { result.files.append((path, note)) }
        }

        for (folder, note) in plan.attachmentFolders.sorted(by: { $0.key < $1.key }) where notes[note] != nil {
            for path in candidates where path.hasPrefix(folder + "/") {
                claim(path, note: note)
            }
        }
        for note in plan.notes where notes[note] != nil {
            for link in HaloMarkdown.parse(notes[note] ?? "").links {
                guard link.kind == .embed || hasAttachmentExtension(link.target) else { continue }
                guard link.scheme == nil, let target = VaultLinks.resolvableTarget(link) else { continue }
                if case .note = notesIndex.resolve(target, from: note) { continue }
                switch attachmentIndex.resolveAttachment(target, from: note, syntax: link.syntax) {
                case .note(let path):
                    claim(path, note: note)
                case .tied, .unresolved:
                    result.rejected.append(target)
                }
            }
        }
        return result
    }

    /// Images and PDFs the notes editor stores. The type comes from the bytes, not the name.
    private static func checkedAttachment(_ claim: AttachmentClaim, bytes: Data?, limit: Int) -> VaultAttachment? {
        guard let bytes, bytes.count <= limit, let type = sniffedType(bytes) else { return nil }
        return VaultAttachment(path: claim.path, notePath: claim.notePath, contentType: type)
    }

    private static func hasAttachmentExtension(_ target: String) -> Bool {
        let name = target.split(separator: "/").last.map(String.init) ?? target
        let lower = name.lowercased()
        return [".png", ".jpg", ".jpeg", ".heic", ".gif", ".webp", ".tif", ".tiff", ".pdf"].contains {
            lower.hasSuffix($0)
        }
    }

    /// PNG, JPEG, GIF, PDF, WebP, TIFF and HEIC. Anything else is refused, whatever its name says.
    private static func sniffedType(_ data: Data) -> String? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if data.starts(with: Data("GIF8".utf8)) { return "image/gif" }
        if data.starts(with: Data("%PDF".utf8)) { return "application/pdf" }
        if data.count >= 12, data.starts(with: Data("RIFF".utf8)),
            data.subdata(in: 8..<12) == Data("WEBP".utf8)
        {
            return "image/webp"
        }
        if data.starts(with: [0x49, 0x49, 0x2A, 0x00]) || data.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) {
            return "image/tiff"
        }
        if data.count >= 12, data.subdata(in: 4..<8) == Data("ftyp".utf8) {
            let brand = String(data: data.subdata(in: 8..<12), encoding: .ascii) ?? ""
            if ["heic", "heix", "hevc", "hevx", "mif1", "msf1"].contains(brand) { return "image/heic" }
        }
        return nil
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
