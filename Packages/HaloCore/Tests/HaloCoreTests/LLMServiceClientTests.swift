import Foundation
import Testing
import os

@testable import HaloCore

/// What one fake connection received, in order.
private enum LLMEvent: Equatable, Sendable {
    case guardState(held: Bool, sequence: UInt64)
    case status, activate, generate, generateStreaming, quickCheck, speedCheck, unload
    case embed
    case cancel(String)
    case pressure(String)
    case textRemoved(Int)
}

/// Answers the LLM interface from fixed data and records what arrives on its connection.
private final class RecordingLLMResponder: NSObject, HaloLLMServiceXPC, Sendable {
    static let hang = "hang"
    static let replyBeforeTail = "reply before tail"
    static let rewrittenDecode = "rewritten decode"
    /// Counts of removed texts that this service does not confirm. After `deafCount` it does not answer `unload`
    /// either, and at `droppedCount` the connection ends.
    static let unconfirmedCount = 1_000
    static let deafCount = 1_001
    static let droppedCount = 1_002
    static let status = LLMServiceStatus(
        memoryBytes: 48 * HardwareModelTiers.gibibyte, workingSetBytes: 40_201_000_000, freeBytes: 30_000_000_000)

    let events = OSAllocatedUnfairLock(initialState: [LLMEvent]())
    let invalidateOnStatus: OSAllocatedUnfairLock<Bool>
    /// A streaming reply waits (up to 5 s) until this is true. NSXPC hands a client's incoming messages and its
    /// replies to different queues, so a reply sent right after events may overtake them; the test holds the reply
    /// until its handler saw the events, so the check is about the client's routing, not about that race.
    let streamReplyWhen: (@Sendable () -> Bool)?
    let streamFinish: LLMFinish
    /// Set to hold ping replies until the test sends them.
    let heldPings = OSAllocatedUnfairLock<[@Sendable () -> Void]?>(initialState: nil)

    init(
        invalidateOnStatus: OSAllocatedUnfairLock<Bool>, streamReplyWhen: (@Sendable () -> Bool)? = nil,
        streamFinish: LLMFinish = .stop
    ) {
        self.invalidateOnStatus = invalidateOnStatus
        self.streamReplyWhen = streamReplyWhen
        self.streamFinish = streamFinish
    }

    private func record(_ event: LLMEvent) {
        events.withLock { $0.append(event) }
    }

    private static func send<Value: Codable & Sendable>(
        _ reply: LLMReply<Value>, to block: @escaping @Sendable (Data) -> Void
    ) {
        block((try? reply.jsonData()) ?? Data())
    }

    func ping(withReply reply: @escaping @Sendable (Data) -> Void) {
        let answer: @Sendable () -> Void = {
            reply((try? PingReply(kind: .llm, version: "1", build: "1", processID: getpid()).jsonData()) ?? Data())
        }
        let held = heldPings.withLock { pings in
            pings?.append(answer)
            return pings != nil
        }
        if !held { answer() }
    }

    func status(withReply reply: @escaping @Sendable (Data) -> Void) {
        record(.status)
        let invalidate = invalidateOnStatus.withLock { value in
            defer { value = false }
            return value
        }
        if invalidate {
            NSXPCConnection.current()?.invalidate()
            return
        }
        Self.send(LLMReply.value(Self.status), to: reply)
    }

    func activate(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        record(.activate)
        Self.send(LLMReply<SwitchOutcome>.value(.selected), to: reply)
    }

    func generate(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        record(.generate)
        guard let request = try? LLMRequest(jsonData: request) else {
            Self.send(LLMReply<LLMResult>.failure(.malformedSpec), to: reply)
            return
        }
        if request.messages.first?.content == Self.hang {
            NSXPCConnection.current()?.invalidate()
            return
        }
        if request.role == .embeddings {
            Self.send(LLMReply<LLMResult>.failure(.unsupportedRole), to: reply)
            return
        }
        let result = LLMResult(text: "fake", finish: .stop, stats: LLMStats(modelID: "fake", generatedTokens: 1))
        Self.send(LLMReply.value(result), to: reply)
    }

