import Foundation

/// One retained version of a note. A purged note or a version removed from history is left out
/// by the caller, so this list is already the eligible history.
public nonisolated struct VaultHistoryEntry: Sendable, Equatable {
    public var changeSetID: String
    public var createdAt: Date
    public var versionID: String
    public var noteID: String
    public var path: String
    public var body: Data

    public init(
        changeSetID: String, createdAt: Date, versionID: String, noteID: String, path: String, body: Data
    ) {
        self.changeSetID = changeSetID
        self.createdAt = createdAt
        self.versionID = versionID
        self.noteID = noteID
        self.path = path
        self.body = body
    }
}

/// Replays eligible versions into pack snapshots. One change set is one snapshot. Every snapshot
/// uses each note's newest path, so a rename is not reconstructed as a move. Titles stay out of
/// the commit text because `VaultGitPack` writes the fixed version template.
public nonisolated enum VaultGitHistory {
    public static func snapshots(_ entries: [VaultHistoryEntry]) throws -> [VaultGitSnapshot] {
        guard !entries.isEmpty else { throw VaultGitPackError.emptyHistory }
        let paths = try currentPaths(entries)
        let groups = Dictionary(grouping: entries, by: \.changeSetID)
        let order = groups.keys.sorted { lhs, rhs in
            let left = groups[lhs] ?? []
            let right = groups[rhs] ?? []
            let leftAt = left.map(\.createdAt).min() ?? .distantPast
            let rightAt = right.map(\.createdAt).min() ?? .distantPast
            if leftAt != rightAt { return leftAt < rightAt }
            return lhs < rhs
        }
        var bodies: [String: Data] = [:]
        var snapshots: [VaultGitSnapshot] = []
        for identifier in order {
            let group = (groups[identifier] ?? []).sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.versionID < rhs.versionID
            }
            for entry in group { bodies[entry.noteID] = entry.body }
            let files = bodies.keys.sorted().map { note in
                VaultGitFile(path: paths[note] ?? "", bytes: bodies[note] ?? Data())
            }
            let at = group.map(\.createdAt).max() ?? .distantPast
            snapshots.append(VaultGitSnapshot(files: files, committedAt: at))
        }
        return snapshots
    }

    /// The newest path for each note. An earlier path is not a historical location.
    private static func currentPaths(_ entries: [VaultHistoryEntry]) throws -> [String: String] {
        var newest: [String: VaultHistoryEntry] = [:]
        for entry in entries {
            guard let known = newest[entry.noteID] else {
                newest[entry.noteID] = entry
                continue
            }
            if (entry.createdAt, entry.versionID) > (known.createdAt, known.versionID) {
                newest[entry.noteID] = entry
            }
        }
        var owner: [String: String] = [:]
        for (note, entry) in newest {
            let parts = try VaultPathPolicy.components(entry.path)
            guard parts.allSatisfy(VaultNameAllocator.isPortable) else { throw VaultPathError.invalidPath }
            guard owner[entry.path] == nil else { throw VaultGitPackError.duplicatePath }
            owner[entry.path] = note
        }
        return newest.mapValues(\.path)
    }
}
