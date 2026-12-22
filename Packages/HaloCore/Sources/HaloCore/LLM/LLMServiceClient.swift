import Foundation
import os

/// The app's typed side of `HaloLLMServiceXPC` (add-llm-service D3, D9). Errors from a reply are thrown as the
/// service's `LLMServiceError`. An interruption during a call ends it as cancelled: `generate` returns finish
/// `.cancelled`, and other calls throw `LLMServiceError.cancelled`, so a service that exits never leaves the app
/// waiting. With peer signing on, a connection first answers a ping before its first call; a connection that never
/// answered was refused or never launched, so that call throws the content-free `connectionFailed` instead.
///
/// The dictation guard never launches the service: `setGuard(held:)` only stores the state unless a connection
/// opened for another call is live. Every new connection sends the stored state as its first message, and while
/// the guard is held and the connection is live the client re-sends it every 20 s as a heartbeat. The count of removed
/// texts is stored the same way and follows the guard on a new connection.
public actor LLMServiceClient {
    /// Waits for a duration; tests inject a manual clock.
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    /// The heartbeat period while the guard is held (D9). The service releases after 45 s without a message.
    public static let heartbeatInterval: Duration = .seconds(20)

    private let destination: XPCConnection.Destination
    private let peerSigning: PeerSigningPolicy.Configuration
    /// Whether transport errors are content-free and refusal is told apart from the service exiting.
    private let authenticated: Bool
    private let sleep: Sleep
    /// Exported on every connection; routes stream events to the call that is waiting for them (add-ask D4).
    nonisolated let sink = LLMStreamSink()
    private var transport: XPCConnection.Transport?
    private var connection: NSXPCConnection? { transport?.connection }
    #if !HALO_DISTRIBUTION
        var connectionIdentity: UUID? { transport?.id }
    #endif
    /// The last connection whose peer replied. A failure on it is the running service exiting (`cancelled`).
    private var answeredTransportID: UUID?
    /// Generations not sent yet, because their connection has not answered; true once cancelled.
    private var waitingGenerations: [UUID: Bool] = [:]
    private var guardHeld = false
    private var guardSequence: UInt64 = 0
    private var heartbeat: Task<Void, Never>?
    /// The highest count `textRemoved(count:)` was given.
    private var removals = 0

    /// How long the service may take to confirm that it dropped what it kept.
    static let removalLimit: Duration = .seconds(5)

    /// The language model service embedded in the running app.
    public static func embedded(peerSigning: PeerSigningPolicy.Configuration) -> LLMServiceClient {
        LLMServiceClient(
            destination: .embedded, sleep: { try await Task.sleep(for: $0) }, peerSigning: peerSigning,
            authenticated: PeerSigningPolicy.authenticates(peerSigning))
    }

    #if !HALO_DISTRIBUTION
        public static func embedded() -> LLMServiceClient { embedded(peerSigning: nil) }

        /// A client for an explicit listener endpoint (tests use `NSXPCListener.anonymous()`).
        public init(endpoint: NSXPCListenerEndpoint?, sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
            self.init(endpoint: endpoint, sleep: sleep, peerSigning: nil)
        }

        init(endpoint: NSXPCListenerEndpoint?, sleep: @escaping Sleep, peerSigning: PeerSigningPolicy?) {
            self.init(
                destination: .init(testEndpoint: endpoint), sleep: sleep, peerSigning: peerSigning,
                authenticated: PeerSigningPolicy.authenticates(peerSigning))
        }

        /// Tests only: the signed lane's transport handling against an unsigned test listener, which no signing
        /// requirement admits.
        init(signedLaneEndpoint endpoint: NSXPCListenerEndpoint) {
            self.init(
                destination: .init(testEndpoint: endpoint), sleep: { try await Task.sleep(for: $0) }, peerSigning: nil,
                authenticated: true)
        }
    #endif

    private init(
        destination: XPCConnection.Destination, sleep: @escaping Sleep, peerSigning: PeerSigningPolicy.Configuration,
        authenticated: Bool
    ) {
        self.destination = destination
        self.sleep = sleep
        self.peerSigning = peerSigning
        self.authenticated = authenticated
    }

    isolated deinit {
        heartbeat?.cancel()
        connection?.invalidate()
    }

    /// Whether a connection is open; Settings polls `status` only while this is true.
    public var hasLiveConnection: Bool { connection != nil }

    public func status() async throws -> LLMServiceStatus {
        try await request { service, reply in service.status(withReply: reply) }
    }

    public func activate(_ activation: ActivateRequest) async throws -> SwitchOutcome {
        let data = try activation.jsonData()
        return try await request { service, reply in service.activate(data, withReply: reply) }
    }

    /// Returns finish `.cancelled` on cancellation or when the service exits. With peer signing on, a connection that
    /// never answered throws `connectionFailed`.
    public func generate(_ generation: LLMRequest) async throws -> LLMResult {
        let data = try generation.jsonData()
        do {
            return try await request(generationID: generation.id) { service, reply in
                service.generate(data, withReply: reply)
            }
        } catch LLMServiceError.cancelled {
            return .cancelled()
        }
    }

    /// `generate` with stream events (add-ask D4). `onEvent` gets this request's events in order and none after
    /// this returns; it should only hand them on. NSXPC can deliver the reply ahead of the last events. On `.stop`
    /// or `.length`, the client reconciles the preview with the result on the client's executor before returning.
    /// Append `.text` events and replace the preview on `.replaceText`, which only the client emits. The result
    /// remains authoritative. Cancellation or connection loss returns `.cancelled` without reconciliation, and a
    /// refused connection throws, as in `generate`.
    public func generateStreaming(
        _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
    ) async throws -> LLMResult {
        let data = try generation.jsonData()
        sink.open(generation.id, handler: onEvent)
        defer { sink.close(generation.id) }
        do {
            let result: LLMResult = try await request(generationID: generation.id) { service, reply in
                service.generateStreaming(data, withReply: reply)
            }
            if result.finish == .stop || result.finish == .length {
                sink.close(generation.id, finalText: result.text)
            }
            return result
        } catch LLMServiceError.cancelled {
            return .cancelled()
        }
    }

    /// One way, over a live connection only: with no connection nothing is running to cancel. A generation still
    /// waiting for its connection to answer is cancelled here; the service keeps a cancel for an id that reaches it
    /// first for 30 s (`ModelManager.earlyCancelLifetime`).
    public func cancel(requestID: UUID) {
        if waitingGenerations[requestID] != nil {
            waitingGenerations[requestID] = true
            return
        }
        guard let connection else { return }
        Self.proxy(connection)?.cancel(requestID: requestID.uuidString)
    }

    /// Throws `cancelled` when the caller's task is cancelled or the service ends.
    public func embed(_ embedding: EmbeddingRequest) async throws -> [[Float]] {
        let data = try embedding.jsonData()
        let reply: EmbeddingReply = try await withTaskCancellationHandler {
            try await request(generationID: embedding.id) { service, reply in service.embed(data, withReply: reply) }
        } onCancel: {
            Task { await self.cancel(requestID: embedding.id) }
        }
        guard reply.dimensions == embedding.dimensions, let vectors = reply.vectors(count: embedding.texts.count) else {
            throw LLMServiceError.loadFailed("embedding")
        }
        return vectors
    }

    public func quickCheck(_ spec: ModelSpec) async throws -> QuickCheckResult {
        let data = try spec.jsonData()
        return try await request { service, reply in service.quickCheck(data, withReply: reply) }
    }

    public func speedCheck(_ spec: ModelSpec) async throws -> SpeedMeasurement {
        let data = try spec.jsonData()
        return try await request { service, reply in service.speedCheck(data, withReply: reply) }
    }

    public func unload() async throws {
        let _: LLMAck = try await request { service, reply in service.unload(withReply: reply) }
    }

    /// Tells the service that text it may have read was removed or hidden, so that it drops every prompt state it keeps
    /// (speed-up-answers D6). `count` is how many removals there have been. Returns when nothing is kept any more. A
    /// service that is not running keeps nothing and is not launched; the next connection tells it the count before any
    /// question, because a question that read the library before the removal may be the one that starts it. A service
    /// that does not confirm gets the signal again, then `unload`, and at last loses its connection, at whose end it
    /// drops everything. Cancelling the caller changes nothing.
    public func textRemoved(count: Int) async {
        removals = max(removals, count)
        guard let id = transport?.id else { return }
        await Task {
            for attempt in 1...2 {
                if await confirms(on: id, { $0.textRemoved(count: count, withReply: $1) }) { return }
                HaloLog.llm.error("llm textRemoved unconfirmed attempt=\(attempt, privacy: .public)")
            }
            if await confirms(on: id, { $0.unload(withReply: $1) }) { return }
            HaloLog.llm.error("llm textRemoved unload unconfirmed")
            guard let transport, transport.id == id else { return }
            connectionInvalidated(id)
            transport.connection.invalidate()
        }.value
    }

    /// Whether the service confirms the call in time, or the connection is gone and the service's memory with it. The
    /// call itself cannot be cancelled, so it goes on alone after the limit. Internal for the tests.
    func confirms(
        on id: UUID, _ send: @escaping @Sendable (any HaloLLMServiceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async -> Bool {
        let (answers, answer) = AsyncStream<Bool>.makeStream()
        Task { answer.yield(await acknowledges(on: id, send)) }
        let sleep = self.sleep
        let limit = Task {
            try await sleep(Self.removalLimit)
            answer.yield(false)
        }
        defer { limit.cancel() }
        return await answers.first { _ in true } ?? false
    }

    private func acknowledges(
        on id: UUID, _ send: (any HaloLLMServiceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async -> Bool {
        guard transport?.id == id else { return true }
        do {
            let _: LLMAck = try await request(send)
            return true
        } catch LLMServiceError.cancelled {
            return true
        } catch ServiceClientError.connectionFailed {
            return true
        } catch {
            return false
        }
    }

    /// One way. Debug builds of the service run the pressure handler; Release ignores it (D18).
    public func simulatePressure(_ level: LLMPressure) {
        Self.proxy(activeTransport().connection)?.simulatePressure(level: level.rawValue)
    }

    /// Stores the guard and sends a transition over a live connection only; it never opens one (D9).
    public func setGuard(held: Bool) {
        guard held != guardHeld else { return }
        guardHeld = held
        guardSequence += 1
        if let connection {
            Self.proxy(connection)?.setDictationGuard(held: held, sequence: guardSequence)
        }
        restartHeartbeat()
    }

    /// Sends `held` again with the same sequence while held and live; false ends the heartbeat loop.
    private func sendHeartbeat() -> Bool {
        guard guardHeld, let connection else { return false }
        Self.proxy(connection)?.setDictationGuard(held: true, sequence: guardSequence)
        return true
    }

    private func restartHeartbeat() {
        heartbeat?.cancel()
        heartbeat = nil
        guard guardHeld, connection != nil else { return }
        let sleep = self.sleep
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(Self.heartbeatInterval) } catch { return }
                guard !Task.isCancelled, let self, await self.sendHeartbeat() else { return }
            }
        }
    }

    private func request<Value: Codable & Sendable>(
        generationID: UUID? = nil,
        _ send: (any HaloLLMServiceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws -> Value {
        let reply: LLMReply<Value>
        // A generation whose caller stopped before it reached this actor sends nothing: its cancel may have found no
        // connection to go out on.
        if generationID != nil, Task.isCancelled { throw LLMServiceError.cancelled }
        let active = activeTransport()
        do {
            if authenticated, answeredTransportID != active.id {
                // A listener refusal interrupts like a crash, so a connection proves its peer with a ping first;
                // a later failure on it is the service exiting (add-llm-service D9), not a refusal.
                if let generationID { waitingGenerations[generationID] = false }
                defer { if let generationID { waitingGenerations[generationID] = nil } }
                let _: Bool = try await XPCConnection.call(
                    on: active.connection, authenticated: true, as: (any HaloLLMServiceXPC).self
                ) { service, finish in
                    service.ping { @Sendable _ in finish(.success(true)) }
                }
                answeredTransportID = active.id
                if let generationID, waitingGenerations[generationID] == true || Task.isCancelled {
                    throw LLMServiceError.cancelled
                }
            }
            reply = try await XPCConnection.call(
                on: active.connection, authenticated: authenticated, as: (any HaloLLMServiceXPC).self
            ) { service, finish in
                send(service) { @Sendable data in
                    do {
                        finish(.success(try LLMReply<Value>(jsonData: data)))
                    } catch {
                        finish(.failure(.badReply(description: String(describing: error))))
                    }
                }
            }
            answeredTransportID = active.id
        } catch let error as ServiceClientError {
            guard case .connectionFailed = error else { throw error }
            if authenticated {
                // A rejected peer can fail the call without promptly delivering invalidation.
                active.connection.invalidate()
                connectionInvalidated(active.id)
                if answeredTransportID != active.id { throw error }
            }
            throw LLMServiceError.cancelled
        }
        switch reply {
        case .value(let value): return value
        case .failure(let error): throw error
        }
    }

    private static func proxy(_ connection: NSXPCConnection) -> (any HaloLLMServiceXPC)? {
        connection.remoteObjectProxy as? any HaloLLMServiceXPC
    }

    /// Opens a connection when none is live; its first messages are the stored guard state and the count of removals.
    private func activeTransport() -> XPCConnection.Transport {
        if let transport { return transport }
        let transport = XPCConnection.open(
            kind: .llm, destination: destination, peerSigning: peerSigning,
            interface: NSXPCInterface(with: HaloLLMServiceXPC.self),
            exportedInterface: NSXPCInterface(with: HaloLLMStreamSinkXPC.self), exportedObject: sink,
            interruptionHandler: { @Sendable [weak self] id in Task { await self?.connectionInterrupted(id) } },
            invalidated: { @Sendable [weak self] id in
                Task { await self?.connectionInvalidated(id) }
            })
        self.transport = transport
        Self.proxy(transport.connection)?.setDictationGuard(held: guardHeld, sequence: guardSequence)
        // A count that comes after a question of this connection does its work too: it drops what the question kept.
        if removals > 0 { Self.proxy(transport.connection)?.textRemoved(count: removals) { _ in } }
        restartHeartbeat()
        return transport
    }

    /// The service exited (for example under critical pressure). Drop the connection so the next call opens a new
    /// one, which sends the guard first; the relaunched service loads lazily.
    func connectionInterrupted(_ id: UUID) {
        guard let transport, transport.id == id else { return }
        HaloLog.xpc.notice("connection interrupted service=llm")
        connectionInvalidated(id)
        transport.connection.invalidate()
    }

    /// Drops the invalidated connection so the next call reconnects, and stops the heartbeat.
    private func connectionInvalidated(_ id: UUID) {
        guard transport?.id == id else { return }
        transport = nil
        restartHeartbeat()
    }
}

/// The client's stream sink (add-ask D4). XPC delivers a connection's messages in order on one queue; each event
/// goes to its request's handler only while that request's call runs, and only when its sequence is newer than the
/// last one delivered, so a repeated or stale event is dropped. A handler is never called after `close` returns.
final class LLMStreamSink: NSObject, HaloLLMStreamSinkXPC, Sendable {
    private final class Route: @unchecked Sendable {  // Mutable route state is guarded by `lock`.
        let lock = NSLock()
        let handler: @Sendable (LLMStreamEvent) -> Void
        var last = Int.min
        var open = true
        var deliveredText = ""

        init(handler: @escaping @Sendable (LLMStreamEvent) -> Void) {
            self.handler = handler
        }
    }

    private let routes = OSAllocatedUnfairLock(initialState: [UUID: Route]())

    func open(_ requestID: UUID, handler: @escaping @Sendable (LLMStreamEvent) -> Void) {
        routes.withLock { $0[requestID] = Route(handler: handler) }
    }

    func close(_ requestID: UUID, finalText: String? = nil) {
        guard let route = routes.withLock({ $0.removeValue(forKey: requestID) }) else { return }
        route.lock.lock()
        defer { route.lock.unlock() }
        route.open = false
        // Compare scalars, not Characters: a final combining mark can extend the last displayed grapheme.
        let prefix = route.deliveredText.unicodeScalars
        guard let finalText, route.last < Int.max else { return }
        let kind: LLMStreamEvent.Kind
        if finalText.unicodeScalars.starts(with: prefix) {
            let tail = String(finalText.unicodeScalars.dropFirst(prefix.count))
            guard !tail.isEmpty else { return }
            kind = .text(tail)
        } else {
            kind = .replaceText(finalText)
        }
        let sequence = route.last == Int.min ? 1 : route.last + 1
        route.handler(LLMStreamEvent(requestID: requestID, sequence: sequence, kind: kind))
    }

    func deliver(_ event: Data) {
        guard let event = try? LLMStreamEvent(jsonData: event),
            let route = routes.withLock({ $0[event.requestID] })
        else { return }
        // Only a completed reply can authorize replacing the preview.
        if case .replaceText = event.kind { return }
        route.lock.lock()
        defer { route.lock.unlock() }
        guard route.open, event.sequence > route.last else { return }
        route.last = event.sequence
        if case .text(let text) = event.kind { route.deliveredText += text }
        route.handler(event)
    }
}
