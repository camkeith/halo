import Foundation
import GRDB
import HaloCore

/// One source revision read from a specific opening of the encrypted library.
struct RetrievalIndexSnapshot: Sendable {
    fileprivate enum Source: Sendable {
        case note(RetrievalNoteProjection, validUntil: String?)
        case meeting(RetrievalMeetingProjection)

        var kind: String {
            switch self {
            case .note: "note"
            case .meeting: "meeting"
            }
        }

        var id: String {
            switch self {
            case .note(let note, _): note.noteID
            case .meeting(let meeting): meeting.meetingID
            }
        }

        var revision: String {
            switch self {
            case .note(let note, _): note.versionID
            case .meeting(let meeting): String(meeting.revision)
            }
        }

        var generation: Int {
            switch self {
            case .note(let note, _): note.sourceRevision
            case .meeting(let meeting): meeting.redactionGeneration
            }
        }

        var count: Int {
            switch self {
            case .note(let note, _): note.pieces.count
            case .meeting(let meeting): meeting.windows.count
            }
        }

        func matches(_ db: Database) throws -> Bool {
            switch self {
            case .note(let note, _): try note.matchesSource(db)
            case .meeting(let meeting): try meeting.isCurrent(db)
            }
        }
    }

    fileprivate let session: UUID
    fileprivate let source: Source

    var sourceRevision: Int {
        switch source {
        case .note(let note, _): note.sourceRevision
        case .meeting(let meeting): meeting.revision
        }
    }

    func matches(_ db: Database) throws -> Bool {
        try source.matches(db)
    }

    func page(offset: Int) throws -> RetrievalIndexPage {
        guard (0...source.count).contains(offset) else { throw StoreError.invalidJournal }
        let end = offset + min(8, source.count - offset)
        return RetrievalIndexPage(
            source: source, entries: try (offset..<end).map { try RetrievalEntry.make(source, ordinal: $0) },
            next: end < source.count ? end : nil)
    }
}

struct RetrievalIndexPage: Sendable {
    fileprivate let source: RetrievalIndexSnapshot.Source
    fileprivate let entries: [RetrievalEntry]
    let next: Int?

    func insert(_ db: Database) throws {
        for entry in entries { try entry.insert(db, source: source) }
    }
}

enum RetrievalPageResult: Equatable, Sendable {
    case published(next: Int?)
    case stale
}

extension LocalStore {
    func snapshotNoteForRetrieval(
        id: String, versionID: String, mayProceed: @escaping @Sendable () -> Bool = { true }
    ) async throws -> RetrievalIndexSnapshot? {
        let session = vaultExportSession
        let source = try await read { db -> RetrievalIndexSnapshot.Source? in
            guard
                let note = try RetrievalNoteProjection.read(
                    db, noteID: id, versionID: versionID, mayProceed: mayProceed)
            else {
                return nil
            }
            if note.isCurrent { return .note(note, validUntil: nil) }
            // A directly superseding journal entry can prove the end even when its own version was thinned.
            // A later retained version alone would stretch older text across an unprovable gap.
            let successors = try String.fetchAll(
                db,
                sql: """
                    SELECT c.created_at FROM change_field f JOIN change_set c ON c.id = f.change_set_id
                    WHERE f.object_kind = 'note' AND f.object_id = ? AND f.field_name = 'body'
                      AND f.before_version_id = ? AND f.after_version_id IS NOT NULL
                      AND f.after_version_id <> f.before_version_id
                    LIMIT 2
                    """, arguments: [id, versionID])
            guard successors.count == 1, let end = successors.first, note.createdAt < end,
                StoreTime.date(from: end) != nil
            else { return nil }
            return .note(note, validUntil: end)
        }
        guard let source, session == vaultExportSession else { return nil }
        return RetrievalIndexSnapshot(session: session, source: source)
    }

    func snapshotMeetingForRetrieval(
        id: String, mayProceed: @escaping @Sendable () -> Bool = { true }
    ) async throws -> RetrievalIndexSnapshot? {
        let session = vaultExportSession
        let projection = try await read { db in
            try RetrievalMeetingProjection.read(db, meetingID: id, mayProceed: mayProceed)
        }
        guard let projection, session == vaultExportSession else { return nil }
        return RetrievalIndexSnapshot(session: session, source: .meeting(projection))
    }

    /// Commit only a bounded page. Repeating a page preserves its chunk IDs, anchors and embeddings.
    /// Do not hold a read transaction while preparing a page or waiting to publish.
    func publishRetrievalPage(_ snapshot: RetrievalIndexSnapshot, offset: Int = 0) async throws -> RetrievalPageResult {
        try Task.checkCancellation()
        let page = try snapshot.page(offset: offset)
        return try await exclusive {
            guard self.vaultExportSession == snapshot.session else { return .stale }
            try Task.checkCancellation()
            return try await self.write { db in
                guard try snapshot.matches(db) else { return .stale }
                try page.insert(db)
                return .published(next: page.next)
            }
        }
    }
}

