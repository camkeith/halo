#if !HALO_APP_STORE
    import Darwin
    import Foundation
    import HaloCore
    import HaloModels
    import Synchronization

    /// One program on this Mac as a server (add-agent-tools D13, slice 7). It starts with the first message, speaks one
    /// JSON message per line, and stops with `close`. Offline ends what is on its way and keeps it from starting.
    nonisolated final class MCPProgram: MCPTransport {
        private struct State {
            /// Stays while the process may run, also after `close`, so that Quit still finds it.
            var child: MCPChild?
            var waiting: [Int: CheckedContinuation<Data, any Error>] = [:]
            var closed = false
            /// It has answered something, so it did start.
            var spoke = false
        }

        private let start: @Sendable (_ output: @escaping @Sendable (MCPChild.Event) -> Void) throws -> MCPChild
        private let egress: ModelEgressPolicy
        private let permit: ModelEgressPolicy.Permit
        private let startTime: Duration
        private let callTime: Duration
        private let state = Mutex(State())

        init(
            egress: ModelEgressPolicy, startTime: Duration = .seconds(MCPProgramPlan.startSeconds),
            callTime: Duration = .seconds(MCPProtocol.callSeconds),
            start: @escaping @Sendable (_ output: @escaping @Sendable (MCPChild.Event) -> Void) throws -> MCPChild
        ) {
            self.start = start
            self.egress = egress
            self.permit = egress.permit()
            self.startTime = startTime
            self.callTime = callTime
        }

        func exchange<Value: Sendable>(
            _ message: MCPOutgoing, headers: [String: String],
            read: @escaping @Sendable (MCPAnswer) async throws -> Value
        ) async throws -> Value {
            let written = Mutex(false)
            do {
                return try await egress.request(permit) {
                    let child = try self.running()
                    let send = {
                        written.withLock { $0 = true }
                        child.write(message.body)
                    }
                    guard let id = message.id else {
                        send()
                        return try await read(Self.answer(status: 202, Data()))
                    }
                    let time = message.method == .initialize ? self.startTime : self.callTime
                    return try await read(Self.answer(status: 200, self.line(answering: id, within: time, send: send)))
                }
            } catch {
                if written.withLock({ $0 }) { throw MCPFailure(error) }
                throw egress.isOffline ? .offline : error as? MCPFailure ?? .notReached
            }
        }

        var isOver: Bool { state.withLock { $0.closed } }

        func respond(_ body: Data, headers: [String: String]) async {
            state.withLock { $0.closed ? nil : $0.child }?.write(body)
        }

        func close(headers: [String: String]) async {
            let child = end(.cancelled)
            await child?.stop()
        }

        /// Quit: no time is left to be polite for long.
        func closeNow() { end(.cancelled)?.stopNow() }

        // MARK: Inside

        private static func answer(status: Int, _ line: Data) -> MCPAnswer {
            let (body, piece) = AsyncThrowingStream<Data, any Error>.makeStream()
            piece.yield(line)
            piece.finish()
            return MCPAnswer(status: status, headers: ["content-type": "application/json"], body: body)
        }

        private func running() throws -> MCPChild {
            try state.withLock { state in
                guard !state.closed else { throw MCPFailure.notStarted }
                if let child = state.child { return child }
                let child = try start { [weak self] in self?.take($0) }
                state.child = child
                return child
            }
        }

        /// The line that answers `id`. `send` runs once the wait for it has begun.
        private func line(answering id: Int, within time: Duration, send: () -> Void) async throws -> Data {
            let limit = Task { [weak self] in
                try await Task.sleep(for: time)
                self?.finish(id, .failure(MCPFailure.timedOut))
            }
            defer { limit.cancel() }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let refusal: (any Error)? = state.withLock { state in
                        if Task.isCancelled { return CancellationError() }
                        if state.closed { return MCPFailure.dropped }
                        state.waiting[id] = continuation
                        return nil
                    }
                    if let refusal { return continuation.resume(throwing: refusal) }
                    send()
                }
            } onCancel: {
                finish(id, .failure(CancellationError()))
            }
        }

        private func finish(_ id: Int, _ result: Result<Data, any Error>) {
            state.withLock { $0.waiting.removeValue(forKey: id) }?.resume(with: result)
        }

        /// Refuses everything from now on and ends every wait. Gives back the program, which may still run.
        @discardableResult private func end(_ failure: MCPFailure) -> MCPChild? {
            let (child, waiting) = state.withLock { state in
                defer {
                    state.waiting = [:]
                    state.closed = true
                }
                return (state.child, state.waiting.values)
            }
            for continuation in waiting { continuation.resume(throwing: failure) }
            return child
        }

        private func take(_ event: MCPChild.Event) {
            switch event {
            case .line(let line):
                state.withLock { $0.spoke = true }
                // Many programs also print words for people here. A line that is no message is dropped.
                guard let messages = try? MCPIncoming.read(line) else { return }
                for message in messages {
                    switch message {
                    case .result(let id, _), .failure(let id, _, _): finish(id, .success(line))
                    case .request(let id, let method):
                        state.withLock { $0.child }?.write(MCPIncoming.answer(id: id, method: method))
                    case .notification: break
                    }
                }
            case .tooLong:
                guard let child = end(.tooLarge) else { return }
                Task { await child.stop() }
            case .ended:
                end(state.withLock { $0.spoke } ? .dropped : .notStarted)
                state.withLock { $0.child = nil }
            }
        }
    }
#endif
