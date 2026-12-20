import Foundation
import HaloCore
import HaloData
import HaloNotes
import os

/// HaloNotes behind HaloData's `NoteIndexing` (add-notes-editor D6): one full parse of a body into the links, tags,
/// aliases and properties the store keeps beside it. The App registers it with the store before the store opens, so
/// every body write after `open()` is indexed; a test host never creates one.
struct NoteIndexAdapter: NoteIndexing {
    func index(title: String, body: String) -> NoteIndexInput {
        let start = ContinuousClock.now
        let input = VaultWorkTrace.measure { Self.input(HaloMarkdown.parse(body)) }
        VaultWorkTrace.count(.indexed)
        let elapsed = start.duration(to: .now).components
        let milliseconds = Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)
        HaloLog.notes.debug(
            "notes index ms=\(milliseconds, privacy: .public) links=\(input.links.count, privacy: .public) tags=\(input.tagPaths.count, privacy: .public)"
        )
        return input
    }

    /// Links to notes and attachments (a URL with a scheme and a same-note `[[#Heading]]` are not edges), body and
    /// front matter tags once each, aliases, and every property name with the type its value implies.
    static func input(_ document: NoteDocument) -> NoteIndexInput {
        var input = NoteIndexInput()
        for link in document.links {
            guard let key = link.targetKey, !key.isEmpty else { continue }
            let kind: IndexedLink.Kind
            switch link.kind {
            case .link: kind = .link
            case .embed: kind = .embed
            case .property(let name): kind = .property(nameKey: TitleKey.make(name))
            }
            let anchor: String?
            switch link.anchor {
            case .heading(let heading): anchor = heading
            case .block(let id): anchor = "^" + id
            case nil: anchor = nil
            }
            input.links.append(
                IndexedLink(
                    kind: kind, targetText: link.target, targetKey: key, anchor: anchor, start: link.range.location,
                    end: link.range.location + link.range.length))
        }
        var seen: Set<String> = []
        for tag in document.tags where seen.insert(TitleKey.make(tag.path)).inserted {
            input.tagPaths.append(tag.path)
        }
        input.aliases = document.aliases
        input.properties = document.properties.map { property in
            IndexedProperty(
                name: property.name, nameKey: property.nameKey,
                inferredType: property.inferredType.flatMap { StoredPropertyType(rawValue: $0.rawValue) } ?? .text)
        }
        return input
    }
}

/// The launch backfill (D6): notes written before this change have never been indexed. Oldest first, in batches of
/// 50, at utility priority, waiting while a dictation runs (D22), it first moves tag index rows a note's text lacks
/// into its front matter `tags` (one `moved-tags-to-text` change set, which indexes the note), and otherwise
/// reindexes the stored body. It is idempotent and resumable: an indexed note is never visited again.
@MainActor final class NotesBackfill {
    static let batchSize = 50

    private let store: LocalStore
    private let gate: NotesWorkGate
    private let now: @MainActor () -> Date

    init(store: LocalStore, gate: NotesWorkGate, now: @escaping @MainActor () -> Date = Date.init) {
        self.store = store
        self.gate = gate
        self.now = now
    }

    /// Starts the run at utility priority.
    @discardableResult
    func start() -> Task<Void, Never> {
        Task(priority: .utility) { await self.run() }
    }

    /// Indexes every note that needs it. A note that cannot be indexed is skipped and logged by code, so the run
    /// always ends.
    func run() async {
        var done = 0
        var left = 0
        // A note is visited once per run, so one the store cannot index never holds the run in a loop.
        var visited: Set<String> = []
        while true {
            let batch: [String]
            do {
                batch = try await store.notesNeedingIndex(limit: Self.batchSize + visited.count)
                    .filter { !visited.contains($0) }
            } catch {
                HaloLog.notes.notice("notes backfill failed reason=\(DictationHistory.reason(error), privacy: .public)")
                return
            }
            guard !batch.isEmpty else { break }
            for id in batch.prefix(Self.batchSize) {
                visited.insert(id)
                await gate.waitUntilOpen()
                do {
                    try await backfill(id)
                    done += 1
                } catch {
                    left += 1
                    HaloLog.notes.notice(
                        "notes backfill failed reason=\(DictationHistory.reason(error), privacy: .public)")
                }
            }
        }
        HaloLog.notes.notice("notes backfill done=\(done, privacy: .public) left=\(left, privacy: .public)")
    }

    private func backfill(_ id: String) async throws {
        guard let record = try await store.noteRecord(id: id) else { return }
        let indexed = Set(NoteIndexAdapter.input(HaloMarkdown.parse(record.body)).tagPaths.map(TitleKey.make))
        let missing = try await store.noteTagPaths(id: id).filter { !indexed.contains(TitleKey.make($0)) }
        guard !missing.isEmpty else {
            try await store.reindexNote(id: id)
            return
        }
        var body = record.body
        for path in missing { body = TagEditor.adding(path: path, in: body).text }
        try await store.commitNotes(
            [NoteEdit(id: id, expectedVersionID: record.versionID, title: record.title, body: body)],
            messageKey: "moved-tags-to-text", refs: .note(id: id), author: .owner, at: now())
    }
}
