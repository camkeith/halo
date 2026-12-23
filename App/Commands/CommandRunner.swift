import Foundation
import HaloCore
import HaloUI
import Observation

/// Runs one voice command on the main model: streams the reply, checks it, and holds what the panel shows
/// (add-voice-commands D4, D7, D8). Everything lives in memory and goes with `cancel()`. A log line has codes and
/// milliseconds only.
@MainActor @Observable final class CommandRunner {
    struct Dependencies {
        var service: any ModelRequestService
        var model: @MainActor () -> MeetingSummaryModel
        /// Runs the model's outstanding check, as a question in Ask does. False when there is no model to wait for.
        var prepareModel: @MainActor () async throws -> Bool = { true }
        var contextTokens: Int
        /// False when the main model does not write new text (`CommandJob.writesAvailable(modelID:)`).
        var writesAvailable: @MainActor () -> Bool = { true }
        /// Whether the model a write runs on writes new text, asked again once the model is ready: the main model can
        /// change while a write waits for it (round 9 N4).
        var writesOn: @MainActor (ModelSpec.ID) -> Bool = { _ in true }
        var now: @MainActor () -> Date = { Date() }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    }

    struct Result: Equatable {
        /// What Replace or Insert writes.
        var text: String
        var blocks: [CommandBlocks.Block]
        /// A change only: the marked differences, or both versions.
        var difference: CommandDiff.Presentation?
        var warnings: [CommandGuard.Warning]
    }

    enum Failure: String, Equatable {
        case noModel, modelCheckFailed, stillChecking, noMemory, tooMuchText, commandTooLong, unusable, modelStopped
        case writeNeedsLargerModel
    }

    enum State: Equatable {
        case idle
        /// Waiting or writing. `blocks` is what can be shown of the reply so far.
        case running(ModelRequest.Phase, blocks: [CommandBlocks.Block])
        case review(Result)
        /// The result followed an instruction in text pasted into the note: it can be copied, never inserted.
        case withheld(Result)
        case unchanged
        /// The person pressed Stop. Nil when nothing was written yet.
        case stopped(Result?)
        case failed(Failure)
    }

    private nonisolated static let maximumBytes = 65_536

    private(set) var state = State.idle
    private(set) var startedAt: Date?
    private(set) var job: CommandJob?
    /// A stopped text is being checked; it cannot be accepted before its warnings show.
    private(set) var isChecking = false

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private let request: ModelRequest
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Whose events count. An earlier run's late ones find another number and are dropped.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var envelope = CommandRewriteEnvelope(maximumBytes: maximumBytes, prefilled: true)
    /// The result goes to another app: Markdown marks become plain text before it is shown (`CommandPlainText`).
    @ObservationIgnored private var plainText = false

