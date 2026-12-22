import CryptoKit
import Foundation
import HaloCore
import HaloData
import HaloNotes

/// Plans the Obsidian layout and writes current files into caller-owned private staging.
nonisolated enum VaultObsidianExport {
    static func files(_ notes: [VaultExportNote]) throws -> [VaultExportFile] {
        var allocator = Allocator()
        return try VaultMarkdownExport.files(notes) { allocator.allocate($0, $1, $2) }
    }

    static func plan(_ notes: [VaultExportNote]) throws -> VaultMarkdownExport.Plan {
        var allocator = Allocator()
        return try VaultMarkdownExport.plan(notes) { allocator.allocate($0, $1, $2) }
    }

    struct Snapshot: Sendable {
        let layout: VaultMarkdownExport.Plan
        let paths: [String]
        /// Links to exported notes and attachments that stayed as the notes wrote them.
        let linksLeftAsWritten: Int
    }

    /// Plans the snapshot from IDs, then writes one current note or asset at a time.
    @discardableResult
    static func writeCurrent(
        from store: LocalStore, into staging: VaultRoot, includeHistory: Bool = false,
        waitForWork: @Sendable () async throws -> Void
    ) async throws -> Snapshot {
        let folders = try await collect(
            id: { $0.id }, waitForWork: waitForWork,
            page: { cursor in try await store.vaultFolderExportPage(after: cursor) })
        let byFolder = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        let assets = try await collect(
            id: { $0.id }, waitForWork: waitForWork,
            page: { cursor in try await store.vaultNativeAttachmentExportPage(after: cursor, currentOnly: true) })
        let attachments = Dictionary(grouping: assets, by: \.noteID)
        var layouts: [VaultExportNote] = []
        var cursor: String?
        while true {
            try await waitForWork()
            try Task.checkCancellation()
            let page = try await store.vaultNoteExportPage(after: cursor)
            guard !page.isEmpty else { break }
            for note in page {
                let owned = (attachments[note.id] ?? []).map {
                    VaultExportAttachment(name: $0.name, bytes: Data(), id: $0.id)
                }
                try layouts.append(
                    VaultExportNote(
                        id: note.id, title: note.title ?? "Untitled", folder: path(to: note.folderID, in: byFolder),
                        body: "", attachments: owned))
            }
            cursor = page.last?.id
        }
        var allocator = Allocator()
        var layout = try VaultMarkdownExport.plan(layouts) { allocator.allocate($0, $1, $2) }
        if includeHistory {
            let retained = try await collect(
                id: { $0.id }, waitForWork: waitForWork,
                page: { cursor in try await store.vaultNativeAttachmentExportPage(after: cursor) })
            let olderOnly = retained.filter { layout.attachmentPaths[$0.id] == nil }
            if !olderOnly.isEmpty {
                let folder = allocator.allocate("", "Retained Assets", "retained-assets")
                var paths: [String: String] = [:]
                for asset in olderOnly {
                    paths[asset.id] = folder + "/" + allocator.allocate(folder, asset.name, asset.id)
                }
                layout = try layout.addingHistoricalAttachments(paths)
            }
        }
        let links = try await collect(
            id: { $0.cursor }, waitForWork: waitForWork,
            page: { cursor in try await store.vaultNoteLinkExportPage(after: cursor, currentOnly: true) })
        let byNote = Dictionary(grouping: links, by: \.noteID)
        var currentPaths: [String] = []
        var linksLeftAsWritten = 0
        cursor = nil
        while true {
            try await waitForWork()
            try Task.checkCancellation()
            let page = try await store.vaultNoteExportPage(after: cursor)
            guard !page.isEmpty else { break }
            for note in page {
                try await waitForWork()
                let occurrences = (byNote[note.id] ?? [])
                    .filter { $0.versionID == note.currentVersionID }.compactMap(occurrence)
                let file = try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) {
                    try layout.render(noteID: note.id, body: note.body, occurrences: occurrences)
                }
                try await VaultSnapshotWriter.stageFile(file, into: staging, waitForWork: waitForWork)
                currentPaths.append(file.path)
                linksLeftAsWritten += file.linksLeftAsWritten
                VaultWorkTrace.count(.markdownBytes, by: file.bytes.count)
            }
            cursor = page.last?.id
        }
        for asset in assets {
            try await waitForWork()
            guard let path = layout.attachmentPaths[asset.id],
                let bytes = try await store.vaultNativeAttachmentBytes(id: asset.id, waitForWork: waitForWork),
                bytes.count == asset.byteCount
            else { throw VaultPathError.io }
            try await VaultSnapshotWriter.stageFile(
                VaultExportFile(path: path, bytes: bytes), into: staging, waitForWork: waitForWork)
            currentPaths.append(path)
        }
        return Snapshot(layout: layout, paths: currentPaths, linksLeftAsWritten: linksLeftAsWritten)
    }

    static func occurrence(_ link: VaultNoteLinkExportRow) -> VaultExportOccurrence? {
        let range = NSRange(location: link.start, length: link.end - link.start)
        if let target = link.targetNoteID { return .init(range: range, target: .note(target)) }
        if let target = link.targetAttachmentID { return .init(range: range, target: .attachment(target)) }
        return nil
    }

    static func collect<Row: Sendable>(
        id: (Row) -> String, waitForWork: @Sendable () async throws -> Void,
        page read: (String?) async throws -> [Row]
    ) async throws -> [Row] {
        var rows: [Row] = []
        var cursor: String?
        while true {
            try await waitForWork()
            try Task.checkCancellation()
            let page = try await read(cursor)
            guard let last = page.last else { return rows }
            rows.append(contentsOf: page)
            cursor = id(last)
        }
    }

    private static func path(to folderID: String?, in folders: [String: VaultOrganizationExport.Folder]) throws
        -> String
    {
        var components: [String] = []
        var visited: Set<String> = []
        var next = folderID
        while let id = next {
            guard visited.insert(id).inserted, let folder = folders[id] else { throw VaultPathError.invalidPath }
            components.append(folder.name)
            next = folder.parentID
        }
        return components.reversed().joined(separator: "/")
    }

    private struct Allocator {
        private var parents: [String: VaultNameAllocator] = [:]

        mutating func allocate(_ parent: String, _ proposed: String, _ identity: String) -> String {
            var allocator = parents[parent] ?? VaultNameAllocator()
            let readable = String(proposed.map { "[]#|".contains($0) ? "-" : $0 })
            let name = allocator.allocate(readable, id: stableID(identity))
            parents[parent] = allocator
            return name
        }
    }

    private static func stableID(_ text: String) -> UUID {
        if let existing = UUID(uuidString: text) { return existing }
        let digest = Array(SHA256.hash(data: Data(text.utf8)))
        return UUID(
            uuid: (
                digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
            ))
    }
}
