import Foundation
import Testing

@testable import HaloData

@Suite struct JournalRecoveryTests {
    @Test func unlockReadsBothVersions() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let earlier = Date()
        let later = earlier.addingTimeInterval(2)
        let note = try await store.insertNote(title: nil, body: "earlier\n", createdAt: earlier)
        _ = try await store.commitNote(id: note, title: nil, body: "later\n", author: .owner, at: later)
        let secret = try #require(await fixture.keys.recoverySecret())
        await store.close()
        await fixture.keys.removeDatabaseKey()
        await fixture.keys.removeAudioKey()
        let locked = fixture.store()
        try await locked.unlock(secret: secret)
        #expect(try await locked.noteBody(id: note) == "later\n")
        let mid = earlier.addingTimeInterval(1)
        #expect(try await locked.noteText(id: note, asOf: mid) == "earlier\n")
    }

    @Test func wrongSecretLeavesTheFile() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        _ = try await store.insertNote(title: nil, body: "sealed\n", createdAt: Date())
        await store.close()
        let before = try Data(contentsOf: fixture.databaseURL)
        await fixture.keys.removeDatabaseKey()
        await fixture.keys.removeAudioKey()
        let locked = fixture.store()
        await #expect(throws: StoreError.wrongRecoverySecret) {
            try await locked.unlock(secret: Data(repeating: 1, count: 16))
        }
        #expect(await fixture.keys.databaseKey() == nil)
        #expect(await fixture.keys.audioKey() == nil)
        #expect(try Data(contentsOf: fixture.databaseURL) == before)
    }
}