private struct RetrievalEntry: Sendable {
    struct Span: Sendable {
        let windowStart: Int
        let sourceRange: Range<Int>
        var section: Int? = nil
        var sectionHash: String? = nil
        var block: String? = nil
        var track: String? = nil
        let provenance: Data
        let start: String
        var end: String? = nil
    }

    let ordinal: Int
    let body: String
    let taint: String
    let observedAt: String
    let validFrom: String
    let validUntil: String?
    let spans: [Span]

    static func make(_ source: RetrievalIndexSnapshot.Source, ordinal: Int) throws -> Self {
        switch source {
        case .note(let note, let validUntil):
            let piece = note.pieces[ordinal]
            guard let observed = StoreTime.date(from: piece.firstWrittenAt) else { throw StoreError.invalidJournal }
            let observedAt = stamp(observed)
            return Self(
                ordinal: ordinal, body: piece.text, taint: piece.taint.rawValue, observedAt: observedAt,
                validFrom: note.createdAt, validUntil: validUntil,
                spans: [
                    Span(
                        windowStart: 0, sourceRange: piece.bodyRange, section: piece.ordinal, sectionHash: piece.hash,
                        provenance: Data(TaintRuns.encode(piece.runs).utf8), start: observedAt)
                ])
        case .meeting(let meeting):
            let window = meeting.windows[ordinal]
            let spans = window.parts.map { part in
                let start: Date
                let end: Date?
                switch part.time {
                case .point(let instant): (start, end) = (instant, nil)
                case .interval(let lower, let upper): (start, end) = (lower, upper)
                }
                return Span(
                    windowStart: part.windowRange.lowerBound, sourceRange: part.blockRange,
                    block: part.blockID, track: window.track.rawValue, provenance: Data(part.taint.rawValue.utf8),
                    start: stamp(start), end: end.map(stamp))
            }
            guard let first = spans.first else { throw StoreError.invalidJournal }
            return Self(
                ordinal: ordinal, body: window.text, taint: window.taint.rawValue, observedAt: first.start,
                validFrom: StoreTime.string(from: meeting.startedAt), validUntil: nil, spans: spans)
        }
    }

    // All observation and span timestamps use millisecond UTC, even whole seconds. Note validity bounds use the
    // whole-second format of note_version.created_at so v22's interval-close trigger keeps its exact ordering.
    private static func stamp(_ date: Date) -> String {
        let epochMillis = (date.timeIntervalSince1970 * 1_000).rounded()
        let second = floor(epochMillis / 1_000)
        let fraction = Int(epochMillis - second * 1_000)
        let prefix = Date(timeIntervalSince1970: second).formatted(Date.ISO8601FormatStyle()).dropLast()
        return prefix + "." + String(format: "%03d", fraction) + "Z"
    }

    func insert(_ db: Database, source: RetrievalIndexSnapshot.Source) throws {
        guard !body.isEmpty else { return }
        let sourceID = source.id
        let kind = source.kind
        let revision = source.revision
        // A note version is immutable once retained. An edit or scope change can advance the note's generation
        // without changing an already indexed version. Keep that row rather than adding duplicate FTS passages.
        let exists = try Int.fetchOne(
            db,
            sql: """
                SELECT 1 FROM retrieval_chunk
                WHERE kind = ? AND source_id = ? AND revision = ? AND ordinal = ? AND valid_from = ?
                LIMIT 1
                """, arguments: [kind, sourceID, revision, ordinal, validFrom])
        guard exists == nil else { return }
        let arguments: StatementArguments = [
            kind, sourceID, revision, source.generation, ordinal, kind == "note" ? sourceID : nil,
            kind == "meeting" ? sourceID : nil, body, taint, observedAt, validFrom, validUntil,
        ]
        let chunk = try Int64.fetchOne(
            db,
            sql: """
                INSERT INTO retrieval_chunk
                  (kind, source_id, revision, generation, ordinal, note_id, meeting_id,
                   body, taint, observed_at, valid_from, valid_until)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                RETURNING id
                """, arguments: arguments)
        guard let chunk else { throw StoreError.invalidJournal }
        let statement = try db.cachedStatement(
            sql: """
                INSERT INTO retrieval_span
                  (chunk_id, window_start, source_start, utf16_length, section_ordinal, section_hash, block_id,
                   track, provenance, start_at, end_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """)
        for span in spans {
            try statement.execute(arguments: [
                chunk, span.windowStart, span.sourceRange.lowerBound, span.sourceRange.count, span.section,
                span.sectionHash, span.block, span.track, span.provenance, span.start, span.end,
            ])
        }
    }
}
