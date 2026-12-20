import Foundation
import HaloCore
import Synchronization
import os

/// The object `HaloLLM.xpc` exports (add-llm-service D3). Each call decodes its JSON, runs on the `ModelManager`
/// and replies an `LLMReply`; a request that does not decode replies `malformedSpec` and never crashes the service.
/// Each connection gets its own responder. Model work waits for preceding guard updates to reach the shared gate.
public final class LLMServiceResponder: NSObject, HaloLLMServiceXPC, ServiceConnectionObserver, Sendable {
    private enum Admission: Sendable {
        case guardUpdate(held: Bool, sequence: UInt64)
        case work(@Sendable (Bool) -> Void)
    }

    private let ping: PingResponder
    private let manager: ModelManager
    private let admission: AsyncStream<Admission>.Continuation
    private let retired = Mutex(false)

    public convenience init(ping: PingResponder, manager: ModelManager, gate: GPUGate) {
        self.init(ping: ping, manager: manager, gate: gate, onGuardCleanup: {})
    }

    init(
        ping: PingResponder, manager: ModelManager, gate: GPUGate,
        onGuardCleanup: @escaping @Sendable () -> Void
    ) {
        self.ping = ping
        self.manager = manager
        let (events, continuation) = AsyncStream<Admission>.makeStream()
        admission = continuation
        super.init()
        let session = UUID()
        Task(priority: .userInitiated) { [weak self] in
            var initialized = false
            for await event in events {
                let open = self?.isOpen == true
                switch event {
                case .guardUpdate(let held, let sequence):
                    guard open else { continue }
                    await gate.setGuard(held: held, sequence: sequence, session: session) { [weak self] in
                        self?.isOpen == true
                    }
                    initialized = true
                case .work(let dispatch):
                    // Reaching this event acknowledges application, not merely receipt, of the guard update.
                    dispatch(open && initialized)
                }
            }
            await gate.connectionInvalidated(session: session)
            onGuardCleanup()
        }
    }

    deinit { admission.finish() }

    private var isOpen: Bool { retired.withLock { !$0 } }

    public func ping(withReply reply: @escaping @Sendable (Data) -> Void) {
        ping.ping(withReply: reply)
    }

    public func status(withReply reply: @escaping @Sendable (Data) -> Void) {
        let manager = manager
        Task { Self.send(LLMReply.value(await manager.status()), to: reply) }
    }

    public func activate(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let request = try? ActivateRequest(jsonData: request) else {
            return Self.send(LLMReply<SwitchOutcome>.failure(.malformedSpec), to: reply)
        }
        runModelWork(priority: .userInitiated, reply: reply) { await $0.activate(request) }
    }

    public func generate(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let request = try? LLMRequest(jsonData: request) else {
            return Self.send(LLMReply<LLMResult>.failure(.malformedSpec), to: reply)
        }
        runModelWork(priority: request.role.isInteractive ? .userInitiated : .utility, reply: reply) {
            try await $0.generate(request, privateDiagnostics: true)
        }
    }

    /// `generate` that also sends the request's events to the sink the client exported on this connection
    /// (add-ask D4). The proxy is captured now, while `NSXPCConnection.current()` names the caller's connection.
    /// Sequences start at 1 per request. Every request holds the owner's words, so neither way of asking logs a token
    /// or event count: even those show length.
    public func generateStreaming(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let request = try? LLMRequest(jsonData: request) else {
            return Self.send(LLMReply<LLMResult>.failure(.malformedSpec), to: reply)
        }
        let sink = NSXPCConnection.current()?.remoteObjectProxy as? any HaloLLMStreamSinkXPC
        let sequence = OSAllocatedUnfairLock(initialState: 0)
        let events = sink.map { sink in
            { @Sendable (kind: LLMStreamEvent.Kind) in
                let next = sequence.withLock { value in
                    value += 1
                    return value
                }
                guard let data = try? LLMStreamEvent(requestID: request.id, sequence: next, kind: kind).jsonData()
                else { return }
                sink.deliver(data)
            }
        }
        runModelWork(priority: request.role.isInteractive ? .userInitiated : .utility, reply: reply) {
            try await $0.generate(request, privateDiagnostics: true, events: events)
        }
    }

