import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// The notch shelf's cache (improve-notch-island D14, D15, D25, task 10.5): the outcome mapping fails closed, a
/// history change refreshes it, opening the hub reads nothing, stored password-field words never show, and a
/// deleted last dictation leaves the dial at once.
@MainActor @Suite struct RecentDictationsCacheTests {
    /// A store that counts its reads.
    final class CountingStore: RecentDictationsStore {
        let summaries: Mutex<[DictationSummary]>
        let reads = Mutex(0)

        init(_ summaries: [DictationSummary]) {
            self.summaries = Mutex(summaries)
        }

        func dictationSummaries(before: DictationSummary?, limit: Int) async throws -> [DictationSummary] {
            reads.withLock { $0 += 1 }
            return summaries.withLock { Array($0.prefix(limit)) }
        }

        func dictationSummary(id: String) async throws -> DictationSummary? {
            reads.withLock { $0 += 1 }
            return summaries.withLock { list in list.first { $0.id == id } }
        }
    }

    private static func summary(_ id: String, _ outcome: DictationOutcomeCode?, minutesAgo: Double = 1)
        -> DictationSummary
    {
        DictationSummary(
            id: id, createdAt: Date().addingTimeInterval(-minutesAgo * 60), preview: "words of \(id)", appName: "Slack",
            audioMilliseconds: 12_000, state: .done, outcome: outcome, recovered: false, shownEqualsRaw: true)
    }

    // MARK: Mapping

    @Test(arguments: DictationOutcomeCode.allCases)
    func everyStoredCodeMapsAndOnlyDeliveredOnesShowWords(_ code: DictationOutcomeCode) {
        let row = RecentDictationsCache.row(Self.summary("a", code))
        let expected: DictationItemOutcome =
            switch code {
            case .inserted: .inserted
            case .insertedUnverified: .insertedUnverified
            case .copied: .copied
            case .held: .held
            case .cancelled: .cancelled
            case .failed: .failed
            case .recovered: .recovered
            }
        #expect(row.outcome == expected)
        let shows = [.inserted, .insertedUnverified, .copied, .cancelled].contains(code)
        let item = NotchShelf.items(
            rows: [row], lastDictationID: nil, limit: 3, showWords: true, hovered: "a", focused: nil)[0]
        #expect(item.showsCopy == shows)
        #expect((item.style == .words) == shows)
        #expect(item.text.contains("words of a") == shows)
    }

    @Test func aMissingOrUnknownCodeMapsToNilAndShowsNoWords() {
        #expect(RecentDictationsCache.outcome(nil) == nil)
        #expect(RecentDictationsCache.outcome(raw: nil) == nil)
        #expect(RecentDictationsCache.outcome(raw: "heldSecure") == nil)
        #expect(RecentDictationsCache.outcome(raw: "copied") == .copied)
        let row = RecentDictationsCache.row(Self.summary("a", nil))
        let item = NotchShelf.items(
            rows: [row], lastDictationID: nil, limit: 3, showWords: true, hovered: "a", focused: nil)[0]
        #expect(item.text == "Not inserted \u{00B7} \(row.time)")
        #expect(!item.showsCopy)
        #expect(item.accessibilityActions.isEmpty)
    }

    // MARK: Refresh and reads

    @Test func aHistoryChangeRefreshesAndOpeningTheHubReadsNothing() async throws {
        let store = CountingStore([Self.summary("b", .inserted), Self.summary("a", .inserted, minutesAgo: 2)])
        let tools = NotchToolsRig()
        let cache = RecentDictationsCache(lastSession: { nil })
        cache.onRows = { tools.rig.host.setShelf($0) }
        await cache.attach(store)
        #expect(cache.rows.map(\.id) == ["b", "a"])
        store.summaries.withLock { $0.insert(Self.summary("c", .copied, minutesAgo: 0), at: 0) }
        await cache.apply(.changed(id: "c"))
        #expect(cache.rows.map(\.id) == ["c", "b", "a"])
        #expect(tools.rig.host.shelfRows.map(\.id) == ["c", "b", "a"])

        tools.rig.update { $0.settings.showRecentDictations = true }
        let before = store.reads.withLock { $0 }
        let dial = try #require(tools.openDial())
        #expect(dial.slots[4]?.id == .recent)
        tools.rig.host.perform(.toggleRecent)
        let hub = try #require(tools.dial)
        #expect(hub.shelf.map(\.id) == ["c", "b", "a"])
        #expect(store.reads.withLock { $0 } == before)
    }