    init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        request = ModelRequest(
            .init(service: dependencies.service, model: dependencies.model, sleep: dependencies.sleep),
            initiator: .owner)
    }

    /// The text that Replace or Insert may use now. A change that was stopped half way is never one.
    var acceptableText: String? {
        switch state {
        case .review(let result): result.text
        case .stopped(let result?) where job?.kind == .write && !isChecking: result.text
        default: nil
        }
    }

    /// `plainText`: the result goes to another app, so the panel shows and accepts it as plain text.
    func run(_ job: CommandJob, plainText: Bool = false) {
        cancel()
        self.job = job
        self.plainText = plainText
        if let refusal = CommandJob.refusal(for: job, contextTokens: dependencies.contextTokens) {
            switch refusal {
            case .sourceTooLong: fail(.tooMuchText)
            case .instructionTooLong: fail(.commandTooLong)
            case .noInstruction: fail(.unusable)
            }
            return
        }
        if job.kind == .write, !dependencies.writesAvailable() {
            fail(.writeNeedsLargerModel)
            return
        }
        startedAt = dependencies.now()
        state = .running(.sending, blocks: [])
        let run = run
        task = Task { [weak self] in await self?.perform(job, run: run) }
    }

    /// Ends the writing and keeps what is there.
    func stop() {
        guard case .running = state, let job else { return }
        let written = CommandBlocks.shown(CommandPrompt.restore(envelope.preview ?? ""))
        let shown = plainText ? CommandPlainText.make(written, source: job.source) : written
        end()
        HaloLog.app.notice("command done outcome=stopped")
        guard !shown.isEmpty else {
            state = .stopped(nil)
            return
        }
        var result = Result(text: shown, blocks: CommandBlocks.split(shown, finished: true), warnings: [])
        state = .stopped(result)
        guard job.kind == .write else { return }
        isChecking = true
        let run = run
        task = Task { [weak self] in
            let outcome = await Self.checkStopped(job, shown)
            guard let self, self.run == run else { return }
            isChecking = false
            switch outcome {
            // A stop is no way around a withheld result: the same rule as the finished reply's.
            case .withheld: state = .withheld(result)
            case .review(_, let warnings):
                result.warnings = warnings
                state = .stopped(result)
            // It took too long to check, so nothing vouches for it.
            case .rejected, .unchanged: fail(.unusable)
            }
        }
    }

    /// Stops and drops the command, its source and its result.
    func cancel() {
        end()
        state = .idle
        job = nil
        startedAt = nil
    }

    /// Waits for the run or the check going on now (tests).
    func settle() async { await task?.value }

    private func end() {
        run += 1
        task?.cancel()
        task = nil
        isChecking = false
        envelope = CommandRewriteEnvelope(maximumBytes: Self.maximumBytes, prefilled: true)
    }

    private func fail(_ failure: Failure) {
        state = .failed(failure)
        HaloLog.app.notice("command failed reason=\(failure.rawValue, privacy: .public)")
    }

    private func perform(_ job: CommandJob, run: Int) async {
        // A run replaced before its task began neither shows a phase nor starts the model check.
        guard self.run == run else { return }
        do {
            if dependencies.model() == .preparing {
                state = .running(.waitingForModel, blocks: [])
                guard try await dependencies.prepareModel() else { throw ModelRequest.Failure.noModel }
            }
            try Task.checkCancellation()
            let writesOn = dependencies.writesOn
            var approve: (@MainActor (ModelSpec) -> Bool)?
            if job.kind == .write { approve = { writesOn($0.id) } }
            let reply = try await request.generate(
                CommandPrompt.request(for: job), approve: approve,
                onPhase: { [weak self] in self?.show($0, run: run) },
                onText: { [weak self] in self?.show($0, run: run) })
            let outcome = await Self.check(job, reply, plainText: plainText)
            guard self.run == run else { return }
            finish(outcome)
        } catch {
            guard self.run == run else { return }
            fail(Self.failure(error))
        }
    }

    enum Checked: Sendable, Equatable {
        case review(Result)
        case withheld(Result)
        case unchanged, unusable
    }

    /// Checks and compares off the main actor: a long note has many names to look up. It stays in the command's own
    /// task, so whatever ends the command ends the check (build note 102).
    @concurrent static func check(_ job: CommandJob, _ reply: LLMResult, plainText: Bool = false) async -> Checked {
        switch CommandGuard.check(
            job, reply: reply.text, finish: reply.finish, maximumBytes: maximumBytes, prefilled: true)
        {
        case .rejected: return .unusable
        case .withheld(var text):
            if plainText { text = CommandPlainText.make(text, source: job.source) }
            let blocks = CommandBlocks.split(text, finished: true)
            return .withheld(Result(text: text, blocks: blocks, difference: nil, warnings: []))
        case .unchanged: return .unchanged
        case .review(var text, let warnings):
            if plainText { text = CommandPlainText.make(text, source: job.source) }
            // A change that only took Markdown marks away changes nothing in the other app.
            if plainText, text == job.source { return .unchanged }
            return .review(
                Result(
                    text: text, blocks: CommandBlocks.split(text, finished: true),
                    difference: job.kind == .change
                        ? CommandDiff.make(original: job.source, proposed: text) : nil,
                    warnings: warnings))
        }
    }

    @concurrent static func checkStopped(_ job: CommandJob, _ text: String) async -> CommandGuard.Outcome {
        CommandGuard.checkStopped(job, text: text)
    }

    private func finish(_ outcome: Checked) {
        let elapsed = Int((dependencies.now().timeIntervalSince(startedAt ?? dependencies.now()) * 1_000).rounded())
        let code: String
        switch outcome {
        case .unusable:
            fail(.unusable)
            return
        case .withheld(let result):
            state = .withheld(result)
            code = "withheld"
        case .unchanged:
            state = .unchanged
            code = "unchanged"
        case .review(let result):
            state = .review(result)
            code = "review"
        }
        HaloLog.app.notice("command done outcome=\(code, privacy: .public) ms=\(elapsed, privacy: .public)")
    }

    private func show(_ phase: ModelRequest.Phase, run: Int) {
        guard self.run == run, case .running(_, let blocks) = state else { return }
        if phase == .sending {
            envelope = CommandRewriteEnvelope(maximumBytes: Self.maximumBytes, prefilled: true)
            state = .running(phase, blocks: [])
        } else {
            state = .running(phase, blocks: blocks)
        }
    }

    private func show(_ event: LLMStreamEvent.Kind, run: Int) {
        guard self.run == run, case .running(let phase, let shown) = state else { return }
        switch event {
        case .phase: return
        case .text(let text): envelope.append(text)
        case .replaceText(let text):
            envelope = CommandRewriteEnvelope(maximumBytes: Self.maximumBytes, prefilled: true)
            envelope.append(text)
        }
        let blocks = CommandBlocks.split(CommandPrompt.restore(envelope.preview ?? ""), finished: false)
        if blocks != shown { state = .running(phase, blocks: blocks) }
    }

    private static func failure(_ error: any Error) -> Failure {
        switch error {
        case ModelRequest.Failure.notApproved: .writeNeedsLargerModel
        case is ModelRequest.Failure: .noModel
        case is AskRunner.Model.StillChecking: .stillChecking
        case LLMServiceError.integrity, LLMServiceError.quickCheckFailed: .modelCheckFailed
        case let error as LLMServiceError where ModelRequest.isMemory(error): .noMemory
        default: .modelStopped
        }
    }
}
