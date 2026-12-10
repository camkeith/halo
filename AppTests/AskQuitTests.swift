import AppKit
import HaloCore
import HaloData
import Testing

@testable import Halo

@Suite @MainActor struct AskQuitTests {
    @Test func idleQuitDoesNotPrompt() async throws {
        let runner = HeldDrain(writing: false)
        let subject = AskQuit(
            runner: runner,
            present: { _ in
                Issue.record("Idle Ask should not present a quit alert")
                return .alertFirstButtonReturn
            })
        var replies: [Bool] = []
        #expect(subject.request { replies.append($0) } == .terminateLater)
        try await waitUntil { await runner.drainStarted }
        await runner.releaseDrain()
        try await waitUntil { !replies.isEmpty }
        #expect(replies == [true])
    }

    @Test func waitCancelsQuitWithoutStoppingTheReply() async throws {
        let runner = HeldDrain(writing: true)
        var alertCount = 0
        let subject = AskQuit(
            runner: runner,
            present: { alert in
                alertCount += 1
                #expect(alert.messageText == "A reply is still writing.")
                #expect(alert.buttons.map(\.title) == ["Wait", "Quit"])
                return .alertFirstButtonReturn
            })
        var replies: [Bool] = []
        #expect(subject.request { replies.append($0) } == .terminateLater)
        try await waitUntil { !replies.isEmpty }
        #expect(replies == [false])
        #expect(await runner.isWriting())
        #expect(await !runner.drainStarted)

        #expect(subject.request { replies.append($0) } == .terminateLater)
        try await waitUntil { replies.count == 2 }
        #expect(replies == [false, false])
        #expect(alertCount == 2)
    }

    @Test func deferredReplyRunsInAppKitsTerminationMode() {
        let runner = HeldDrain(writing: true)
        let subject = AskQuit(runner: runner, present: { _ in .alertFirstButtonReturn })
        var replies: [Bool] = []
        #expect(subject.request { replies.append($0) } == .terminateLater)

        // AppKit services this mode, not the default one, while a termination reply is outstanding.
        let timer = Timer(timeInterval: 0.025, repeats: true) { _ in }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        let deadline = ContinuousClock.now + .seconds(2)
        while replies.isEmpty, ContinuousClock.now < deadline {
            RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.025))
        }
        #expect(replies == [false])
    }

    @Test func quitDoesNotReplyUntilTheDrainFinishes() async throws {
        let runner = HeldDrain(writing: true)
        defer { runner.release.finish() }
        var alertCount = 0
        let subject = AskQuit(
            runner: runner,
            present: { _ in
                alertCount += 1
                return .alertSecondButtonReturn
            })
        var replies: [Bool] = []
        #expect(subject.request { replies.append($0) } == .terminateLater)
        try await waitUntil { await runner.drainStarted }
        #expect(replies.isEmpty)
        #expect(subject.request { replies.append($0) } == .terminateLater)
        await runner.releaseDrain()
        try await waitUntil { !replies.isEmpty }
        #expect(replies == [true])
        #expect(alertCount == 1)
    }

    @Test func confirmedQuitKeepsPartialTextOnReopen() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let thread = AskThread.start(
            text: "Synthetic question", lookIn: AskScope(shipped: [.dictations]), at: .now)
        let first = try #require(thread.selectedPath().first)
        let id = try await fixture.store.createConversation(firstVersion: first, attachments: [], at: .now)
        let runner = AskRunner(store: fixture.store, service: HeldGeneration(), tier: .essentials)
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        try await runner.enqueue(chatID: id, versionID: first.id, model: model)
        try await waitUntil { await runner.preview(in: id)?.text == "Partial before quit" }

        var presented = false
        let subject = AskQuit(
            runner: runner,
            present: { _ in
                presented = true
                return .alertSecondButtonReturn
            })
        var replies: [Bool] = []
        #expect(subject.request { replies.append($0) } == .terminateLater)
        try await waitUntil { !replies.isEmpty }
        #expect(presented)
        #expect(replies == [true])
        let reopened = try await fixture.reopened()
        let reply = try await reopened.conversation(id: id)?.version(id: first.id)?.reply
        #expect(reply?.state == .stopped)
        #expect(reply?.text == "Partial before quit")
    }

    private func waitUntil(
        at location: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while await !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(await condition(), sourceLocation: location)
    }

    private actor HeldDrain: AskQuitWork {
        let writing: Bool
        private(set) var drainStarted = false
        private let stream: AsyncStream<Void>
        nonisolated let release: AsyncStream<Void>.Continuation

        init(writing: Bool) {
            self.writing = writing
            (stream, release) = AsyncStream.makeStream()
        }

        func isWriting() -> Bool { writing }

        func drainForQuit() async -> Bool {
            drainStarted = true
            for await _ in stream {}
            return true
        }

        func releaseDrain() { release.finish() }
    }

    private actor HeldGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            onEvent(.init(requestID: request.id, sequence: 1, kind: .text("Partial before quit")))
            try await Task.sleep(for: .seconds(10))
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
    }
}