    /// "stream" sends a phase, two text events with a repeated sequence between them, then replies "Hello";
    /// `hang` sends one text event and drops the connection (add-ask D4).
    func generateStreaming(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        record(.generateStreaming)
        guard let request = try? LLMRequest(jsonData: request) else {
            Self.send(LLMReply<LLMResult>.failure(.malformedSpec), to: reply)
            return
        }
        let connection = NSXPCConnection.current()
        let sink = connection?.remoteObjectProxy as? any HaloLLMStreamSinkXPC
        let send = { (sequence: Int, kind: LLMStreamEvent.Kind) in
            let event = LLMStreamEvent(requestID: request.id, sequence: sequence, kind: kind)
            sink?.deliver((try? event.jsonData()) ?? Data())
        }
        if request.messages.first?.content == Self.hang {
            send(1, .text("Hel"))
            connection?.invalidate()
            return
        }
        send(1, .phase(.prefill))
        send(2, .text("Hel"))
        send(2, .text("stale"))
        let rewrites = request.messages.first?.content == Self.rewrittenDecode
        if rewrites {
            send(3, .replaceText("not a final reply"))
        }
        if request.messages.first?.content != Self.replyBeforeTail, !rewrites {
            send(3, .text("lo"))
        }
        let result = LLMResult(
            text: rewrites ? "Hi" : "Hello", finish: streamFinish,
            stats: LLMStats(modelID: "fake", generatedTokens: 2))
        let ready = streamReplyWhen ?? { true }
        DispatchQueue.global().async {
            let deadline = Date().addingTimeInterval(waitLimit(.seconds(5)) / .seconds(1))
            while !ready(), Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
            Self.send(LLMReply.value(result), to: reply)
        }
    }

    func cancel(requestID: String) {
        record(.cancel(requestID))
    }

    /// One vector per text: its UTF-8 length, then zeros. A text of `hang` gets no reply.
    func embed(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        record(.embed)
        guard let request = try? EmbeddingRequest(jsonData: request), !request.texts.contains(Self.hang) else { return }
        let vectors = request.texts.map { text in
            [Float(text.utf8.count)] + [Float](repeating: 0, count: request.dimensions - 1)
        }
        Self.send(LLMReply.value(EmbeddingReply(vectors: vectors, dimensions: request.dimensions)), to: reply)
    }

    func setDictationGuard(held: Bool, sequence: UInt64) {
        record(.guardState(held: held, sequence: sequence))
    }

    func quickCheck(_ spec: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        record(.quickCheck)
        Self.send(LLMReply.value(QuickCheckResult(passed: true)), to: reply)
    }

    func speedCheck(_ spec: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        record(.speedCheck)
        Self.send(LLMReply.value(LLMContractTests.measurement), to: reply)
    }

    func unload(withReply reply: @escaping @Sendable (Data) -> Void) {
        record(.unload)
        if events.withLock({ $0.contains(.textRemoved(Self.deafCount)) }) { return }
        Self.send(LLMReply.value(LLMAck()), to: reply)
    }

    func simulatePressure(level: String) {
        record(.pressure(level))
    }

    func textRemoved(count: Int, withReply reply: @escaping @Sendable (Data) -> Void) {
        record(.textRemoved(count))
        if count == Self.droppedCount { NSXPCConnection.current()?.invalidate() }
        if count >= Self.unconfirmedCount { return }
        Self.send(LLMReply.value(LLMAck()), to: reply)
    }
}

/// Collects one request's stream events.
private final class EventLog: Sendable {
    private let events = OSAllocatedUnfairLock(initialState: [LLMStreamEvent]())
    var all: [LLMStreamEvent] { events.withLock { $0 } }
    var handler: @Sendable (LLMStreamEvent) -> Void { { event in self.events.withLock { $0.append(event) } } }
}

/// Gives each accepted connection its own recording responder, so the tests count connections.
private final class RecordingLLMDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    let responders = OSAllocatedUnfairLock(initialState: [RecordingLLMResponder]())
    let invalidateOnStatus = OSAllocatedUnfairLock(initialState: false)

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let responder = RecordingLLMResponder(invalidateOnStatus: invalidateOnStatus)
        responders.withLock { $0.append(responder) }
        connection.exportedInterface = NSXPCInterface(with: HaloLLMServiceXPC.self)
        connection.exportedObject = responder
        connection.activate()
        return true
    }

    var accepted: Int { responders.withLock { $0.count } }

    func events(_ index: Int) -> [LLMEvent] {
        responders.withLock { $0[index] }.events.withLock { $0 }
    }
}

