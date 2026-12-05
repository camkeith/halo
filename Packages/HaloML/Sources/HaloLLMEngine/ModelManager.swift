/// Priority class for work on the one resident LLM (synthesis D9, D10). Halo loads one model per tier, not
/// multiple copies; concurrent Ask, summary and rewrite requests share that model through this queue.
public enum LLMRequestKind: Sendable {
    /// Command Mode, Ask turns and other owner-waiting work.
    case interactive
    /// Summaries, embeddings, layer D and other background prefill.
    case background
}

/// Admission and scheduling for `HaloLLM.xpc` (add-llm-service). One job runs at a time on the GPU path; queued
/// interactive work runs before queued background work, in arrival order within a class. Loading a second model
/// instance is not supported: swap under admission control instead.
public actor ModelManager {
    private var running = false
    private var waiting: [(kind: LLMRequestKind, resume: CheckedContinuation<Void, Never>)] = []

    public init() {}

    /// Runs `job` after any in-flight work and after higher-priority queued jobs.
    public func submit<T: Sendable>(
        _ kind: LLMRequestKind, _ job: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        if running {
            await withCheckedContinuation { waiting.append((kind, $0)) }
        } else {
            running = true
        }
        defer { ended() }
        return try await job()
    }

    private func ended() {
        guard !waiting.isEmpty else {
            running = false
            return
        }
        let index = waiting.firstIndex { $0.kind == .interactive } ?? 0
        waiting.remove(at: index).resume.resume()
    }
}
