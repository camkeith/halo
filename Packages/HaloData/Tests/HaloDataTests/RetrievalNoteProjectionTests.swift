import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct RetrievalNoteProjectionTests {
    @Test func movedAndRepeatedSectionsKeepDatesAndExactOccurrences() async throws {
        try await withIndexedStore { store, _ in
            let monday = try storeInstant("2026-12-07T10:00:00Z")
            let friday = try storeInstant("2026-12-11T10:00:00Z")
            let repeated = "# Café\n🚀\n"
            let moved = "# 東京\nPlan\n"
            let added = "# New\nLater\n"
            let note = try await store.createNote(title: "Draft", body: repeated + moved, at: monday)
            let old = try await currentID(store, note)
            let body = moved + repeated + repeated + added
            try await store.commitNote(id: note, title: "Draft", body: body, author: .owner, at: friday)
            let current = try await currentID(store, note)
            let prior = try #require(try await read(store, note, old))
            #expect(!prior.isCurrent)
            #expect(prior.pieces.map(\.text) == [repeated, moved])
            let result = try #require(try await read(store, note, current))
            #expect(result.isCurrent)
            #expect(result.versionID == current)
            #expect(result.pieces.map(\.ordinal) == [0, 1, 2, 3])
            #expect(result.pieces.map(\.text) == [moved, repeated, repeated, added])
            #expect(
                result.pieces.map(\.firstWrittenAt) == [
                    prior.createdAt, prior.createdAt, prior.createdAt, result.createdAt,
                ])
            let start = moved.utf16.count
            let middle = start + repeated.utf16.count
            let end = middle + repeated.utf16.count
            #expect(
                result.pieces.map(\.bodyRange) == [0..<start, start..<middle, middle..<end, end..<body.utf16.count])
        }
    }

    @Test func provenanceIsClippedToEachCopyAndKeepsTheStrongestLabel() async throws {
        try await withIndexedStore { store, _ in
            let piece = "# A\n🚀\n"
            let length = piece.utf16.count
            let runs = [
                TaintRun(start: 0, end: 1, label: .mixed),
                TaintRun(start: length - 1, end: length + 2, label: .thirdParty),
            ]
            let note = try await store.createNote(
                title: "Draft", body: String(repeating: piece, count: 3), runs: runs, at: Date())
            let version = try await currentID(store, note)
            let result = try #require(try await read(store, note, version))
            #expect(result.pieces.map(\.taint) == [.thirdParty, .thirdParty, .firstParty])
            #expect(
                result.pieces.map(\.runs) == [
                    [runs[0], TaintRun(start: length - 1, end: length, label: .thirdParty)],
                    [TaintRun(start: 0, end: 2, label: .thirdParty)], [],
                ])
        }
    }

    @Test func missingMismatchedAndTrashedSourcesProduceNoEvidence() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "Draft", body: "Old", at: Date())
            let other = try await store.createNote(title: "Other", body: "Old", at: Date())
            let old = try await currentID(store, note)
            #expect(try await read(store, other, old) == nil)
            try await store.commitNote(id: note, title: "Draft", body: "New", author: .owner, at: Date())
            let current = try await currentID(store, note)
            try await store.removeNoteHistory(id: note)
            #expect(try await read(store, note, old) == nil)
            #expect(try await read(store, note, current) != nil)
            _ = try await store.trashNote(id: note, at: Date())
            #expect(try await read(store, note, current) == nil)
        }
    }
}

private func currentID(_ store: LocalStore, _ note: String) async throws -> String {
    let id = try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [note])
    }
    return try #require(id)
}

private func read(_ store: LocalStore, _ note: String, _ version: String) async throws -> RetrievalNoteProjection? {
    try await store.withDatabase { db in
        try RetrievalNoteProjection.read(db, noteID: note, versionID: version)
    }
}
