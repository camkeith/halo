import Foundation
import HaloCore
import os

/// The object `HaloLLM.xpc` exports (add-llm-service D3). Each call decodes its JSON, runs on the `ModelManager`
/// and replies an `LLMReply`; a request that does not decode replies `malformedSpec` and never crashes the service.
/// Guard messages go to the `GPUGate` in the order NSXPC delivers them; a connection's end releases the gate.
public final class LLMServiceResponder: NSObject, HaloLLMServiceXPC, ServiceConnectionObserver, Sendable {
    private let ping: PingResponder
    private let manager: ModelManager
    private let gate: GPUGate

    public init(ping: PingResponder, manager: ModelManager, gate: GPUGate) {
        self.ping = ping
        self.manager = manager
        self.gate = gate
    }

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
        let manager = manager
        Task(priority: .userInitiated) { Self.send(LLMReply.value(await manager.activate(request)), to: reply) }
    }

    public func generate(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let request = try? LLMRequest(jsonData: request) else {
            return Self.send(LLMReply<LLMResult>.failure(.malformedSpec), to: reply)
        }
        let manager = manager
        Task(priority: request.role.isInteractive ? .userInitiated : .utility) {
            Self.send(await Self.reply { try await manager.generate(request) }, to: reply)
        }
    }

    /// `generate` that also sends the request's events to the sink the client exported on this connection
    /// (add-ask D4). The proxy is captured now, while `NSXPCConnection.current()` names the caller's connection.
    /// Sequences start at 1 per request. Streaming agent requests are Ask; even event counts can expose length.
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
        let manager = manager
        Task(priority: request.role.isInteractive ? .userInitiated : .utility) {
            let privateDiagnostics = request.role == .agent
            let result = await Self.reply {
                try await manager.generate(request, privateDiagnostics: privateDiagnostics, events: events)
            }
            if !privateDiagnostics { HaloLog.llm.debug("llm stream events=\(sequence.withLock { $0 })") }
            Self.send(result, to: reply)
        }
    }

    public func cancel(requestID: String) {
        guard let id = UUID(uuidString: requestID) else { return }
        let manager = manager
        Task { await manager.cancel(requestID: id) }
    }

    public func setDictationGuard(held: Bool, sequence: UInt64) {
        // Tasks may start out of order; the gate ignores a message older than the last one it accepted.
        let gate = gate
        Task(priority: .userInitiated) { await gate.setGuard(held: held, sequence: sequence) }
    }

    public func quickCheck(_ spec: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let spec = try? ModelSpec(jsonData: spec) else {
            return Self.send(LLMReply<QuickCheckResult>.failure(.malformedSpec), to: reply)
        }
        let manager = manager
        Task(priority: .utility) { Self.send(await Self.reply { try await manager.quickCheck(spec) }, to: reply) }
    }

    public func speedCheck(_ spec: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let spec = try? ModelSpec(jsonData: spec) else {
            return Self.send(LLMReply<SpeedMeasurement>.failure(.malformedSpec), to: reply)
        }
        let manager = manager
        Task(priority: .utility) { Self.send(await Self.reply { try await manager.speedCheck(spec) }, to: reply) }
    }

    public func unload(withReply reply: @escaping @Sendable (Data) -> Void) {
        let manager = manager
        Task {
            await manager.unload()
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
        let gate = gate
        Task { await gate.connectionInvalidated() }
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