    // MARK: A real library

    private func dictate(_ store: LocalStore, _ text: String, outcome: DictationOutcomeCode) async throws -> UUID {
        let id = UUID()
        try await store.beginDictationJournal(
            id: id, createdAt: Date(), language: "en", mode: "pushToTalk", appName: "Safari", bundleID: nil,
            expiresAt: nil, audioExpiresAt: nil)
        try await store.appendJournal(id: id, samples: historySamples(16_000))
        try await store.finishDictationJournal(
            id: id,
            text: DictationTextFields(
                rawText: text, cleanedText: text, engine: SpeechEngineID.ultra.rawValue, language: "en",
                audioMilliseconds: 1_000, decodeMilliseconds: 210))
        try await store.setDictationOutcome(id: id, outcome)
        return id
    }

    @Test func aHeldRowShowsNoWordsAfterAnotherDictationAndAfterReopening() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let held = DictationHistory.key(try await dictate(fixture.store, "hunter2 secret", outcome: .held))
        let last = try await dictate(fixture.store, "see you at noon", outcome: .inserted)
        for store in [fixture.store, try await fixture.reopened()] {
            let cache = RecentDictationsCache(lastSession: { last })
            await cache.attach(store)
            let items = NotchShelf.items(
                rows: cache.rows, lastDictationID: DictationHistory.key(last), limit: 3, showWords: true,
                hovered: held, focused: nil)
            let item = try #require(items.first { $0.id == held })
            #expect(items.count == 1)
            #expect(!item.text.contains("hunter2"))
            #expect(!item.accessibilityLabel.contains("hunter2"))
            #expect(!item.showsCopy)
            #expect(item.accessibilityActions.isEmpty)
        }
    }

    @Test func deletingTheLastDictationEmptiesTheDialsWordsAndSlots() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = try await dictate(fixture.store, "see you at noon", outcome: .inserted)
        let tools = NotchToolsRig()
        tools.last = LastTranscript(
            text: "See you at noon.", rawText: "see you at noon", language: .en, time: Date(), cancelled: false,
            sessionID: session)
        tools.sync()
        let cache = RecentDictationsCache(lastSession: { session })
        cache.onRows = { tools.rig.host.setShelf($0) }
        cache.onLastDeleted = { tools.rig.host.lastDictationDeleted($0) }
        await cache.attach(fixture.store)
        let before = try #require(tools.openDial())
        #expect(before.text == "See you at noon.")
        #expect(before.slots[1]?.id == .paste)

        try await fixture.store.deleteDictation(id: DictationHistory.key(session))
        await cache.apply(.removed(id: DictationHistory.key(session)))
        let after = try #require(tools.dial)
        #expect(after.text == nil)
        #expect(after.slots[1] == nil && after.slots[2] == nil && after.slots[3] == nil)
        #expect(cache.rows.isEmpty)
    }

    @Test func aReloadThatLostTheLastDictationAlsoClearsIt() async throws {
        let store = CountingStore([Self.summary("other", .inserted)])
        let session = UUID()
        var deleted: [UUID] = []
        let cache = RecentDictationsCache(lastSession: { session })
        cache.onLastDeleted = { deleted.append($0) }
        await cache.attach(store)
        await cache.apply(.reloaded)
        #expect(deleted == [session])
    }
}