@Suite(.timeLimit(.minutes(1))) struct LLMPeerAdmissionTests {
    @Test(arguments: [true, false])
    func refusesUntrustedLLMPeerOnReconnect(checkOnClient: Bool) async throws {
        let policy = try #require(PeerSigningPolicy(teamIdentifier: "ABCDE12345"))
        let responder = RecordingLLMResponder(invalidateOnStatus: .init(initialState: false))
        let delegate = ServiceListenerDelegate(
            responder: responder, peerSigning: checkOnClient ? nil : policy,
            makeInterface: { NSXPCInterface(with: HaloLLMServiceXPC.self) })
        let listener = startListener(delegate)
        defer {
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }
        if checkOnClient {
            #expect(try await LLMServiceClient(endpoint: listener.endpoint).status() == RecordingLLMResponder.status)
        }
        let client = LLMServiceClient(
            endpoint: listener.endpoint, sleep: { try await Task.sleep(for: $0) },
            peerSigning: checkOnClient ? policy : nil)
        for _ in 0..<2 {
            if checkOnClient {
                await #expect(throws: ServiceClientError.connectionFailed(description: "xpc_transport")) {
                    try await client.status()
                }
            } else {
                await #expect(throws: LLMServiceError.cancelled) { try await client.status() }
            }
            let deadline = ContinuousClock.now + waitLimit(.seconds(5))
            while await client.hasLiveConnection, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            let hasConnection = await client.hasLiveConnection
            try #require(!hasConnection)
        }
        if !checkOnClient { #expect(responder.events.withLock { $0.isEmpty }) }
    }

    /// The signed lane keeps add-llm-service D9: a service that answered and then exits ends the call cancelled,
    /// on the first call of a new connection too, and the next call reconnects.
    @Test func signedLaneEndsAServiceExitCancelled() async throws {
        let delegate = RecordingLLMDelegate()
        let listener = startListener(delegate)
        defer { listener.invalidate() }
        let client = LLMServiceClient(signedLaneEndpoint: listener.endpoint)

        let hang = LLMRequest(
            role: .notes, messages: [LLMMessage(role: .user, content: RecordingLLMResponder.hang)], maxTokens: 8)
        #expect(try await client.generate(hang).finish == .cancelled)
        #expect(await !client.hasLiveConnection)

        #expect(try await client.status() == RecordingLLMResponder.status)
        delegate.invalidateOnStatus.withLock { $0 = true }
        await #expect(throws: LLMServiceError.cancelled) { try await client.status() }
        #expect(await !client.hasLiveConnection)

        #expect(try await client.quickCheck(ModelRegistry.qwen35_4B).passed)
        #expect(delegate.accepted == 3)
        #expect(delegate.events(0) == [.guardState(held: false, sequence: 0), .generate])
        #expect(delegate.events(2) == [.guardState(held: false, sequence: 0), .quickCheck])
    }

    /// The service does not know a request until its connection has answered the first ping, so a cancel that
    /// arrives before then stops the request from being sent at all.
    @Test(arguments: [false, true])
    func signedLaneCancelsARequestStillWaitingForAdmission(streaming: Bool) async throws {
        let responder = RecordingLLMResponder(invalidateOnStatus: .init(initialState: false))
        responder.heldPings.withLock { $0 = [] }
        let delegate = ServiceListenerDelegate(
            responder: responder, peerSigning: nil, makeInterface: { NSXPCInterface(with: HaloLLMServiceXPC.self) },
            makeRemoteInterface: { NSXPCInterface(with: HaloLLMStreamSinkXPC.self) })
        let listener = startListener(delegate)
        defer {
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }
        let client = LLMServiceClient(signedLaneEndpoint: listener.endpoint)
        let ask = LLMRequest(role: .agent, messages: [LLMMessage(role: .user, content: "Hi")], maxTokens: 8)

        func send() async throws -> LLMResult {
            streaming ? try await client.generateStreaming(ask) { _ in } : try await client.generate(ask)
        }

        async let result = send()
        #expect(await eventually { responder.heldPings.withLock { $0?.count } == 1 })
        await client.cancel(requestID: ask.id)
        let held = responder.heldPings.withLock { pings in
            defer { pings = nil }
            return pings ?? []
        }
        for answer in held { answer() }

        #expect(try await result.finish == .cancelled)
        #expect(await client.hasLiveConnection)
        #expect(try await send().finish == .stop)
        #expect(
            responder.events.withLock { $0 }
                == [.guardState(held: false, sequence: 0), streaming ? .generateStreaming : .generate])
    }

    /// A listener refusal never answers, so the signed lane reports it as the content-free transport failure.
    @Test func signedLaneReportsARefusalAsConnectionFailed() async throws {
        let policy = try #require(PeerSigningPolicy(teamIdentifier: "ABCDE12345"))
        let responder = RecordingLLMResponder(invalidateOnStatus: .init(initialState: false))
        let delegate = ServiceListenerDelegate(
            responder: responder, peerSigning: policy, makeInterface: { NSXPCInterface(with: HaloLLMServiceXPC.self) })
        let listener = startListener(delegate)
        defer {
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }
        let client = LLMServiceClient(signedLaneEndpoint: listener.endpoint)

        await #expect(throws: ServiceClientError.connectionFailed(description: "xpc_transport")) {
            try await client.quickCheck(ModelRegistry.qwen35_4B)
        }
        #expect(await !client.hasLiveConnection)
        #expect(responder.events.withLock { $0.isEmpty })
    }

    @Test func delayedInterruptionLeavesReplacementAndItsGuardIntact() async throws {
        let delegate = RecordingLLMDelegate()
        let listener = startListener(delegate)
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint)
        await client.setGuard(held: true)
        _ = try await client.status()
        let retiredID = try #require(await client.connectionIdentity)

        delegate.invalidateOnStatus.withLock { $0 = true }
        await #expect(throws: LLMServiceError.cancelled) { try await client.status() }
        try #require(await eventually { await !client.hasLiveConnection })
        #expect(delegate.accepted == 1)
        #expect(try await client.status() == RecordingLLMResponder.status)
        try #require(delegate.accepted == 2)
        let replacementID = try #require(await client.connectionIdentity)
        try #require(replacementID != retiredID)
        #expect(delegate.events(1) == [.guardState(held: true, sequence: 1), .status])

        // Deliver the retired transport's interruption at the actor after the retry has answered.
        await client.connectionInterrupted(retiredID)
        #expect(try await client.status() == RecordingLLMResponder.status)
        #expect(await client.connectionIdentity == replacementID)
        #expect(delegate.accepted == 2)
        #expect(delegate.events(1) == [.guardState(held: true, sequence: 1), .status, .status])

        await client.connectionInterrupted(replacementID)
        #expect(await !client.hasLiveConnection)
        #expect(delegate.accepted == 2)
    }
}

