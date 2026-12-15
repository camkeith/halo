import Foundation
import GRDB
import HaloCore
import os

@testable import HaloData

/// A small stand-in for HaloNotes' adapter, so store tests stay free of Markdown. It reads:
/// front matter between `---` lines (`aliases: a, b`; `name: [[Target]]` is a link-valued property; other values
/// are typed number, checkbox, date or text; `tags: a, b/c` are tags), `[[Target#anchor|display]]` links,
/// `![[...]]` embeds and `#tag/path` tokens anywhere after the front matter. It records whether each call ran inside a write transaction of `store`.
final class FakeNoteIndexer: NoteIndexing, Sendable {
    struct Call: Equatable {
        var body: String
        var insideWrite: Bool
    }

    private let state = OSAllocatedUnfairLock<(store: LocalStore?, calls: [Call])>(initialState: (nil, []))

    func watch(_ store: LocalStore) {
        state.withLock { $0.store = store }
    }

    var calls: [Call] { state.withLock { $0.calls } }

    func index(title _: String, body: String) -> NoteIndexInput {
        state.withLock { value in
            value.calls.append(Call(body: body, insideWrite: value.store?.isInWriteTransaction ?? false))
        }
        return Self.parse(body)
    }

    static func parse(_ body: String) -> NoteIndexInput {
        let text = body as NSString
        var input = NoteIndexInput()
        var bodyStart = 0
        if body.hasPrefix("---\n") {
            let close = text.range(of: "\n---\n", range: NSRange(location: 3, length: text.length - 3))
            let end = close.location == NSNotFound ? text.length : close.location
            var offset = 4
            for line in text.substring(with: NSRange(location: 4, length: max(0, end - 4))).components(
                separatedBy: "\n")
            {
                frontMatterLine(line, offset: offset, into: &input)
                offset += (line as NSString).length + 1
            }
            bodyStart = close.location == NSNotFound ? text.length : close.location + close.length
        }
        let pattern = try? NSRegularExpression(pattern: "(!?)\\[\\[([^\\]]+)\\]\\]")
        let range = NSRange(location: bodyStart, length: text.length - bodyStart)
        let tagPattern = try? NSRegularExpression(pattern: "(?<![\\w#\\[])#([\\w/-]+)")
        for match in tagPattern?.matches(in: body, range: range) ?? [] {
            input.tagPaths.append(text.substring(with: match.range(at: 1)))
        }
        for match in pattern?.matches(in: body, range: range) ?? [] {
            let embed = match.range(at: 1).length > 0
            let (target, anchor) = split(text.substring(with: match.range(at: 2)))
            input.links.append(
                IndexedLink(
                    kind: embed ? .embed : .link, targetText: target, targetKey: TitleKey.make(target),
                    anchor: anchor, start: match.range.location, end: NSMaxRange(match.range)))
        }
        return input
    }

    private static func frontMatterLine(_ line: String, offset: Int, into input: inout NoteIndexInput) {
        guard let colon = line.firstIndex(of: ":") else { return }
        let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        if name == "tags" {
            input.tagPaths += value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            input.properties.append(IndexedProperty(name: name, nameKey: TitleKey.make(name), inferredType: .list))
            return
        }
        if name == "aliases" {
            input.aliases += value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            input.properties.append(IndexedProperty(name: name, nameKey: TitleKey.make(name), inferredType: .list))
            return
        }
        let key = TitleKey.make(name)
        let type: StoredPropertyType
        if value.hasPrefix("[["), value.hasSuffix("]]") {
            type = .link
            let target = String(value.dropFirst(2).dropLast(2))
            let start = offset + (line as NSString).range(of: value).location
            input.links.append(
                IndexedLink(
                    kind: .property(nameKey: key), targetText: target, targetKey: TitleKey.make(target),
                    start: start, end: start + (value as NSString).length))
        } else if Double(value) != nil {
            type = .number
        } else if value == "true" || value == "false" {
            type = .checkbox
        } else if value.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil {
            type = .date
        } else {
            type = .text
        }
        input.properties.append(IndexedProperty(name: name, nameKey: key, inferredType: type))
    }

    private static func split(_ inner: String) -> (target: String, anchor: String?) {
        let beforeDisplay = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let parts = beforeDisplay.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let target = String(parts[0]).trimmingCharacters(in: .whitespaces)
        return (target, parts.count > 1 ? String(parts[1]) : nil)
    }
}

/// A fresh open store with a fake indexer registered, removed afterwards.
func withIndexedStore(_ body: (LocalStore, FakeNoteIndexer) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    let indexer = FakeNoteIndexer()
    indexer.watch(store)
    await store.setNoteIndexer(indexer)
    try await body(store, indexer)
}

func storeInstant(_ text: String) throws -> Date {
    guard let date = StoreTime.date(from: text) else { throw StoreError.invalidJournal }
    return date
}

/// The note's `indexed_at` and its current version's `created_at`.
func indexStamps(_ store: LocalStore, noteID: String) async throws -> (indexedAt: String?, versionAt: String?) {
    try await store.withDatabase { db in
        let indexed = try String.fetchOne(db, sql: "SELECT indexed_at FROM note WHERE id = ?", arguments: [noteID])
        let version = try String.fetchOne(
            db,
            sql: """
                SELECT note_version.created_at FROM note
                JOIN note_version ON note_version.id = note.current_version_id WHERE note.id = ?
                """,
            arguments: [noteID])
        return (indexed, version)
    }
}

func rowCount(_ store: LocalStore, _ sql: String, _ arguments: [String] = []) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: sql, arguments: StatementArguments(arguments)) ?? 0
    }
}

/// Puts `noteID` under the tag `path` in the index, as the indexer does for a `#path` token in its text
/// (add-notes-editor D13), without changing the text. For search and purge tests that only need the index rows.
func indexTag(_ store: LocalStore, noteID: String, path: String) async throws {
    try await store.withWrite { db in
        let key = Tags.key(path)
        var id = try String.fetchOne(db, sql: "SELECT id FROM tag WHERE path_key = ?", arguments: [key])
        if id == nil {
            id = UUID().uuidString.lowercased()
            try db.execute(
                sql: "INSERT INTO tag (id, path, path_key, created_at) VALUES (?, ?, ?, '2026-01-01T00:00:00Z')",
                arguments: [id, path, key])
        }
        try db.execute(
            sql: "INSERT OR IGNORE INTO note_tag (note_id, tag_id) VALUES (?, ?)", arguments: [noteID, id])
    }
}
