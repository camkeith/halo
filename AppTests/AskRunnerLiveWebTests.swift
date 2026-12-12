import Foundation
import HaloCore
import HaloData
import Synchronization
import Testing

@testable import Halo

@Suite struct AskRunnerLiveWebTests {
    private static let webText = "publicanswercanary"
    private static let excerpt = "publicexcerptcanary"
    private static let localText = "localanswercanary"

    private final class Consent: Sendable {
        private let current = Mutex(true)
        private let fetches = Mutex(0)
        private let fails: Bool

        init(fails: Bool = false) { self.fails = fails }

        var count: Int { fetches.withLock { $0 } }

        var liveWeb: AskRunner.LiveWeb {
            AskRunner.LiveWeb(
                fetch: {
                    self.fetches.withLock { $0 += 1 }
                    if self.fails { throw URLError(.cannotConnectToHost) }
                    return [
                        .init(
                            citation: .init(
                                title: "Public result", url: URL(string: "https://example.invalid"), provider: "Fixture"
                            ),
                            excerpt: AskRunnerLiveWebTests.excerpt)
                    ]
                },
                commit: { publish in
                    try self.current.withLock {
                        guard $0 else { return false }
                        try publish()
                        return true
                    }
                },
                cancel: { self.current.withLock { $0 = false } })
        }
    }

    private actor Service: AskStreamingService {
        let hold: AsyncStream<Void>
        var requests: [LLMRequest] = []
        var cancelled: [UUID] = []
        var groundedReturned = false

        init(hold: AsyncStream<Void>) { self.hold = hold }

        func streamAsk(
            _ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
        ) async throws -> LLMResult {
            requests.append(request)
            let grounded = request.messages.contains { $0.content.contains(AskRunnerLiveWebTests.excerpt) }
            let text = grounded ? AskRunnerLiveWebTests.webText : AskRunnerLiveWebTests.localText
            onEvent(.init(requestID: request.id, sequence: 0, kind: .text(text)))
            if grounded {
                // The held fixture ignores cancellation until the test releases it.
                await Task.detached { [hold] in for await _ in hold {} }.value
                groundedReturned = true
                onEvent(.init(requestID: request.id, sequence: 1, kind: .replaceText("lateproviderword")))
            }
            return .init(text: text, finish: .stop, stats: .init(modelID: HardwareModelTiers.qwen4B))
        }

        func cancel(requestID: UUID) async { cancelled.append(requestID) }
    }

    private actor Writes {
        let release: AsyncStream<Void>
        let failFirst: Bool
        var finishes = 0
        var flushes = 0

        init(release: AsyncStream<Void>, failFirst: Bool) {
            self.release = release
            self.failFirst = failFirst
        }

        func before(_ write: AskRunner.ReplyWrite) async throws {
            switch write {
            case .flush: flushes += 1
            case .finish:
                finishes += 1
                if finishes == 1 {
                    for await _ in release {}
                    if failFirst { throw StoreError.fileSystem }
                }
            }
        }
    }

    enum Outcome: CaseIterable { case accepted, revokeDuringStream, revokeAtCommit, stopAtCommit, saveFailure }

    @Test(arguments: Outcome.allCases)
    func liveReplyStaysOutOfSQLiteAndRetriesOnlyLocally(outcome: Outcome) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let (modelHold, modelRelease) = AsyncStream<Void>.makeStream()
        let (writeHold, writeRelease) = AsyncStream<Void>.makeStream()
        defer {
            modelRelease.finish()
            writeRelease.finish()
        }
        let service = Service(hold: modelHold)
        let writes = Writes(release: writeHold, failFirst: outcome == .saveFailure)
        let consent = Consent()
        let runner = AskRunner(
            store: fixture.store, service: service, tier: .essentials,
            beforeSavingReply: { try await writes.before($0) })
        let thread = AskThread.start(text: "plum", lookIn: AskScope(shipped: [.dictations]), at: .now)
        let first = try #require(thread.selectedPath().first)
        let version = try await runner.prepareAdmission()
        try await fixture.store.createConversation(
            id: thread.id, firstVersion: first, attachments: [], at: .now, startsReply: true)
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        try await runner.enqueue(
            chatID: thread.id, versionID: first.id, model: model, epoch: version, liveWeb: consent.liveWeb)
        try #require(await eventually { await service.requests.count == 1 })
        if outcome == .accepted { try await Task.sleep(for: .milliseconds(1_100)) }
        #expect(await runner.isWriting())
        #expect(await writes.flushes == 0)
        #expect(await runner.preview(in: thread.id)?.text == "")
        #expect(try await fixture.reply(in: thread.id)?.text == "")
        #expect(try await fixture.store.search(.chat, query: Self.webText).isEmpty)