/// A clock the test advances by hand: each `sleep` waits until `advance()`.
private actor ManualSleeper {
    private(set) var requested: [Duration] = []
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    var waiting: Int { waiters.count }

    func sleep(_ duration: Duration) async throws {
        requested.append(duration)
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiters.append((id, $0)) }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func advance() {
        guard !waiters.isEmpty else { return }
        waiters.removeFirst().continuation.resume()
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

/// Polls `condition` for up to 5 s.
private func eventually(_ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + waitLimit(.seconds(5))
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@Suite(.timeLimit(.minutes(1)), .serialized) struct LLMServiceClientTests {
    private static let ask = LLMRequest(role: .agent, messages: [LLMMessage(role: .user, content: "Hi")], maxTokens: 8)

    private static func serve() -> (RecordingLLMDelegate, NSXPCListener) {
        let delegate = RecordingLLMDelegate()
        return (delegate, startListener(delegate))
    }

    private static let parked: LLMServiceClient.Sleep = { _ in try await Task.sleep(for: .seconds(3_600)) }

    @Test func generateRoundTrip() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)

        let result = try await client.generate(Self.ask)
        #expect(result.text == "fake")
        #expect(result.finish == .stop)
        #expect(try await client.status() == RecordingLLMResponder.status)
        #expect(try await client.activate(ActivateRequest(spec: ModelRegistry.qwen35_4B)) == .selected)
        #expect(try await client.quickCheck(ModelRegistry.qwen35_4B).passed)
        #expect(try await client.speedCheck(ModelRegistry.qwen35_4B) == LLMContractTests.measurement)
        let id = UUID()
        await client.cancel(requestID: id)
        try await client.unload()

        #expect(delegate.accepted == 1)
        #expect(
            delegate.events(0) == [
                .guardState(held: false, sequence: 0), .generate, .status, .activate, .quickCheck, .speedCheck,
                .cancel(id.uuidString), .unload,
            ])
    }

    // MARK: Removed text (speed-up-answers D6)

    @Test func removedTextIsConfirmedOnce() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        // Nothing runs, so nothing is kept, and the signal must not launch the service.
        await client.textRemoved(count: 1)
        #expect(delegate.accepted == 0)

        _ = try await client.generate(Self.ask)
        await client.textRemoved(count: 2)
        #expect(delegate.accepted == 1)
        #expect(
            delegate.events(0) == [
                .guardState(held: false, sequence: 0), .textRemoved(1), .generate, .textRemoved(2),
            ])
    }

    /// The service ended, text was removed, and a question that had read the library before that starts the service
    /// again. It knows no count of its own, so without this message it would take the question's old one and keep the
    /// removed text for the next five minutes.
    @Test func aServiceThatStartsAfterARemovalHearsOfItBeforeAnyQuestion() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        var ending = Self.ask
        ending.messages = [LLMMessage(role: .user, content: RecordingLLMResponder.hang)]
        #expect(try await client.generate(ending).finish == .cancelled)
        #expect(delegate.events(0) == [.guardState(held: false, sequence: 0), .generate])
        #expect(await eventually { await !client.hasLiveConnection })

        await client.textRemoved(count: 7)
        // A late signal of an earlier removal does not set the count back.
        await client.textRemoved(count: 6)
        #expect(delegate.accepted == 1)
        var question = Self.ask
        question.removals = 5
        _ = try await client.generate(question)
        #expect(delegate.accepted == 2)
        #expect(delegate.events(1) == [.guardState(held: false, sequence: 0), .textRemoved(7), .generate])
    }

    /// The connection can end between two tries. Its memory went with it, so the next try must not start the service.
    @Test func aTryOnAConnectionThatEndedStartsNoService() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        _ = try await client.generate(Self.ask)
        let id = try #require(await client.connectionIdentity)
        delegate.invalidateOnStatus.withLock { $0 = true }
        await #expect(throws: LLMServiceError.cancelled) { try await client.status() }
        #expect(await eventually { await !client.hasLiveConnection })

        #expect(await client.confirms(on: id) { $0.textRemoved(count: 1, withReply: $1) })
        #expect(delegate.accepted == 1)
        #expect(await !client.hasLiveConnection)
    }

    /// Also when the caller has given up: kept text must go.
    @Test(arguments: [false, true]) func removedTextThatIsNotConfirmedIsSentAgainThenUnloaded(
        cancelled: Bool
    ) async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let sleeper = ManualSleeper()
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: { try await sleeper.sleep($0) })
        _ = try await client.generate(Self.ask)
        let count = RecordingLLMResponder.unconfirmedCount

        let call = Task { await client.textRemoved(count: count) }
        for tries in 1...2 {
            #expect(await eventually { await sleeper.waiting == 1 })
            #expect(await eventually { delegate.events(0).filter { $0 == .textRemoved(count) }.count == tries })
            if cancelled { call.cancel() }
            await sleeper.advance()
        }
        await call.value
        #expect(delegate.events(0).suffix(3) == [.textRemoved(count), .textRemoved(count), .unload])
        #expect(await client.hasLiveConnection)
        #expect(await sleeper.requested == [.seconds(5), .seconds(5), .seconds(5)])
    }

    /// The service drops what it keeps for a connection when that connection ends.
    @Test func aServiceThatAnswersNothingLosesItsConnection() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: { _ in })
        _ = try await client.generate(Self.ask)
        await client.textRemoved(count: RecordingLLMResponder.deafCount)
        #expect(await !client.hasLiveConnection)
        #expect(delegate.accepted == 1)
    }

    @Test func aServiceThatIsGoneGetsNothingMore() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        _ = try await client.generate(Self.ask)
        let count = RecordingLLMResponder.droppedCount
        await client.textRemoved(count: count)
        #expect(delegate.events(0).suffix(2) == [.generate, .textRemoved(count)])
        #expect(delegate.accepted == 1)
    }

    private static func embedding(_ texts: [String]) -> EmbeddingRequest {
        EmbeddingRequest(spec: ModelRegistry.qwen3Embedding, texts: texts, purpose: .query, dimensions: 3)
    }

    @Test func embedRoundTrip() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        #expect(try await client.embed(Self.embedding(["ab", "c"])) == [[2, 0, 0], [1, 0, 0]])
        withExtendedLifetime(delegate) {}
    }

    @Test func cancellingTheCallerCancelsTheEmbedding() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        let request = Self.embedding([RecordingLLMResponder.hang])
        let task = Task { try await client.embed(request) }
        #expect(await eventually { delegate.accepted == 1 && delegate.events(0).contains(.embed) })
        task.cancel()
        #expect(await eventually { delegate.events(0).contains(.cancel(request.id.uuidString)) })
    }

    @Test func aReplyOfTheWrongSizeIsNotVectors() {
        let reply = EmbeddingReply(vectors: [[1, 2]], dimensions: 2)
        #expect(reply.vectors(count: 1) == [[1, 2]])
        #expect(reply.vectors(count: 2) == nil)
    }

    @Test func serviceErrorsAreThrownAsIs() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)

        await #expect(throws: LLMServiceError.unsupportedRole) {
            try await client.generate(LLMRequest(role: .embeddings, messages: [], maxTokens: 1))
        }
        withExtendedLifetime(delegate) {}
    }

    /// A generation whose caller stopped before it reached the client sends nothing, so a cancel that found no
    /// connection loses no GPU time (round 3 run N8).
    @Test func aStoppedCallerSendsNoGeneration() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        let stopped = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.generateStreaming(Self.ask) { _ in }
        }
        #expect(try await stopped.value.finish == .cancelled)
        #expect(delegate.accepted == 0)
        // A caller that did not stop still gets its reply.
        #expect(try await client.generate(Self.ask).text == "fake")
    }

    @Test func guardWithoutAConnectionSendsNothing() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let sleeper = ManualSleeper()
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: { try await sleeper.sleep($0) })

        await client.setGuard(held: true)
        await client.cancel(requestID: UUID())
        try await Task.sleep(for: .milliseconds(200))

        #expect(delegate.accepted == 0)
        #expect(await !client.hasLiveConnection)
        #expect(await sleeper.requested.isEmpty)
    }

    @Test func aNewConnectionSendsTheGuardFirst() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)

        _ = try await client.generate(Self.ask)
        await client.setGuard(held: true)
        delegate.invalidateOnStatus.withLock { $0 = true }
        await #expect(throws: LLMServiceError.cancelled) { try await client.status() }
        #expect(await eventually { await !client.hasLiveConnection })

        _ = try await client.generate(Self.ask)

        #expect(delegate.accepted == 2)
        #expect(
            delegate.events(0) == [
                .guardState(held: false, sequence: 0), .generate, .guardState(held: true, sequence: 1), .status,
            ])
        #expect(delegate.events(1) == [.guardState(held: true, sequence: 1), .generate])
    }

    @Test func heartbeatsRepeatTheHeldStateEveryTwentySeconds() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let sleeper = ManualSleeper()
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: { try await sleeper.sleep($0) })

        _ = try await client.generate(Self.ask)
        await client.setGuard(held: true)
        for _ in 0..<2 {
            #expect(await eventually { await sleeper.waiting == 1 })
            await sleeper.advance()
            #expect(await eventually { await sleeper.waiting == 1 })
        }
        _ = try await client.status()
        await client.setGuard(held: false)
        _ = try await client.status()

        #expect(await sleeper.requested == [.seconds(20), .seconds(20), .seconds(20)])
        #expect(
            delegate.events(0) == [
                .guardState(held: false, sequence: 0), .generate, .guardState(held: true, sequence: 1),
                .guardState(held: true, sequence: 1), .guardState(held: true, sequence: 1), .status,
                .guardState(held: false, sequence: 2), .status,
            ])
        #expect(await eventually { await sleeper.waiting == 0 })
    }

    /// The production delegate with the sink factory, as `HaloLLM.xpc` builds it (add-ask D4).
    private static func serveStreaming(
        finish: LLMFinish = .stop, replyWhen: (@Sendable () -> Bool)? = nil
    ) -> (ServiceListenerDelegate, NSXPCListener) {
        let delegate = ServiceListenerDelegate(
            responder: RecordingLLMResponder(
                invalidateOnStatus: OSAllocatedUnfairLock(initialState: false), streamReplyWhen: replyWhen,
                streamFinish: finish),
            makeInterface: { NSXPCInterface(with: HaloLLMServiceXPC.self) },
            makeRemoteInterface: { NSXPCInterface(with: HaloLLMStreamSinkXPC.self) })
        return (delegate, startListener(delegate))
    }

    @Test func streamEventsArriveInOrderBeforeTheReplyAndARepeatIsDropped() async throws {
        let log = EventLog()
        let (delegate, listener) = Self.serveStreaming(replyWhen: { log.all.last?.sequence == 3 })
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        let request = LLMRequest(role: .agent, messages: [LLMMessage(role: .user, content: "stream")], maxTokens: 8)

        let result = try await client.generateStreaming(request, onEvent: log.handler)

        // The handler stops at return, so whatever it holds now arrived before the reply.
        let events = log.all
        #expect(events.map(\.sequence) == [1, 2, 3])
        #expect(events.allSatisfy { $0.requestID == request.id })
        #expect(events.map(\.kind) == [.phase(.prefill), .text("Hel"), .text("lo")])
        #expect(result.text == "Hello")
        #expect(result.finish == .stop)
        withExtendedLifetime(delegate) {}
    }

    @Test(arguments: [LLMFinish.stop, .length, .cancelled])
    func terminalReplyCompletesTextOnlyForSuccessfulFinishes(_ finish: LLMFinish) async throws {
        let log = EventLog()
        let (delegate, listener) = Self.serveStreaming(finish: finish, replyWhen: { log.all.last?.sequence == 2 })
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        let request = LLMRequest(
            role: .agent, messages: [LLMMessage(role: .user, content: RecordingLLMResponder.replyBeforeTail)],
            maxTokens: 8)

        let result = try await client.generateStreaming(request, onEvent: log.handler)

        #expect(result.finish == finish)
        #expect(result.text == "Hello")
        let events = log.all
        if finish == .cancelled {
            #expect(events.map(\.kind) == [.phase(.prefill), .text("Hel")])
            #expect(events.map(\.sequence) == [1, 2])
        } else {
            #expect(events.map(\.kind) == [.phase(.prefill), .text("Hel"), .text("lo")])
            #expect(events.map(\.sequence) == [1, 2, 3])
        }
        #expect(events.allSatisfy { $0.requestID == request.id })
        let lateTail = LLMStreamEvent(requestID: request.id, sequence: 4, kind: .text("lo"))
        client.sink.deliver(try lateTail.jsonData())
        #expect(log.all == events)
        withExtendedLifetime(delegate) {}
    }

    @Test(arguments: [LLMFinish.stop, .length])
    func terminalReplyReconcilesARewrittenDecodeBeforeReturning(_ finish: LLMFinish) async throws {
        let log = EventLog()
        let (delegate, listener) = Self.serveStreaming(finish: finish, replyWhen: { log.all.last?.sequence == 2 })
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        let request = LLMRequest(
            role: .agent, messages: [LLMMessage(role: .user, content: RecordingLLMResponder.rewrittenDecode)],
            maxTokens: 8)

        let result = try await client.generateStreaming(request, onEvent: log.handler)

        #expect(result.finish == finish)
        #expect(result.text == "Hi")
        let events = log.all
        #expect(events.map(\.kind) == [.phase(.prefill), .text("Hel"), .replaceText(result.text)])
        #expect(events.map(\.sequence) == [1, 2, 3])
        #expect(events.allSatisfy { $0.requestID == request.id })
        let lateTail = LLMStreamEvent(requestID: request.id, sequence: 4, kind: .text("lo"))
        client.sink.deliver(try lateTail.jsonData())
        #expect(log.all == events)
        withExtendedLifetime(delegate) {}
    }

    @Test func invalidationMidStreamEndsCancelledAndLaterEventsAreIgnored() async throws {
        let (delegate, listener) = Self.serveStreaming()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)
        let log = EventLog()
        let request = LLMRequest(
            role: .agent, messages: [LLMMessage(role: .user, content: RecordingLLMResponder.hang)], maxTokens: 8)

        let result = try await client.generateStreaming(request, onEvent: log.handler)

        #expect(result.finish == .cancelled)
        #expect(result.text.isEmpty)
        #expect(log.all.map(\.kind) == [.text("Hel")])
        let late = LLMStreamEvent(requestID: request.id, sequence: 9, kind: .text("late"))
        client.sink.deliver(try late.jsonData())
        #expect(log.all.count == 1)
        withExtendedLifetime(delegate) {}
    }

    @Test func invalidationDuringGenerateEndsItCancelled() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)

        let result = try await client.generate(
            LLMRequest(
                role: .notes, messages: [LLMMessage(role: .user, content: RecordingLLMResponder.hang)], maxTokens: 8))

        #expect(result.finish == .cancelled)
        #expect(result.text.isEmpty)
        withExtendedLifetime(delegate) {}
    }
}
