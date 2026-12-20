import Foundation
import HaloData
import HaloNotes

/// Replays eligible versions in journal groups without retaining their bodies between commits.
nonisolated enum VaultRetainedHistoryExport {
    private enum GroupID: Hashable {
        case journal(Int64)
        case version(String)
    }

    static func write(
        from store: LocalStore, snapshot: VaultObsidianExport.Snapshot, into staging: VaultRoot,
        at time: Date, admitPackWork: @escaping @Sendable () -> ContinuousClock.Instant?,
        waitForWork: @escaping @Sendable () async throws -> Void
    ) async throws {
        let versions = try await VaultObsidianExport.collect(
            id: { $0.id }, waitForWork: waitForWork,
            page: { cursor in try await store.vaultRetainedVersionPage(after: cursor) })
        let groups = Dictionary(grouping: versions) { version in
            version.changeSequence.map(GroupID.journal) ?? .version(version.id)
        }
        let sorted = groups.values.map { group in
            group.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        }.sorted { left, right in
            guard let a = left.first, let b = right.first else { return false }
            return (a.createdAt, a.changeSequence ?? .max, a.id) < (
                b.createdAt, b.changeSequence ?? .max, b.id
            )
        }
        let links = try await VaultObsidianExport.collect(
            id: { $0.cursor }, waitForWork: waitForWork,
            page: { cursor in try await store.vaultNoteLinkExportPage(after: cursor) })
        let linksByVersion = Dictionary(grouping: links, by: \.versionID)
        var sidecars: [String: Set<String>] = [:]
        var sidecarCursor: VaultRetainedSidecar?
        while true {
            try await waitForWork()
            let page = try await store.vaultRetainedSidecarPage(after: sidecarCursor)
            guard let last = page.last else { break }
            for row in page { sidecars[row.noteID, default: []].insert(row.attachmentID) }
            sidecarCursor = last
        }

        let writer = try VaultGitWriter(staging: staging, admitPackWork: admitPackWork, waitForWork: waitForWork)
        var noteAssets: [String: Set<String>] = [:]
        var assetUsers: [String: Int] = [:]
        let dates = Date.ISO8601FormatStyle()
        for group in sorted {
            try await waitForWork()
            var latest: [String: VaultRetainedVersion] = [:]
            for version in group { latest[version.noteID] = version }
            var changes: [VaultGitWriter.Change] = []
            var previousUsers: [String: Int] = [:]
            for (noteID, version) in latest.sorted(by: { $0.key < $1.key }) {
                try await waitForWork()
                guard let body = try await store.noteVersionText(versionID: version.id) else {
                    throw VaultExportError.invalidated
                }
                let links = linksByVersion[version.id] ?? []
                let file = try snapshot.layout.render(
                    noteID: noteID, body: body, occurrences: links.compactMap(VaultObsidianExport.occurrence))
                changes.append(.put(path: file.path, bytes: file.bytes))
                let old = noteAssets[noteID] ?? []
                let updated = Set(links.compactMap(\.targetAttachmentID)).union(sidecars[noteID] ?? [])
                for id in old.subtracting(updated) {
                    if previousUsers[id] == nil { previousUsers[id] = assetUsers[id] ?? 0 }
                    assetUsers[id, default: 0] -= 1
                }
                for id in updated.subtracting(old) {
                    if previousUsers[id] == nil { previousUsers[id] = assetUsers[id] ?? 0 }
                    assetUsers[id, default: 0] += 1
                }
                noteAssets[noteID] = updated
            }
            for (id, before) in previousUsers.sorted(by: { $0.key < $1.key }) {
                try await waitForWork()
                guard let path = snapshot.layout.attachmentPaths[id] else {
                    throw VaultExportError.invalidated
                }
                let after = assetUsers[id] ?? 0
                if before == 0, after > 0 {
                    guard let bytes = try await store.vaultNativeAttachmentBytes(id: id, waitForWork: waitForWork)
                    else {
                        throw VaultExportError.invalidated
                    }
                    changes.append(.put(path: path, bytes: bytes))
                } else if before > 0, after == 0 {
                    changes.append(.remove(path: path))
                }
            }
            guard let newest = group.last else { continue }
            try await writer.commit(changes: changes, at: try dates.parse(newest.createdAt))
        }
        try await writer.reconcileCurrent(paths: snapshot.paths, at: time)
        _ = try await writer.finish()
    }
}