    public func embed(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let request = try? EmbeddingRequest(jsonData: request) else {
            return Self.send(LLMReply<EmbeddingReply>.failure(.malformedSpec), to: reply)
        }
        runModelWork(priority: request.purpose == .query ? .userInitiated : .utility, reply: reply) {
            try await $0.embed(request)
        }
    }

    public func cancel(requestID: String) {
        guard let id = UUID(uuidString: requestID) else { return }
        let manager = manager
        Task { await manager.cancel(requestID: id) }
    }

    public func setDictationGuard(held: Bool, sequence: UInt64) {
        admission.yield(.guardUpdate(held: held, sequence: sequence))
    }

    public func quickCheck(_ spec: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let spec = try? ModelSpec(jsonData: spec) else {
            return Self.send(LLMReply<QuickCheckResult>.failure(.malformedSpec), to: reply)
        }
        runModelWork(priority: .utility, reply: reply) { try await $0.quickCheck(spec) }
    }

    public func speedCheck(_ spec: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let spec = try? ModelSpec(jsonData: spec) else {
            return Self.send(LLMReply<SpeedMeasurement>.failure(.malformedSpec), to: reply)
        }
        runModelWork(priority: .utility, reply: reply) { try await $0.speedCheck(spec) }
    }

    public func unload(withReply reply: @escaping @Sendable (Data) -> Void) {
        runModelWork(priority: .userInitiated, reply: reply) {
            await $0.unload()
            return LLMAck()
        }
    }

    /// At once, without a turn or the guard: it frees memory and starts no GPU work.
    public func textRemoved(count: Int, withReply reply: @escaping @Sendable (Data) -> Void) {
        let manager = manager
        Task(priority: .userInitiated) {
            await manager.textRemoved(count: count)
            Self.send(LLMReply.value(LLMAck()), to: reply)
        }
    }

    public func simulatePressure(level: String) {
        #if DEBUG
            guard let level = LLMPressure(rawValue: level) else { return }
            let manager = manager
            Task { await manager.handlePressure(level) }
        #else
            HaloLog.llm.notice("llm simulatePressure ignored")
        #endif
    }

    public func connectionEnded() {
        retired.withLock { $0 = true }
        admission.finish()
        let manager = manager
        Task { await manager.dropKept() }
    }

    private func runModelWork<Value: Codable & Sendable>(
        priority: TaskPriority, reply: @escaping @Sendable (Data) -> Void,
        _ body: @escaping @Sendable (ModelManager) async throws -> Value
    ) {
        let dispatch: @Sendable (Bool) -> Void = { [weak self] admitted in
            guard admitted else { return Self.send(LLMReply<Value>.failure(.cancelled), to: reply) }
            Task(priority: priority) { [weak self] in
                guard let self, isOpen else { return Self.send(LLMReply<Value>.failure(.cancelled), to: reply) }
                Self.send(await Self.reply { try await body(manager) }, to: reply)
                // It may have waited for its turn while the connection ended.
                if !isOpen { await manager.dropKept() }
            }
        }
        if case .terminated = admission.yield(.work(dispatch)) { dispatch(false) }
    }

    private static func reply<Value: Codable & Sendable>(
        _ body: () async throws -> Value
    ) async -> LLMReply<Value> {
        do {
            return .value(try await body())
        } catch let error as LLMServiceError {
            return .failure(error)
        } catch {
            return .failure(.loadFailed("service"))
        }
    }

    private static func send<Value: Codable & Sendable>(_ message: LLMReply<Value>, to reply: (Data) -> Void) {
        reply((try? message.jsonData()) ?? Data())
    }
}
