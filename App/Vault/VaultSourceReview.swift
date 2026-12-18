import CryptoKit
import Darwin
import Foundation
import HaloCore
import HaloData
import HaloNotes

/// Read-only input to import review. Each accepted path is bound to the bytes read from the picked root.
nonisolated struct VaultSourceReview: Sendable {
    struct Entry: Sendable, Equatable {
        let entryID = UUID().uuidString.lowercased()
        let objectID = UUID().uuidString.lowercased()
    }

    struct Occurrence: Sendable, Equatable {
        let targetRange: NSRange
        /// Nil is explicitly unresolved. Never look up a library title for this occurrence.
        let targetNoteID: String?
    }

    struct VerifiedBatch: Sendable {
        struct Note: Sendable {
            let note: VaultImportNote
            let attachments: [VaultImportAttachment]
        }

        struct Asset: Sendable {
            let asset: VaultSourceAsset
            let bytes: Data
        }

        let notes: [Note]
        let assets: [Asset]
    }

    let preparation: VaultPreparation
    let sourceID = UUID().uuidString.lowercased()
    /// Path keys live only for this review. Retries reuse the same opaque IDs.
    let entries: [String: Entry]
    let occurrences: [String: [Occurrence]]
    var digests: [String: Data] { fingerprints.mapValues(\.digest) }

    private let root: VaultRoot
    private let inventory: VaultRoot.Inventory
    private let fingerprints: [String: Fingerprint]

    enum RevalidationError: Error { case sourceChanged }

    private struct Fingerprint: Equatable {
        let size: Int
        let digest: Data
    }

    static func prepare(
        in root: VaultRoot, taken: Set<String>, byteBudget: Int,
        waitForWork: VaultExchange.Wait = { try Task.checkCancellation() }
    ) async throws -> VaultSourceReview {
        guard byteBudget >= 0 else { throw VaultPathError.invalidPath }
        try await waitForWork()
        let inventory = try await root.scan(waitForWork: waitForWork)
        VaultWorkTrace.count(.scanned, by: inventory.files.count)
        try await waitForWork()
        let plan = VaultWorkTrace.measure {
            VaultImportPlanner.plan(files: inventory.files, directories: inventory.directories)
        }
        var remaining = byteBudget
        var loaded: [String: Data] = [:]
        var fingerprints: [String: Fingerprint] = [:]
        var oversized: Set<String> = []
        var unavailable: Set<String> = []

        func bytesAt(_ path: String, limit: Int) async throws -> Data? {
            try Task.checkCancellation()
            if let cached = loaded[path] {
                guard cached.count <= limit else {
                    oversized.insert(path)
                    return nil
                }
                return cached
            }
            if oversized.contains(path) || unavailable.contains(path) { return nil }
            do {
                let file = try await read(path, from: root, limit: min(remaining, limit), waitForWork: waitForWork)
                loaded[path] = file.bytes
                fingerprints[path] = file.fingerprint
                remaining -= file.bytes.count
                return file.bytes
            } catch is CancellationError {
                throw CancellationError()
            } catch ReadError.tooLarge {
                oversized.insert(path)
                return nil
            } catch {
                unavailable.insert(path)
                return nil
            }
        }

        for path in plan.notes { _ = try await bytesAt(path, limit: VaultImportPlanner.noteByteLimit) }
        try await waitForWork()
        var preparation = try await VaultImportPlanner.prepare(
            listing: inventory.files, directories: inventory.directories, noteBytes: loaded, taken: taken,
            readAttachment: { try await bytesAt($0, limit: LocalStore.vaultImportAssetByteLimit) })
        VaultWorkTrace.count(.parsed, by: preparation.notes.count)
        var opaque: [String] = []
        for path in preparation.opaque {
            if try await bytesAt(path, limit: LocalStore.vaultImportAssetByteLimit) != nil { opaque.append(path) }
        }
        preparation.opaque = opaque
        preparation.oversized = oversized.sorted()
        preparation.unreadable.removeAll { oversized.contains($0) }
        preparation.skipped = Set(preparation.skipped).union(inventory.skipped).union(unavailable).sorted()
        let accepted = Set(preparation.notes.map(\.path))
            .union(preparation.attachments.map(\.path)).union(preparation.opaque)
        try Task.checkCancellation()
        let entries = Dictionary(uniqueKeysWithValues: accepted.map { ($0, Entry()) })
        var noteIDs: [String: String] = [:]
        for note in preparation.notes {
            noteIDs[note.title] = entries[note.path]?.objectID
        }
        var occurrences: [String: [Occurrence]] = [:]
        for note in preparation.notes {
            occurrences[note.path] = note.occurrences.map { occurrence in
                let target: String?
                switch occurrence.status {
                case .resolved(let title): target = noteIDs[title]
                case .tied, .unresolved: target = nil
                }
                return Occurrence(targetRange: occurrence.range, targetNoteID: target)
            }
        }
        return VaultSourceReview(
            preparation: preparation, entries: entries, occurrences: occurrences, root: root, inventory: inventory,
            fingerprints: fingerprints.filter { accepted.contains($0.key) })
    }

    /// Resolve consent only after checking the complete reviewed batch.
    func verify(
        trustingText: Bool, waitForWork: VaultExchange.Wait = { try Task.checkCancellation() }
    ) async throws -> VerifiedBatch {
        let payloads = try await revalidate(waitForWork: waitForWork)
        let attachmentsByNote = Dictionary(grouping: preparation.attachments, by: \.notePath)
        var notes: [VerifiedBatch.Note] = []
        for note in preparation.notes {
            try await waitForWork()
            guard let entry = entries[note.path], let links = occurrences[note.path] else {
                throw RevalidationError.sourceChanged
            }
            var attachments: [VaultImportAttachment] = []
            var names: [String: String] = [:]
            var idsByName: [String: UUID] = [:]
            for file in attachmentsByNote[note.path] ?? [] {
                guard let accepted = entries[file.path], let id = UUID(uuidString: accepted.objectID),
                    let bytes = payloads[file.path]
                else { throw RevalidationError.sourceChanged }
                let name = try Self.attachmentName(file.path, contentType: file.contentType, id: accepted.objectID)
                names[file.path] = name
                idsByName[name] = id
                attachments.append(
                    VaultImportAttachment(id: id, name: name, contentType: file.contentType, bytes: bytes))
            }
            let rewritten = VaultLinks.importingAttachments(
                in: note.body, from: note.path, names: names, preserving: Set(links.map(\.targetRange)))
            var bindings: [(range: NSRange, value: VaultImportNote.Occurrence)] = links.map { link in
                let range = Self.shift(link.targetRange, by: rewritten.change.replacements)
                return (range, .init(targetRange: range, targetNoteID: link.targetNoteID))
            }
            for link in rewritten.occurrences {
                guard case .resolved(let name) = link.status, let id = idsByName[name] else { continue }
                bindings.append((link.range, .init(targetRange: link.range, targetNoteID: nil, targetAttachmentID: id)))
            }
            let entryNote = try VaultImportNote(
                sourceID: sourceID, entryID: entry.entryID, noteID: entry.objectID, title: note.title,
                body: rewritten.change.text, folders: Array(VaultPathPolicy.components(note.path).dropLast()),
                clipping: Self.isClipping(note.body), trustedText: trustingText,
                occurrences: bindings.sorted { $0.range.location < $1.range.location }.map(\.value))
            notes.append(VerifiedBatch.Note(note: entryNote, attachments: attachments))
        }
        let assets = try preparation.opaque.map { path in
            try Task.checkCancellation()
            guard let entry = entries[path], let id = UUID(uuidString: entry.objectID),
                let bytes = payloads[path],
                let kind = VaultSourceAsset.Kind(rawValue: (path as NSString).pathExtension.lowercased())
            else { throw RevalidationError.sourceChanged }
            return VerifiedBatch.Asset(
                asset: VaultSourceAsset(
                    id: id, sourceID: sourceID, entryID: entry.entryID, originalRelativeName: path, kind: kind),
                bytes: bytes)
        }
        return VerifiedBatch(notes: notes, assets: assets)
    }

    private static func shift(_ range: NSRange, by replacements: [TextChange.Replacement]) -> NSRange {
        let delta = replacements.reduce(0) { offset, edit in
            NSMaxRange(edit.original) <= range.location ? offset + edit.updated.length - edit.original.length : offset
        }
        return NSRange(location: range.location + delta, length: range.length)
    }

    private static func attachmentName(_ path: String, contentType: String, id: String) throws -> String {
        let ext: String
        switch contentType {
        case "image/png": ext = "png"
        case "image/jpeg": ext = "jpg"
        case "image/heic": ext = "heic"
        case "image/gif": ext = "gif"
        case "image/webp": ext = "webp"
        case "image/tiff": ext = "tiff"
        case "application/pdf": ext = "pdf"
        default: throw RevalidationError.sourceChanged
        }
        let last = (path as NSString).lastPathComponent
        let stem = (last as NSString).deletingPathExtension.prefix(64).map { character in
            character.isASCII && (character.isLetter || character.isNumber || character == "-") ? character : "-"
        }
        return "\(String(stem))-\(id).\(ext)"
    }

    private static func isClipping(_ body: String) -> Bool {
        FrontMatterReader.read(body).contains { property in
            guard property.nameKey == "source", case .scalar(let value) = property.value,
                let url = URLComponents(string: value), let scheme = url.scheme?.lowercased()
            else { return false }
            return (scheme == "https" || scheme == "http") && url.host?.isEmpty == false
        }
    }

    /// Returns the exact reviewed payloads for staging. Read each through the retained
    /// capability and keep the checked bytes so staging never needs to reopen the source.
    func revalidate(waitForWork: VaultExchange.Wait = { try Task.checkCancellation() }) async throws -> [String: Data] {
        do {
            try await waitForWork()
            guard try await root.scan(waitForWork: waitForWork) == inventory else {
                throw RevalidationError.sourceChanged
            }
            var verified: [String: Data] = [:]
            for (path, expected) in fingerprints {
                let file = try await Self.read(path, from: root, limit: expected.size, waitForWork: waitForWork)
                guard file.fingerprint == expected else { throw RevalidationError.sourceChanged }
                verified[path] = file.bytes
            }
            try await waitForWork()
            guard try await root.scan(waitForWork: waitForWork) == inventory else {
                throw RevalidationError.sourceChanged
            }
            return verified
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw RevalidationError.sourceChanged
        }
    }

    private enum ReadError: Error { case tooLarge }

    private static func read(
        _ path: String, from root: VaultRoot, limit: Int, waitForWork: VaultExchange.Wait
    ) async throws -> (bytes: Data, fingerprint: Fingerprint) {
        try await waitForWork()
        let handle = try root.payloadHandle(path)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw VaultPathError.io }
        guard info.st_size >= 0, info.st_size <= limit else { throw ReadError.tooLarge }
        let expected = Int(info.st_size)
        var bytes = Data()
        bytes.reserveCapacity(expected)
        var hash = SHA256()
        while true {
            try await waitForWork()
            let read = try VaultWorkTrace.measure {
                guard let chunk = try VaultRoot.readChunk(handle), !chunk.isEmpty else { return false }
                guard chunk.count <= expected - bytes.count else { throw VaultPathError.io }
                hash.update(data: chunk)
                bytes.append(chunk)
                return true
            }
            if !read { break }
        }
        guard bytes.count == expected else { throw VaultPathError.io }
        return (bytes, Fingerprint(size: bytes.count, digest: Data(hash.finalize())))
    }
}
