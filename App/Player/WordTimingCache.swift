import HaloCore

/// The word times of recently shown recordings, in memory only (add-transcript-player D5): 64 entries keyed by
/// dictation id (a dictation has one recording), least recently used out, complete passes only. Never stored, so there
/// is no migration; a relaunch recomputes them. The model clears it on lock, window close and memory pressure, and drops
/// each dictation that is deleted or loses its audio, shown or not.
struct WordTimingCache {
    static let limit = 64
    private var entries: [(key: String, words: [TranscriptWord])] = []

    /// The words for `key`, which becomes the most recently used.
    mutating func words(for key: String) -> [TranscriptWord]? {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = entries.remove(at: index)
        entries.insert(entry, at: 0)
        return entry.words
    }

    /// Whether `key` has words, without changing the order.
    func contains(_ key: String) -> Bool {
        entries.contains { $0.key == key }
    }

    mutating func set(_ words: [TranscriptWord], for key: String) {
        entries.removeAll { $0.key == key }
        entries.insert((key, words), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    mutating func remove(_ key: String) {
        entries.removeAll { $0.key == key }
    }

    /// Drops every entry whose key is not in `keys`.
    mutating func keep(_ keys: Set<String>) {
        entries.removeAll { !keys.contains($0.key) }
    }

    mutating func removeAll() { entries = [] }

    var count: Int { entries.count }
}
