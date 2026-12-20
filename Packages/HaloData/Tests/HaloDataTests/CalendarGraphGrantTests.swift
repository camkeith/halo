import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct CalendarGraphGrantTests {
    private let work = CalendarGraphScope(sourceID: "account-a", calendarID: "work")
    private let sameCalendarInAnotherAccount = CalendarGraphScope(sourceID: "account-b", calendarID: "work")

    @Test func scopeAndHistoryWindowAreFrozenWhenRecoveryIsVerified() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = LocalStore(root: fixture.root, keys: fixture.keys, requiresNotesRecovery: true)
        try await store.open()
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let cutoff = try #require(calendar.date(from: DateComponents(year: 2024, month: 2, day: 29, hour: 9)))
        let start = try #require(calendar.date(from: DateComponents(year: 2023, month: 2, day: 28, hour: 9)))

        #expect(try await store.calendarGraphGrant() == nil)
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.grantCalendarGraphAccess(scopes: [work], endingAt: cutoff, calendar: calendar)
        }
        #expect(try await store.calendarGraphGrant() == nil)
        let key = try #require(try await store.pendingVaultRecoveryKey())
        try await store.confirmVaultRecovery(key: key)
        await #expect(throws: CalendarGraphGrantError.invalidSelection) {
            try await store.grantCalendarGraphAccess(scopes: [], endingAt: cutoff, calendar: calendar)
        }
        let grant = try await store.grantCalendarGraphAccess(scopes: [work], endingAt: cutoff, calendar: calendar)
        #expect(grant.interval == DateInterval(start: start, end: cutoff))
        #expect(grant.timeZone == zone.identifier)
        #expect(try await store.calendarGraphGrant() == grant)
        #expect(
            try await store.grantCalendarGraphAccess(
                scopes: [work], endingAt: cutoff.addingTimeInterval(1), calendar: calendar) == grant)
        await #expect(throws: StoreError.conflict) {
            try await store.grantCalendarGraphAccess(
                scopes: [sameCalendarInAnotherAccount], endingAt: cutoff, calendar: calendar)
        }

        let page = DateInterval(start: cutoff.addingTimeInterval(-600), end: cutoff)
        try await store.admitCalendarGraphPage(revision: grant.revision, scope: work, interval: page)
        await #expect(throws: CalendarGraphGrantError.notGranted) {
            try await store.admitCalendarGraphPage(
                revision: grant.revision, scope: sameCalendarInAnotherAccount, interval: page)
        }
        await #expect(throws: CalendarGraphGrantError.notGranted) {
            try await store.admitCalendarGraphPage(
                revision: grant.revision, scope: work, interval: DateInterval(start: cutoff, duration: 1))
        }
    }

    @Test func reopeningKeepsConsentAndRevocationRetiresTheOldRevisionEvenWhenRecoveryIsPending() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let initial = fixture.store()
        try await initial.open()
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let original = try await initial.grantCalendarGraphAccess(scopes: [work], endingAt: date, calendar: .current)
        let page = DateInterval(start: date.addingTimeInterval(-60), end: date)
        let oldPermit = try await initial.admitCalendarGraphPage(
            revision: original.revision, scope: work, interval: page)
        try oldPermit.check()
        await initial.close()
        #expect(throws: CalendarGraphGrantError.notGranted) { try oldPermit.check() }

        let store = LocalStore(root: fixture.root, keys: fixture.keys, requiresNotesRecovery: true)
        try await store.open()
        #expect(try await store.calendarGraphGrant() == original)
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.admitCalendarGraphPage(revision: original.revision, scope: work, interval: page)
        }
        #expect(try await store.revokeCalendarGraphAccess(revision: original.revision))
        #expect(try await !store.revokeCalendarGraphAccess(revision: original.revision))
        #expect(try await store.calendarGraphGrant() == nil)
        let key = try #require(try await store.pendingVaultRecoveryKey())
        try await store.confirmVaultRecovery(key: key)
        let replacement = try await store.grantCalendarGraphAccess(scopes: [work], endingAt: date, calendar: .current)
        #expect(original.revision != replacement.revision)
        await #expect(throws: CalendarGraphGrantError.notGranted) {
            try await store.admitCalendarGraphPage(revision: original.revision, scope: work, interval: page)
        }
        let permit = try await store.admitCalendarGraphPage(revision: replacement.revision, scope: work, interval: page)
        await #expect(throws: StoreError.conflict) {
            try await store.revokeCalendarGraphAccess(revision: original.revision)
        }
        try permit.check()
        #expect(try await store.revokeCalendarGraphAccess(revision: replacement.revision))
        #expect(throws: CalendarGraphGrantError.notGranted) { try permit.check() }
    }

    @Test func populatedV29UpgradeStartsWithoutConsentAndPreservesExistingData() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let previous = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v29-graph-alias")
        try await previous.open()
        #expect(try await previous.migrationIdentifiers().last == "v29-graph-alias")
        let note = try await previous.createNote(title: "Existing note", body: "Keep me", at: Date())
        await previous.close()

        for _ in 0..<2 {
            let store = fixture.store()
            try await store.open()
            #expect(try await store.migrationIdentifiers().contains("v30-calendar-graph-grant"))
            #expect(try await store.calendarGraphGrant() == nil)
            #expect(try await store.noteBody(id: note) == "Keep me")
            await store.close()
        }
    }
}
