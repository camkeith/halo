import Foundation
import os

/// The app's typed side of `HaloLLMServiceXPC` (add-llm-service D3, D9). Errors from a reply are thrown as the
/// service's `LLMServiceError`. An interruption during a call ends it as cancelled: `generate` returns finish
/// `.cancelled`, and other calls throw `LLMServiceError.cancelled`, so a service that exits never leaves the app
/// waiting.
///
/// The dictation guard never launches the service: `setGuard(held:)` only stores the state unless a connection
/// opened for another call is live. Every new connection sends the stored state as its first message, and while
/// the guard is held and the connection is live the client re-sends it every 20 s as a heartbeat.
public actor LLMServiceClient {
    /// Waits for a duration; tests inject a manual clock.
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    /// The heartbeat period while the guard is held (D9). The service releases after 45 s without a message.
    public static let heartbeatInterval: Duration = .seconds(20)

    private let endpoint: NSXPCListenerEndpoint?
    private let sleep: Sleep
    /// Exported on every connection; routes stream events to the call that is waiting for them (add-ask D4).
    nonisolated let sink = LLMStreamSink()
    private var connection: NSXPCConnection?
    private var guardHeld = false
    private var guardSequence: UInt64 = 0
    private var heartbeat: Task<Void, Never>?

    /// The language model service embedded in the running app.
    public static func embedded() -> LLMServiceClient {
        LLMServiceClient(endpoint: nil)
    }

    /// A client for an explicit listener endpoint (tests use `NSXPCListener.anonymous()`).
    public init(endpoint: NSXPCListenerEndpoint?, sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.endpoint = endpoint
        self.sleep = sleep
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

    /// Returns finish `.cancelled` when the call is cancelled or the connection drops while it runs.
    public func generate(_ generation: LLMRequest) async throws -> LLMResult {
        let data = try generation.jsonData()
        do {
            return try await request { service, reply in service.generate(data, withReply: reply) }
        } catch LLMServiceError.cancelled {
            return .cancelled()
        }
    }

    /// `generate` with stream events (add-ask D4). `onEvent` gets this request's events in order and none after
    /// this returns; it should only hand them on. NSXPC can deliver the reply ahead of the last events. On `.stop`
    /// or `.length`, the client reconciles the preview with the result on the client's executor before returning.
    /// Append `.text` events and replace the preview on `.replaceText`, which only the client emits. The result
    /// remains authoritative. Cancellation or connection loss returns `.cancelled` without reconciliation.
    public func generateStreaming(
        _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
    ) async throws -> LLMResult {
        let data = try generation.jsonData()
        sink.open(generation.id, handler: onEvent)
        defer { sink.close(generation.id) }
        do {
            let result: LLMResult = try await request { service, reply in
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

    /// One way, over a live connection only: with no connection nothing is running to cancel.
    public func cancel(requestID: UUID) {
        guard let connection else { return }
        Self.proxy(connection)?.cancel(requestID: requestID.uuidString)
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

    /// One way. Debug builds of the service run the pressure handler; Release ignores it (D18).
    public func simulatePressure(_ level: LLMPressure) {
        Self.proxy(activeConnection())?.simulatePressure(level: level.rawValue)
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
        _ send: (any HaloLLMServiceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws -> Value {
        let reply: LLMReply<Value>
        do {
            reply = try await XPCConnection.call(on: activeConnection(), as: (any HaloLLMServiceXPC).self) {
                service, finish in
                send(service) { @Sendable data in
                    do {
                        finish(.success(try LLMReply<Value>(jsonData: data)))
                    } catch {
                        finish(.failure(.badReply(description: String(describing: error))))
                    }
                }
            }
        } catch ServiceClientError.connectionFailed {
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

    /// Opens a connection when none is live; its first message is the stored guard state.
    private func activeConnection() -> NSXPCConnection {
        if let connection { return connection }
        let connection = XPCConnection.open(
            kind: .llm, endpoint: endpoint, interface: NSXPCInterface(with: HaloLLMServiceXPC.self),
            exportedInterface: NSXPCInterface(with: HaloLLMStreamSinkXPC.self), exportedObject: sink,
            interruptionHandler: { @Sendable [weak self] in Task { await self?.connectionInterrupted() } },
            invalidated: { @Sendable [weak self] id in
                Task { await self?.connectionInvalidated(id) }
            })
        self.connection = connection
        Self.proxy(connection)?.setDictationGuard(held: guardHeld, sequence: guardSequence)
        restartHeartbeat()
        return connection
    }

    /// The service exited (for example under critical pressure). Drop the connection so the next call opens a new
    /// one, which sends the guard first; the relaunched service loads lazily.
    private func connectionInterrupted() {
        HaloLog.xpc.notice("connection interrupted service=llm")
        connection?.invalidate()
    }

    /// Drops the invalidated connection so the next call reconnects, and stops the heartbeat.
    private func connectionInvalidated(_ id: ObjectIdentifier) {
        guard let connection, ObjectIdentifier(connection) == id else { return }
        self.connection = nil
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
