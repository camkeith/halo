import Foundation
import HaloCore
import HaloData
import HaloPlatform
import Observation

/// The store calls summaries make (add-meeting-notes). `LocalStore` conforms; tests open a temporary one.
nonisolated protocol MeetingSummaryStore: Sendable {
    func meetingSummaryInput(id: String) async throws -> MeetingSummaryInput?
    func saveMeetingSummary(_ draft: MeetingSummaryDraft, for input: MeetingSummaryInput, at time: Date) async throws
        -> String?
    func meetingSummary(meetingID: String) async throws -> MeetingSummaryRecord?
    func meetingsWithoutSummary(since date: Date) async throws -> [String]
}

extension LocalStore: MeetingSummaryStore {}

/// The language model service as summaries use it: the public contract only. `LLMServiceClient` conforms.
nonisolated protocol MeetingSummaryService: Sendable {
    func activate(_ activation: ActivateRequest) async throws -> SwitchOutcome
    func generateStreaming(
        _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
    ) async throws -> LLMResult
}

extension LLMServiceClient: MeetingSummaryService {}

/// Whether this Mac can write a summary now.
enum MeetingSummaryModel: Equatable {
    case ready(ModelSpec)
    /// Downloading, or being checked after its download.
    case preparing
    case missing
    /// The main model, or the one on its way, has not passed the test for summaries (D35).
    case unsuitable(ModelSpec)

    var mayWrite: Bool {
        switch self {
        case .ready, .preparing: true
        case .missing, .unsuitable: false
        }
    }

    var isUnsuitable: Bool { if case .unsuitable = self { true } else { false } }
}

/// Writes summaries of finished meetings, one at a time, behind everything the person is doing: dictation holds the
/// service's GPU gate, interactive work goes first there, and no summary starts while a meeting records. Progress and
/// failures live in memory; a summary is stored only when every line was checked.
@MainActor @Observable final class MeetingSummarizer {
    enum Activity: Equatable {
        /// Behind another summary or a meeting that is recording.
        case queued
        case waitingForModel
        case loading
        case waitingForMemory
        case pausedForDictation
        case writing(part: Int, parts: Int)
    }

    enum Failure: String, Equatable {
        /// Halo ended while it wrote, in an earlier launch.
        case interrupted
        case noModel
        case tooShort
        case unreadable
        case unsupported
        case modelFailed
        case storage
    }

    struct Dependencies {
        var store: any MeetingSummaryStore
        var service: any MeetingSummaryService
        var model: @MainActor () -> MeetingSummaryModel
        /// A meeting is recording or paused.
        var isRecording: @MainActor () -> Bool
        var settings: MeetingSettings
        var now: @MainActor () -> Date = { Date() }
        var calendar = Calendar.current
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    }

    private struct Job {
        let id: String
        let template: MeetingSummaryTemplate
        /// Nil for a summary Halo started by itself.
        let completed: (@MainActor (_ changeSet: String?) -> Void)?
    }

    /// Launch looks this far back for a summary that a quit interrupted.
    private static let recoveryWindow: TimeInterval = 86_400
    private static let memoryPoll = Duration.seconds(5)
    /// After a load that ran out of memory: the service may have read gigabytes for it, and Ask gets its turn.
    private static let loadPause = Duration.seconds(30)
    /// A generation the service lost (it quit, or memory ran critically low) is asked for again this often.
    private static let restarts = 2

    private(set) var activities: [String: Activity] = [:]
    private(set) var failures: [String: Failure] = [:]

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var current: (id: String, task: Task<Void, Never>)?
    /// The last load found too little memory. A request that has to load holds up Ask while the service waits 30 s for
    /// memory, so until one succeeds the service is asked to load first: it says "queued" at once.
    @ObservationIgnored private var isShortOfMemory = false

