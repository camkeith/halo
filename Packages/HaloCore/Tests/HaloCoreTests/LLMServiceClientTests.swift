import Foundation
import Testing
import os

@testable import HaloCore

/// What one fake connection received, in order.
private enum LLMEvent: Equatable, Sendable {
    case guardState(held: Bool, sequence: UInt64)
    case status, activate, generate, quickCheck, speedCheck, unload
    case cancel(String)
    case pressure(String)
}

/// Answers the LLM interface from fixed data and records what arrives on its connection.
private final class RecordingLLMResponder: NSObject, HaloLLMServiceXPC, Sendable {
    static let hang = "hang"
    static let status = LLMServiceStatus(
        memoryBytes: 48 * HardwareModelTiers.gibibyte, workingSetBytes: 40_201_000_000, freeBytes: 30_000_000_000)

    let events = OSAllocatedUnfairLock(initialState: [LLMEvent]())
    let invalidateOnStatus: OSAllocatedUnfairLock<Bool>
    /// Set to hold ping replies until the test sends them.
    let heldPings = OSAllocatedUnfairLock<[@Sendable () -> Void]?>(initialState: nil)

    init(invalidateOnStatus: OSAllocatedUnfairLock<Bool>) {
        self.invalidateOnStatus = invalidateOnStatus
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

    func cancel(requestID: String) {
        record(.cancel(requestID))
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
        Self.send(LLMReply.value(LLMAck()), to: reply)
    }

    func simulatePressure(level: String) {
        record(.pressure(level))
    }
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
            let deadline = ContinuousClock.now + .seconds(5)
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
    @Test func signedLaneCancelsARequestStillWaitingForAdmission() async throws {
        let responder = RecordingLLMResponder(invalidateOnStatus: .init(initialState: false))
        responder.heldPings.withLock { $0 = [] }
        let delegate = ServiceListenerDelegate(
            responder: responder, peerSigning: nil, makeInterface: { NSXPCInterface(with: HaloLLMServiceXPC.self) })
        let listener = startListener(delegate)
        defer {
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }
        let client = LLMServiceClient(signedLaneEndpoint: listener.endpoint)
        let ask = LLMRequest(role: .agent, messages: [LLMMessage(role: .user, content: "Hi")], maxTokens: 8)

        async let result = client.generate(ask)
        #expect(await eventually { responder.heldPings.withLock { $0?.count } == 1 })
        await client.cancel(requestID: ask.id)
        let held = responder.heldPings.withLock { pings in
            defer { pings = nil }
            return pings ?? []
        }
        for answer in held { answer() }

        #expect(try await result.finish == .cancelled)
        #expect(await client.hasLiveConnection)
        #expect(try await client.generate(ask).finish == .stop)
        #expect(responder.events.withLock { $0 } == [.guardState(held: false, sequence: 0), .generate])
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
    for _ in 0..<500 {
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

    @Test func serviceErrorsAreThrownAsIs() async throws {
        let (delegate, listener) = Self.serve()
        defer { listener.invalidate() }
        let client = LLMServiceClient(endpoint: listener.endpoint, sleep: Self.parked)

        await #expect(throws: LLMServiceError.unsupportedRole) {
            try await client.generate(LLMRequest(role: .embeddings, messages: [], maxTokens: 1))
        }
        withExtendedLifetime(delegate) {}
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