        if outcome == .revokeDuringStream {
            try await fixture.store.insertDictation(
                rawText: "plum freshlocalpassage", cleanedText: nil, bundleID: nil, createdAt: .now)
            await runner.cancelWebSearch(in: thread.id, versionID: first.id)
            writeRelease.finish()
            try #require(await eventually { await !runner.hasPendingReply(in: thread.id) })
            #expect(await service.groundedReturned == false)
        } else {
            modelRelease.finish()
            try #require(await eventually { await writes.finishes == 1 })
            #expect(try await fixture.reply(in: thread.id)?.text == "")
            #expect(await runner.preview(in: thread.id)?.text == "")
            if outcome == .revokeAtCommit {
                await runner.cancelWebSearch(in: thread.id, versionID: first.id)
                writeRelease.finish()
            } else if outcome == .stopAtCommit {
                let stop = Task { await runner.stop(chatID: thread.id, versionID: first.id) }
                try #require(await eventually { !consent.liveWeb.isCurrent })
                writeRelease.finish()
                await stop.value
            } else {
                writeRelease.finish()
            }
            if outcome == .saveFailure {
                try #require(await eventually { await runner.preview(in: thread.id)?.saveFailed == true })
                #expect(await runner.preview(in: thread.id)?.text == "")
                #expect(try await fixture.reply(in: thread.id)?.text == "")
                await runner.retryReplySave(in: thread.id, versionID: first.id)
            }
            try #require(await eventually { await !runner.hasPendingReply(in: thread.id) })
        }
        modelRelease.finish()

        let update = await runner.updates(in: thread.id)
        var updates = update.makeAsyncIterator()
        let memory = await updates.next()?.sessionWebReplies[first.id]
        let requests = await service.requests
        let saved = try #require(try await fixture.reply(in: thread.id))
        #expect(consent.count == 1)
        #expect(try await fixture.store.search(.chat, query: Self.webText).isEmpty)
        #expect(try await fixture.store.search(.chat, query: "lateproviderword").isEmpty)
        switch outcome {
        case .accepted:
            #expect(requests.count == 1)
            #expect(saved.state == .searchOnly)
            #expect(saved.text.isEmpty && saved.modelID == nil)
            #expect(memory?.answer == Self.webText && memory?.replyID == saved.id)
            try #require(memory?.citations.map(\.title) == ["Public result"])
            await runner.retireLiveWebResults()
            #expect(await updates.next()?.sessionWebReplies.isEmpty == true)
            var follow = thread
            let next = follow.append(text: "follow up", lookIn: first.lookIn, at: .now)
            try await fixture.store.appendTurn(
                conversationID: thread.id, parentVersionID: first.id, version: next, attachments: [], startsReply: true)
            try await runner.enqueue(chatID: thread.id, versionID: next.id, model: model)
            try #require(await eventually { await service.requests.count == 2 })
            let later = try #require(await service.requests.last)
            #expect(later.messages.contains { $0.content == "plum" })
            #expect(later.messages.allSatisfy { !$0.content.contains(Self.webText) })
            #expect(later.messages.allSatisfy { !$0.content.contains(Self.excerpt) })
            await runner.waitForReply(in: thread.id)
        case .revokeDuringStream, .revokeAtCommit:
            #expect(requests.count == 2)
            #expect(Set(requests.map(\.id)).count == 2)
            #expect(requests.last?.messages.allSatisfy { !$0.content.contains(Self.excerpt) } == true)
            if outcome == .revokeDuringStream {
                #expect(requests.last?.messages.contains { $0.content.contains("freshlocalpassage") } == true)
                let groundedID = try #require(requests.first?.id)
                #expect(await eventually { await service.cancelled.contains(groundedID) })
            }
            #expect(saved.state == .done && saved.text == Self.localText)
            #expect(memory == nil)
        case .stopAtCommit:
            #expect(requests.count == 1)
            #expect(saved.state == .stopped && saved.text.isEmpty)
            #expect(memory == nil)
        case .saveFailure:
            #expect(requests.count == 1)
            #expect(saved.state == .searchOnly && saved.text.isEmpty)
            #expect(memory == nil)
        }

