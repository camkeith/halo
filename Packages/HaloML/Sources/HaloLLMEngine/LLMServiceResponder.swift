import Foundation
import HaloCore

/// The object `HaloLLM.xpc` exports (add-llm-service D3). Each call decodes its JSON, runs on the `ModelManager`
/// and replies an `LLMReply`; a request that does not decode replies `malformedSpec` and never crashes the service.
/// Each connection gets its own responder. Guard updates and teardown reach the shared `GPUGate` in wire order.
public final class LLMServiceResponder: NSObject, HaloLLMServiceXPC, ServiceConnectionObserver, Sendable {
    private let ping: PingResponder
    private let manager: ModelManager
    private let guardUpdates: AsyncStream<(held: Bool, sequence: UInt64)>.Continuation

    public convenience init(ping: PingResponder, manager: ModelManager, gate: GPUGate) {
        self.init(ping: ping, manager: manager, gate: gate, onGuardCleanup: {})
    }

    init(
        ping: PingResponder, manager: ModelManager, gate: GPUGate,
        onGuardCleanup: @escaping @Sendable () -> Void
    ) {
        self.ping = ping
        self.manager = manager
        let (updates, continuation) = AsyncStream<(held: Bool, sequence: UInt64)>.makeStream()
        guardUpdates = continuation
        let session = UUID()
        Task(priority: .userInitiated) {
            for await (held, sequence) in updates {
                await gate.setGuard(held: held, sequence: sequence, session: session)
            }
            await gate.connectionInvalidated(session: session)
            onGuardCleanup()
        }
    }

    deinit { guardUpdates.finish() }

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

    public func cancel(requestID: String) {
        guard let id = UUID(uuidString: requestID) else { return }
        let manager = manager
        Task { await manager.cancel(requestID: id) }
    }

    public func setDictationGuard(held: Bool, sequence: UInt64) {
        guardUpdates.yield((held, sequence))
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
        guardUpdates.finish()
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
