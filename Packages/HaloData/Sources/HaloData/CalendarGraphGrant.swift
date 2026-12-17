import Foundation
import GRDB
import HaloCore
import Synchronization

/// Consent for this set of calendars and one frozen history window in the encrypted library.
public struct CalendarGraphGrant: Equatable, Sendable {
    public let revision: UUID
    public let scopes: Set<CalendarGraphScope>
    public let interval: DateInterval
    public let timeZone: String

    fileprivate static func read(_ db: Database) throws -> Self? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM calendar_graph_grant WHERE id = 1") else {
            return nil
        }
        let storedRevision: String = row["revision"]
        let start: Double = row["start_at"]
        let end: Double = row["end_at"]
        let timeZone: String = row["time_zone"]
        guard let revision = UUID(uuidString: storedRevision), start.isFinite, end.isFinite, start < end,
            TimeZone(identifier: timeZone) != nil
        else { throw StoreError.conflict }
        let scopes = try Row.fetchAll(
            db, sql: "SELECT source_id, calendar_id FROM calendar_graph_grant_scope WHERE grant_id = 1"
        )
        .map { CalendarGraphScope(sourceID: $0["source_id"], calendarID: $0["calendar_id"]) }
        guard !scopes.isEmpty, scopes.allSatisfy(\.isValid) else { throw StoreError.conflict }
        return Self(
            revision: revision, scopes: Set(scopes),
            interval: DateInterval(
                start: Date(timeIntervalSinceReferenceDate: start), end: Date(timeIntervalSinceReferenceDate: end)),
            timeZone: timeZone)
    }
}

public enum CalendarGraphGrantError: Error, Equatable, Sendable {
    case invalidSelection
    case notGranted
}

/// The broker can check an admitted page between EventKit reads on its own queue.
public struct CalendarGraphReadPermit: Sendable {
    public let scope: CalendarGraphScope
    public let interval: DateInterval
    fileprivate let gate: CalendarGraphReadGate
    fileprivate let generation: UUID

    public func check() throws {
        try Task.checkCancellation()
        guard gate.current == generation else { throw CalendarGraphGrantError.notGranted }
    }
}

final class CalendarGraphReadGate: Sendable {
    private let value = Mutex(UUID())

    var current: UUID { value.withLock { $0 } }

    func invalidate() {
        value.withLock { $0 = UUID() }
    }
}

extension LocalStore {
    public func calendarGraphGrant() async throws -> CalendarGraphGrant? {
        try await read(CalendarGraphGrant.read)
    }

    /// Called from explicit consent. A retry with the same calendars returns the original grant and cutoff.
    public func grantCalendarGraphAccess(
        scopes: Set<CalendarGraphScope>, endingAt cutoff: Date, calendar: Calendar
    ) async throws -> CalendarGraphGrant {
        guard !scopes.isEmpty, scopes.allSatisfy(\.isValid), cutoff.timeIntervalSinceReferenceDate.isFinite,
            let start = calendar.date(byAdding: .month, value: -12, to: cutoff), start < cutoff
        else { throw CalendarGraphGrantError.invalidSelection }
        let result = CalendarGraphGrant(
            revision: UUID(), scopes: scopes, interval: DateInterval(start: start, end: cutoff),
            timeZone: calendar.timeZone.identifier)
        return try await exclusive {
            try await self.writeNote { db in
                if let current = try CalendarGraphGrant.read(db) {
                    guard current.scopes == scopes else { throw StoreError.conflict }
                    return current
                }
                try db.execute(
                    sql: "INSERT INTO calendar_graph_grant VALUES (1, ?, ?, ?, ?)",
                    arguments: [
                        result.revision.uuidString, start.timeIntervalSinceReferenceDate,
                        cutoff.timeIntervalSinceReferenceDate, result.timeZone,
                    ])
                for scope in scopes {
                    try db.execute(
                        sql: "INSERT INTO calendar_graph_grant_scope VALUES (1, ?, ?)",
                        arguments: [scope.sourceID, scope.calendarID])
                }
                return result
            }
        }
    }

    /// Validate a page against the recovery confirmation and grant in the same encrypted read.
    @discardableResult public func admitCalendarGraphPage(
        revision: UUID, scope: CalendarGraphScope, interval: DateInterval
    ) async throws -> CalendarGraphReadPermit {
        try await exclusive {
            try await self.readForNotesWrite { db in
                guard let grant = try CalendarGraphGrant.read(db), grant.revision == revision,
                    grant.scopes.contains(scope), interval.start >= grant.interval.start,
                    interval.end <= grant.interval.end, interval.duration > 0
                else { throw CalendarGraphGrantError.notGranted }
            }
            try Task.checkCancellation()
            return CalendarGraphReadPermit(
                scope: scope, interval: interval, gate: self.calendarGraphReadGate,
                generation: self.calendarGraphReadGate.current)
        }
    }

    /// An unlocked library can revoke consent even if recovery verification is pending.
    @discardableResult public func revokeCalendarGraphAccess(revision: UUID) async throws -> Bool {
        try await exclusive {
            guard let current = try await self.read(CalendarGraphGrant.read) else {
                try await self.requireFullTruncate()
                return false
            }
            guard current.revision == revision else { throw StoreError.conflict }
            self.calendarGraphReadGate.invalidate()
            try await self.withGraphPresentationWithdrawal {
                try await self.write { db in
                    try db.execute(
                        sql: "DELETE FROM calendar_graph_grant WHERE id = 1 AND revision = ?",
                        arguments: [revision.uuidString])
                    guard db.changesCount == 1 else { throw StoreError.conflict }
                }
                try await self.requireFullTruncate()
            }
            return true
        }
    }
}