        let reopened = try await fixture.reopened()
        #expect(try await reopened.search(.chat, query: Self.webText).isEmpty)
        #expect(
            try await reopened.conversation(id: thread.id)?.selectedPath().first?.reply?.text
                == saved.text)
        await reopened.close()
    }

    enum SearchOnlyOutcome: CaseIterable { case citations, providerUnavailable, stop }

    @Test(arguments: SearchOnlyOutcome.allCases)
    func liveSearchWithoutAModelKeepsCitationsInMemory(outcome: SearchOnlyOutcome) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let (modelHold, modelRelease) = AsyncStream<Void>.makeStream()
        let (writeHold, writeRelease) = AsyncStream<Void>.makeStream()
        defer {
            modelRelease.finish()
            writeRelease.finish()
        }
        let service = Service(hold: modelHold)
        let writes = Writes(release: writeHold, failFirst: false)
        let consent = Consent(fails: outcome == .providerUnavailable)
        let runner = AskRunner(
            store: fixture.store, service: service, tier: .essentials,
            beforeSavingReply: { try await writes.before($0) })
        let thread = AskThread.start(text: "plum", lookIn: AskScope(shipped: [.dictations]), at: .now)
        let first = try #require(thread.selectedPath().first)
        let ticket = try await runner.prepareAdmission()
        try await fixture.store.createConversation(
            id: thread.id, firstVersion: first, attachments: [], at: .now, startsReply: true)
        try await runner.enqueue(
            chatID: thread.id, versionID: first.id, model: nil, epoch: ticket, liveWeb: consent.liveWeb)
        try #require(await eventually { await writes.finishes == 1 })
        if outcome == .stop {
            let stop = Task { await runner.stop(chatID: thread.id, versionID: first.id) }
            try #require(await eventually { !consent.liveWeb.isCurrent })
            writeRelease.finish()
            await stop.value
        } else {
            writeRelease.finish()
        }
        try #require(await eventually { await !runner.hasPendingReply(in: thread.id) })

        let update = await runner.updates(in: thread.id)
        var updates = update.makeAsyncIterator()
        let memory = await updates.next()?.sessionWebReplies[first.id]
        let saved = try #require(try await fixture.reply(in: thread.id))
        #expect(consent.count == 1)
        #expect(await service.requests.isEmpty)
        #expect(saved.text.isEmpty && saved.modelID == nil)
        #expect(saved.state == (outcome == .stop ? .stopped : .searchOnly))
        #expect(memory?.answer == nil)
        #expect(memory?.citations.map(\.title) == (outcome == .citations ? ["Public result"] : nil))
        #expect(try await fixture.store.search(.chat, query: "Public result").isEmpty)
    }

    private func eventually(_ predicate: () async -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        while clock.now < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private struct Fixture {
        let directory = FileManager.default.temporaryDirectory.appending(path: "halo-ask-live-\(UUID())")
        let keys = MemoryKeyStore()
        let store: LocalStore

        init() async throws {
            store = .askPreview(root: directory, keys: keys)
            try await store.open()
        }

        func reply(in chatID: String) async throws -> AskReply? {
            try await store.conversation(id: chatID)?.selectedPath().first?.reply
        }

        func reopened() async throws -> LocalStore {
            let reopened = LocalStore.askPreview(root: directory, keys: keys)
            try await reopened.open()
            return reopened
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }
}