    init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        for id in dependencies.settings.unfinishedSummaries { failures[id] = .interrupted }
    }

    var availability: MeetingSummaryModel { dependencies.model() }
    var defaultTemplate: MeetingSummaryTemplate { dependencies.settings.summaryTemplate }

    // MARK: Starting and stopping

    /// A final transcript was written. A summary the person edited is never replaced without being asked.
    func transcriptWritten(_ id: String) async {
        guard dependencies.settings.summarizeAutomatically, availability.mayWrite else { return }
        let previous = try? await dependencies.store.meetingSummary(meetingID: id)
        guard previous?.isTouched != true else { return }
        enqueue(
            Job(
                id: id, template: previous.flatMap { .init(rawValue: $0.template) } ?? defaultTemplate,
                completed: nil))
    }

    /// An ordinary quit: the summary being written is not at fault, so launch may start it again.
    func applicationWillTerminate() {
        if let id = current?.id { finished(id) }
    }

    /// Writes the summaries that a quit interrupted, or that had no language model for them yet, once there is one.
    func recover() async {
        for await model in Observations({ [model = dependencies.model] in model() }) where model.mayWrite { break }
        guard dependencies.settings.summarizeAutomatically, !Task.isCancelled else { return }
        let since = dependencies.now().addingTimeInterval(-Self.recoveryWindow)
        for id in (try? await dependencies.store.meetingsWithoutSummary(since: since)) ?? [] {
            enqueue(Job(id: id, template: defaultTemplate, completed: nil))
        }
    }

    /// The person asked. `completed` gets the change set that Undo reverts.
    func summarize(
        _ id: String, template: MeetingSummaryTemplate, completed: @escaping @MainActor (String?) -> Void = { _ in }
    ) {
        guard availability.mayWrite else {
            // The page says why a model may not write summaries; that is no failure.
            if availability == .missing { failures[id] = .noModel }
            return
        }
        cancel(id)
        dependencies.settings.cancelledSummaries.removeAll { $0 == id }
        enqueue(Job(id: id, template: template, completed: completed))
    }

    /// The person pressed Cancel: Halo does not start this summary again by itself, also not after a relaunch.
    func cancelForGood(_ id: String) {
        cancel(id)
        guard !dependencies.settings.cancelledSummaries.contains(id) else { return }
        dependencies.settings.cancelledSummaries.append(id)
    }

    /// Cancel, a redaction, or the meeting moved to Trash.
    func cancel(_ id: String) {
        queue.removeAll { $0.id == id }
        if current?.id == id {
            current?.task.cancel()
            current = nil
            finished(id)
        }
        activities[id] = nil
        failures[id] = dependencies.settings.unfinishedSummaries.contains(id) ? .interrupted : nil
        startNext()
    }

    /// Waits for everything queued now (tests).
    func settle() async {
        while let task = current?.task { await task.value }
    }

    private func finished(_ id: String) { dependencies.settings.unfinishedSummaries.removeAll { $0 == id } }

    private func enqueue(_ job: Job) {
        guard activities[job.id] == nil else { return }
        // A transcript that ended Halo once would end it at every launch, and a cancelled summary is not wanted: only
        // the person starts these again.
        let settings = dependencies.settings
        guard job.completed != nil || !(settings.unfinishedSummaries + settings.cancelledSummaries).contains(job.id)
        else { return }
        failures[job.id] = nil
        activities[job.id] = .queued
        queue.append(job)
        startNext()
    }

    private func startNext() {
        guard current == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        if !dependencies.settings.unfinishedSummaries.contains(job.id) {
            dependencies.settings.unfinishedSummaries.append(job.id)
        }
        current = (
            job.id,
            Task { [weak self] in
                await self?.run(job)
                guard !Task.isCancelled, let self else { return }
                self.finished(job.id)
                self.activities[job.id] = nil
                self.current = nil
                self.startNext()
            }
        )
    }

    // MARK: One summary

    private func run(_ job: Job) async {
        let started = ContinuousClock.now
        do {
            let (changeSet, lines, dropped) = try await write(job, started: started, mayRepeat: true)
            try Task.checkCancellation()
            let ms = Self.milliseconds(since: started)
            HaloLog.app.notice(
                "meeting summary ms=\(ms, privacy: .public) lines=\(lines, privacy: .public) dropped=\(dropped, privacy: .public)"
            )
            job.completed?(changeSet)
        } catch SummaryError.unsuitableModel {
            // The main model changed while the summary waited. The page says why.
            HaloLog.app.notice("meeting summary skipped code=unsuitableModel")
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            let failure = Self.failure(error)
            failures[job.id] = failure
            HaloLog.app.notice("meeting summary failed code=\(failure.rawValue, privacy: .public)")
        }
    }

    private func write(
        _ job: Job, started: ContinuousClock.Instant, mayRepeat: Bool
    ) async throws -> (changeSet: String?, lines: Int, dropped: Int) {
        // A meeting in Trash, or one whose transcript is being written again, has nothing to summarize. What Always-on
        // heard never gets a summary, whichever way it came here (add-always-on D7, D8).
        guard let input = try await dependencies.store.meetingSummaryInput(id: job.id), input.record.origin == .meeting
        else { throw CancellationError() }
        let turns = input.segments.map {
            MeetingSummaryTurn(id: $0.id, track: $0.track, startMs: $0.startMs, endMs: $0.endMs, text: $0.text)
        }
        guard !MeetingSummaryWriter.isTooShort(turns) else { throw MeetingSummaryFailure.tooShort }
        // Once the call audio has speakers, its renamed label could stand for just one of them, and the transcript
        // reads "Others" for the call's unnamed lines. Slice 3 gives the model each speaker's name.
        let separated = input.segments.contains { $0.track == .others && $0.speakerID != nil }
        let source = MeetingSummaryWriter.Source(
            turns: turns, title: input.record.title, othersName: separated ? nil : input.record.speakerOthers,
            startedAt: input.record.startedAt ?? input.record.createdAt, language: input.record.language,
            calendar: dependencies.calendar)
        let used = UsedModel()
        let writer = MeetingSummaryWriter(
            progress: { [weak self] part, parts in
                await self?.show(.writing(part: part, parts: parts), of: job.id)
            },
            generate: { [weak self] messages, maxTokens in
                guard let self else { throw CancellationError() }
                let result = try await self.generate(messages, maxTokens: maxTokens, for: job.id)
                await used.set(result.stats.modelID)
                return result
            })
        let output = try await writer.write(source, template: job.template)
        try Task.checkCancellation()
        let draft = MeetingSummaryDraft(
            template: job.template.rawValue, modelID: used.id, milliseconds: Self.milliseconds(since: started),
            droppedLines: output.droppedLines, lines: output.lines)
        do {
            let set = try await dependencies.store.saveMeetingSummary(draft, for: input, at: dependencies.now())
            return (set, output.lines.count, output.droppedLines)
        } catch StoreError.conflict where mayRepeat {
            // The transcript changed under it (a redo or a redaction): nothing was stored, so read it again.
            return try await write(job, started: started, mayRepeat: false)
        }
    }

    @MainActor private final class UsedModel {
        private(set) var id = ""
        func set(_ id: String) { self.id = id }
    }

    /// One request, sent when no meeting records and the main model is selected in the service.
    private func generate(_ messages: [LLMMessage], maxTokens: Int, for id: String) async throws -> LLMResult {
        let writing = activities[id]
        var attempt = 0
        func lost() async throws {
            attempt += 1
            guard attempt <= Self.restarts else { throw LLMServiceError.cancelled }
            show(.waitingForMemory, of: id)
            try await dependencies.sleep(Self.memoryPoll)
        }
        while true {
            try await waitForRecording(id)
            let spec = try await readyModel(id)
            let pause: Duration?
            do { pause = try await select(spec) } catch LLMServiceError.cancelled {
                // Critical memory pressure ends a load and the service with it.
                try Task.checkCancellation()
                try await lost()
                continue
            }
            if let pause {
                show(.waitingForMemory, of: id)
                try await dependencies.sleep(pause)
                continue
            }
            show(writing ?? .loading, of: id)
            var request = LLMRequest(role: .notes, messages: messages, maxTokens: maxTokens)
            request.expectedModelID = spec.id
            let (events, continuation) = AsyncStream.makeStream(of: LLMPhase.self)
            let phases = Task { [weak self] in
                for await phase in events { self?.show(phase, writing: writing, of: id) }
            }
            defer {
                continuation.finish()
                phases.cancel()
            }
            let result: LLMResult
            do {
                result = try await dependencies.service.generateStreaming(request) { event in
                    if case .phase(let phase) = event.kind { continuation.yield(phase) }
                }
            } catch let error as LLMServiceError where Self.isMemory(error) {
                // Waiting is no failure, so it never uses up the restarts.
                isShortOfMemory = true
                phases.cancel()
                show(.waitingForMemory, of: id)
                try await dependencies.sleep(Self.loadPause)
                continue
            }
            try Task.checkCancellation()
            guard result.finish == .cancelled else {
                isShortOfMemory = false
                return result
            }
            try await lost()
        }
    }

    private func waitForRecording(_ id: String) async throws {
        guard dependencies.isRecording() else { return }
        show(.queued, of: id)
        for await waits in Observations({ [isRecording = dependencies.isRecording, model = dependencies.model] in
            isRecording() && !model().isUnsuitable
        }) where !waits { break }
        try Task.checkCancellation()
    }

    private func readyModel(_ id: String) async throws -> ModelSpec {
        if case .ready(let spec) = availability { return spec }
        show(.waitingForModel, of: id)
        for await model in Observations({ [model = dependencies.model] in model() }) {
            switch model {
            case .ready(let spec): return spec
            case .missing: throw SummaryError.noModel
            case .unsuitable: throw SummaryError.unsuitableModel
            case .preparing: continue
            }
        }
        throw CancellationError()
    }

    /// The service forgets its selection when it exits, so every request names the main model first. An idle service
    /// only records it; the generation loads it. Returns how long to wait when there is too little memory.
    private func select(_ spec: ModelSpec) async throws -> Duration? {
        try Task.checkCancellation()
        let outcome = try await dependencies.service.activate(
            ActivateRequest(spec: spec, initiator: .background, loadNow: isShortOfMemory))
        try Task.checkCancellation()
        switch outcome {
        case .ready, .selected: return nil
        case .queued: return Self.memoryPoll
        case .refused(let error) where Self.isMemory(error): return Self.loadPause
        case .refused(let error): throw error
        }
    }

    private static func isMemory(_ error: LLMServiceError) -> Bool {
        switch error {
        case .notEnoughMemory, .loadFailed("memory"): true
        default: false
        }
    }

    private func show(_ phase: LLMPhase, writing: Activity?, of id: String) {
        switch phase {
        case .loading: show(.loading, of: id)
        case .waitingForMemory: show(.waitingForMemory, of: id)
        case .pausedForDictation: show(.pausedForDictation, of: id)
        case .waitingForTurn: show(.queued, of: id)
        case .prefill, .writing: show(writing ?? .loading, of: id)
        }
    }

    private func show(_ activity: Activity, of id: String) {
        guard activities[id] != nil, activities[id] != activity else { return }
        activities[id] = activity
    }

    private enum SummaryError: Error { case noModel, unsuitableModel }

    private static func failure(_ error: any Error) -> Failure {
        switch error {
        case SummaryError.noModel: .noModel
        case MeetingSummaryFailure.tooShort: .tooShort
        case MeetingSummaryFailure.unreadableReply: .unreadable
        case MeetingSummaryFailure.nothingSupported: .unsupported
        case is StoreError: .storage
        default: .modelFailed
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now).components
        return Int(elapsed.seconds) * 1_000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
    }
}
