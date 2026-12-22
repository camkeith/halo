import Foundation
import HaloCore
import HaloData
import HaloPlatform
import Synchronization
import Testing

@testable import Halo

/// Short titles in the background (add-notes-ai D16, D19) over a temporary library and a scripted model service.
@MainActor @Suite(.serialized) struct TitleCoordinatorTests {
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)
    nonisolated static let modelID = "test/model"
    nonisolated static let words = "please move the dentist appointment to next week because of the trip"
    nonisolated static let title = "Move the dentist appointment"

    final class Service: TitleService {
        struct State {
            var connected = true
            var status = Service.status()
            var replies: [String] = []
            var requests: [LLMRequest] = []
            var cancelled: [UUID] = []
            /// The next request fails once.
            var fails = false
        }

        let state = Mutex(State())
        /// Runs while a request is open, before its reply.
        let during = Mutex<(@Sendable () async -> Void)?>(nil)
        /// Runs while the status is being read.
        let duringStatus = Mutex<(@Sendable () async -> Void)?>(nil)

        static func status(
            slot: ModelSlot = .main, resident: Bool = true, pressure: LLMPressure = .normal
        ) -> LLMServiceStatus {
            LLMServiceStatus(
                memoryBytes: 1, workingSetBytes: 1, freeBytes: 1,
                residency: [
                    LLMResidency(
                        modelID: TitleCoordinatorTests.modelID, slot: slot,
                        state: resident ? .resident(bytes: 1) : .loading(fraction: 0.5))
                ], pressure: pressure)
        }

        var requests: [LLMRequest] { state.withLock { $0.requests } }

        var hasLiveConnection: Bool { get async { state.withLock { $0.connected } } }
        func status() async throws -> LLMServiceStatus {
            await duringStatus.withLock { $0 }?()
            return state.withLock { $0.status }
        }
        func generate(_ generation: LLMRequest) async throws -> LLMResult {
            let reply = state.withLock {
                $0.requests.append(generation)
                return $0.replies.isEmpty ? TitleCoordinatorTests.title : $0.replies.removeFirst()
            }
            await during.withLock { $0 }?()
            let fails = state.withLock {
                defer { $0.fails = false }
                return $0.fails
            }
            if fails { throw LLMServiceError.unsupportedRole }
            return LLMResult(text: reply, finish: .stop, stats: LLMStats(modelID: TitleCoordinatorTests.modelID))
        }
        func cancel(requestID: UUID) async { state.withLock { $0.cancelled.append(requestID) } }
    }

    /// The library, counting how often it is asked what needs a title.
    final class CountingStore: TitleStore {
        let store: LocalStore
        let lists = Mutex(0)

        init(_ store: LocalStore) { self.store = store }

        func itemsNeedingTitles(since: Date, limit: Int) async throws -> [ItemNeedingTitle] {
            lists.withLock { $0 += 1 }
            return try await store.itemsNeedingTitles(since: since, limit: limit)
        }
        func saveItemTitle(
            _ title: String?, for item: ItemTitleKind, id: String, source: String, model: String?, at time: Date
        ) async throws -> Bool {
            try await store.saveItemTitle(title, for: item, id: id, source: source, model: model, at: time)
        }
        func deleteWrittenTitles() async throws -> Int { try await store.deleteWrittenTitles() }
    }

    @MainActor final class Gates {
        var enabled = true
        var recording = false
        var guardHeld = false
        var lowPower = false
        var onPower = false
        var idle: TimeInterval = 0
        var changed: [String?] = []
        var off: Task<Void, Never>?
        var sleeps = 0
        /// Runs at every wait; the default ends the run.
        var onSleep: @MainActor () throws -> Void = { throw CancellationError() }
    }

    let gates = Gates()
    let service = Service()

    private func make(_ store: any TitleStore) -> TitleCoordinator {
        let gates = gates
        return TitleCoordinator(
            .init(
                store: store, service: service, isEnabled: { gates.enabled }, isRecording: { gates.recording },
                isGuardHeld: { gates.guardHeld }, isLowPower: { gates.lowPower }, isOnPower: { gates.onPower },
                idleSeconds: { gates.idle }, changed: { gates.changed.append($0) }, now: { Self.now },
                sleep: { _ in
                    try await MainActor.run {
                        gates.sleeps += 1
                        try gates.onSleep()
                    }
                }))
    }

    @discardableResult private func dictate(
        _ store: LocalStore, _ raw: String = TitleCoordinatorTests.words, hoursAgo: Double = 0.1
    )
        async throws -> String
    {
        let id = UUID()
        try await store.beginDictationJournal(
            id: id, createdAt: Self.now.addingTimeInterval(-hoursAgo * 3_600), language: "en", mode: "pushToTalk",
            appName: "Notes", bundleID: nil, expiresAt: nil, audioExpiresAt: nil)
        try await store.appendJournal(id: id, samples: historySamples(16_000))
        try await store.finishDictationJournal(
            id: id,
            text: DictationTextFields(
                rawText: raw, cleanedText: nil, engine: SpeechEngineID.ultra.rawValue, language: "en",
                audioMilliseconds: 1_000, decodeMilliseconds: 210))
        return DictationHistory.key(id)
    }

    private func run(_ coordinator: TitleCoordinator) async {
        coordinator.wake()
        await coordinator.settle()
    }

    private func title(_ store: LocalStore, _ id: String) async throws -> String? {
        try await store.writtenTitles(kind: .dictation, ids: [id])[id]
    }

    @Test func aResidentMainModelTitlesARecentDictation() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await dictate(fixture.store)
        await run(make(fixture.store))
        #expect(try await title(fixture.store, id) == Self.title)
        #expect(gates.changed == [id])
        #expect(service.requests.map(\.role) == [.notes])
        #expect(service.requests.first?.expectedModelID == Self.modelID)
        #expect(gates.sleeps == 0)
    }

    @Test func nothingIsAskedWhileAGateIsClosed() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await dictate(fixture.store)
        let closed: [@MainActor (Gates, Service) -> Void] = [
            { gates, _ in gates.recording = true },
            { gates, _ in gates.guardHeld = true },
            { gates, _ in gates.lowPower = true },
            { _, service in service.state.withLock { $0.connected = false } },
            { _, service in service.state.withLock { $0.status = Service.status(pressure: .warning) } },
            { _, service in service.state.withLock { $0.status = Service.status(slot: .second) } },
            { _, service in service.state.withLock { $0.status = Service.status(resident: false) } },
        ]
        for close in closed {
            gates.recording = false
            gates.guardHeld = false
            gates.lowPower = false
            service.state.withLock {
                $0.connected = true
                $0.status = Service.status()
            }
            close(gates, service)
            let sleeps = gates.sleeps
            await run(make(fixture.store))
            #expect(service.requests.isEmpty)
            #expect(gates.sleeps == sleeps + 1)
        }
        #expect(try await title(fixture.store, id) == nil)
    }

    @Test func olderItemsWaitForAMacThatIsPluggedInAndLeftAlone() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await dictate(fixture.store, hoursAgo: 48)
        for (onPower, idle) in [(false, 600.0), (true, 299.0)] {
            gates.onPower = onPower
            gates.idle = idle
            await run(make(fixture.store))
            #expect(service.requests.isEmpty)
        }
        gates.onPower = true
        gates.idle = 300
        await run(make(fixture.store))
        #expect(try await title(fixture.store, id) == Self.title)
    }

    @Test func theNewestIsFirstAndAWaitEndsWhenTheGateOpens() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let older = try await dictate(fixture.store, "send the budget to the whole team before Friday", hoursAgo: 2)
        let newer = try await dictate(fixture.store)
        service.state.withLock { $0.replies = [Self.title, "Send the budget"] }
        gates.guardHeld = true
        let gates = gates
        gates.onSleep = { gates.guardHeld = false }
        await run(make(fixture.store))
        #expect(gates.changed == [newer, older])
        #expect(try await title(fixture.store, older) == "Send the budget")
    }

    /// The library is read once to see that something waits, and again only when a title can be written.
    @Test(arguments: [true, false])
    func theLibraryIsNotReadAgainWhileNothingCanBeWritten(dictating: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await dictate(fixture.store)
        let gates = gates
        let service = service
        if dictating {
            gates.guardHeld = true
        } else {
            service.state.withLock { $0.connected = false }
        }
        gates.onSleep = {
            guard gates.sleeps == 5 else { return }
            gates.guardHeld = false
            service.state.withLock { $0.connected = true }
        }
        let store = CountingStore(fixture.store)
        await run(make(store))
        #expect(try await title(fixture.store, id) == Self.title)
        #expect(gates.sleeps == 5)
        // The first look, the one that finds the item, and the last, which finds nothing more.
        #expect(store.lists.withLock { $0 } == 3)
    }

    @Test func aRefusedTitleIsStoredAndNotAskedForAgain() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await dictate(fixture.store)
        service.state.withLock { $0.replies = ["Call Cameron about taxes"] }
        let coordinator = make(fixture.store)
        await run(coordinator)
        await run(coordinator)
        #expect(service.requests.count == 1)
        #expect(try await title(fixture.store, id) == nil)
        #expect(try await fixture.store.itemTitleRecord(kind: .dictation, id: id) != nil)
        #expect(gates.changed.isEmpty)
    }

    @Test func turningItOffDuringARequestSavesNothingAndRemovesTheWrittenTitles() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let older = try await dictate(fixture.store, hoursAgo: 2)
        let coordinator = make(fixture.store)
        await run(coordinator)
        #expect(try await title(fixture.store, older) == Self.title)

        let newer = try await dictate(fixture.store)
        let gates = gates
        service.during.withLock {
            $0 = {
                await MainActor.run {
                    gates.enabled = false
                    gates.off = Task { await coordinator.settingChanged() }
                }
                // Lets the setting's task cancel the run before the reply.
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        await run(coordinator)
        await gates.off?.value
        #expect(try await title(fixture.store, older) == nil)
        #expect(try await title(fixture.store, newer) == nil)
        #expect(gates.changed.last == .some(nil))
    }

    /// A dictation that starts while the status is read stops the request.
    @Test func aDictationStartingDuringTheStatusReadStopsTheRequest() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        try await dictate(fixture.store)
        let gates = gates
        service.duringStatus.withLock { $0 = { await MainActor.run { gates.guardHeld = true } } }
        await run(make(fixture.store))
        #expect(service.requests.isEmpty)
        #expect(gates.sleeps == 1)
    }

    @Test func aFailedRequestIsNotRepeatedUntilTheNextLaunch() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await dictate(fixture.store)
        service.state.withLock { $0.fails = true }
        let coordinator = make(fixture.store)
        await run(coordinator)
        await run(coordinator)
        #expect(service.requests.count == 1)
        #expect(try await title(fixture.store, id) == nil)
        await run(make(fixture.store))
        #expect(try await title(fixture.store, id) == Self.title)
    }

    /// The setting was turned off while the library was closed.
    @Test func startingWithTheSettingOffRemovesTheWrittenTitles() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await dictate(fixture.store)
        await run(make(fixture.store))
        #expect(try await title(fixture.store, id) == Self.title)

        gates.enabled = false
        let coordinator = make(fixture.store)
        coordinator.start(DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {}))
        defer { coordinator.stop() }
        for _ in 0..<500 where gates.changed.last != .some(nil) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await title(fixture.store, id) == nil)
        #expect(gates.changed.last == .some(nil))
    }
}
