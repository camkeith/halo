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

    private let destination: XPCConnection.Destination
    private let peerSigning: PeerSigningPolicy.Configuration
    private let sleep: Sleep
    private var transport: (connection: NSXPCConnection, id: UUID)?
    private var connection: NSXPCConnection? { transport?.connection }
    #if !HALO_DISTRIBUTION
        var connectionIdentity: UUID? { transport?.id }
    #endif
    private var guardHeld = false
    private var guardSequence: UInt64 = 0
    private var heartbeat: Task<Void, Never>?

    /// The language model service embedded in the running app.
    public static func embedded(peerSigning: PeerSigningPolicy.Configuration) -> LLMServiceClient {
        LLMServiceClient(destination: .embedded, sleep: { try await Task.sleep(for: $0) }, peerSigning: peerSigning)
    }

    #if !HALO_DISTRIBUTION
        public static func embedded() -> LLMServiceClient { embedded(peerSigning: nil) }

        /// A client for an explicit listener endpoint (tests use `NSXPCListener.anonymous()`).
        public init(endpoint: NSXPCListenerEndpoint?, sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
            self.init(endpoint: endpoint, sleep: sleep, peerSigning: nil)
        }

        init(endpoint: NSXPCListenerEndpoint?, sleep: @escaping Sleep, peerSigning: PeerSigningPolicy?) {
            self.init(destination: .init(testEndpoint: endpoint), sleep: sleep, peerSigning: peerSigning)
        }
    #endif

    private init(
        destination: XPCConnection.Destination, sleep: @escaping Sleep, peerSigning: PeerSigningPolicy.Configuration
    ) {
        self.destination = destination
        self.sleep = sleep
        self.peerSigning = peerSigning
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

    /// Returns finish `.cancelled` on cancellation. A dropped connection throws when peer signing is required.
    public func generate(_ generation: LLMRequest) async throws -> LLMResult {
        let data = try generation.jsonData()
        do {
            return try await request { service, reply in service.generate(data, withReply: reply) }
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
        _ send: (any HaloLLMServiceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws -> Value {
        let reply: LLMReply<Value>
        let active = activeTransport()
        do {
            reply = try await XPCConnection.call(
                on: active.connection, authenticated: PeerSigningPolicy.authenticates(peerSigning),
                as: (any HaloLLMServiceXPC).self
            ) { service, finish in
                send(service) { @Sendable data in
                    do {
                        finish(.success(try LLMReply<Value>(jsonData: data)))
                    } catch {
                        finish(.failure(.badReply(description: String(describing: error))))
                    }
                }
            }
        } catch let error as ServiceClientError {
            guard case .connectionFailed = error else { throw error }
            if PeerSigningPolicy.authenticates(peerSigning) {
                active.connection.invalidate()
                connectionInvalidated(active.id)
                // The transport does not distinguish admission failure from other connection failures.
                throw error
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

    /// Opens a connection when none is live; its first message is the stored guard state.
    private func activeTransport() -> (connection: NSXPCConnection, id: UUID) {
        if let transport { return transport }
        // A queued callback can outlive the connection object, whose address can be reused.
        let id = UUID()
        let connection = XPCConnection.open(
            kind: .llm, destination: destination, peerSigning: peerSigning,
            interface: NSXPCInterface(with: HaloLLMServiceXPC.self),
            interruptionHandler: { @Sendable [weak self] _ in Task { await self?.connectionInterrupted(id) } },
            invalidated: { @Sendable [weak self] _ in
                Task { await self?.connectionInvalidated(id) }
            })
        let transport = (connection: connection, id: id)
        self.transport = transport
        Self.proxy(connection)?.setDictationGuard(held: guardHeld, sequence: guardSequence)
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
