import Foundation
import HaloCore
import HaloData
import HaloPlatform
import Synchronization

/// The store operations dictation history uses (add-dictation-history D2, D3). `LocalStore` conforms; tests pass a
/// double.
protocol DictationHistoryStore: Sendable {
    func beginDictationJournal(
        id: UUID, createdAt: Date, language: String?, mode: String?, appName: String?, bundleID: String?,
        expiresAt: Date?, audioExpiresAt: Date?, timeZone: TimeZone) async throws
    func appendJournal(id: UUID, samples: [Float]) async throws
    func finishDictationJournal(id: UUID, text: DictationTextFields, discardAudio: Bool) async throws
    func markUntranscribed(id: UUID) async throws
    func historyDictation(id: String, verifyingRetryAudio: Bool) async throws -> DictationRecord?
    func historyPublication(id: String) async -> (@Sendable () async throws -> Bool)?
    func discardDictation(id: UUID) async throws
    func setDictationOutcome(id: UUID, _ outcome: DictationOutcomeCode, fieldGroupID: UUID?) async throws
}

extension LocalStore: DictationHistoryStore {}

/// What changed in the library's dictations, for the views that list them. Carries ids only, never text.
enum DictationHistoryChange: Sendable, Equatable {
    case changed(id: String)
    case removed(id: String)
    /// Delete All committed. Its exact removals already reached the in-memory consumers on the main actor.
    case deletedAll
    /// Many rows may have changed (a retention sweep): reload.
    case reloaded
    /// Launch recovery started transcribing this dictation; a `changed` for it follows when the pass ends.
    case transcribing(id: String)
    /// Launch recovery transcribed `count` dictations; `newestID` is the newest of them (D4).
    case recoveredNotice(count: Int, newestID: String)
    /// A finished dictation's words could not be written, so it is not in Dictations; `diskFull` when the store
    /// said the disk is full (QA RES-2).
    case notSaved(id: String, diskFull: Bool)
}

/// Keeps every dictation session in the encrypted library (add-dictation-history D3). The controller's sink closures
/// only enqueue (except `willCapture`, which stops playback before the microphone starts), so the hotkey and
/// insertion paths never wait for the store. One task applies the events in order. Without a store the events are
/// dropped and the dictation behaves as before (R3); a store failure is logged as a reason code and never reaches the
/// controller (R2). Nothing here logs text, its length, the app name or the bundle id (D12).
actor DictationHistory {
    /// The windows a journal begins with, read from the settings on the main actor when the session begins.
    struct Windows: Sendable, Equatable {
        var expiresAt: Date?
        var audioExpiresAt: Date?
        /// False under "Don't keep": the journal protects the audio while recording and is discarded at settle.
        var keep: Bool
        var untilTranscribed: Bool
    }

    private enum Event: Sendable {
        case began(DictationHistoryStart, Windows)
        case audio(UUID, [Float])
        case transcribed(UUID, DictationHistoryText)
        case settled(UUID, DictationOutcome, UUID?)
        case untranscribed(UUID)
        case discarded(UUID)
        case committedTranscript(UUID, TranscriptCheck)
        case publication(UUID, @Sendable () async throws -> Bool, UUID)
        case barrier(CheckedContinuation<Void, Never>)
    }

    private struct TranscriptCheck: Sendable {
        let requiringOutcome: Bool
        let reply: AsyncStream<Bool>.Continuation
    }

    private struct Session {
        var windows: Windows
        var appendFailed = false
        var transcriptChecks: [TranscriptCheck] = []
    }

    private let events: AsyncStream<Event>.Continuation
    private let settings: DictationHistorySettings
    /// Pauses the transcript player when a dictation is about to capture (add-transcript-player D8).
    private let pausePlayback: @MainActor @Sendable () -> Void
    /// Mirrors `store != nil` for `isKeeping` on the main actor.
    private let attached = Mutex(false)
    private var store: (any DictationHistoryStore)?
    private var attachment = UUID()
    private var sessions: [UUID: Session] = [:]
    private var subscribers: [UUID: AsyncStream<DictationHistoryChange>.Continuation] = [:]
    /// The newest session that began under "Don't keep", and the newest whose failed save was posted (`saveResult`).
    private var offSession: UUID?
    private var reportedSession: UUID?

    init(settings: DictationHistorySettings, pausePlayback: @escaping @MainActor @Sendable () -> Void) {
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .unbounded)
        events = continuation
        self.settings = settings
        self.pausePlayback = pausePlayback
        Task { [weak self] in
            for await event in stream { await self?.apply(event) }
        }
    }

    deinit {
        events.finish()
        for session in sessions.values {
            for check in session.transcriptChecks { check.reply.finish() }
        }
        for subscriber in subscribers.values { subscriber.finish() }
    }

    /// The controller's hand-off. Each closure returns at once.
    nonisolated var sink: DictationHistorySink {
        let events = events
        let settings = settings
        let pausePlayback = pausePlayback
        return DictationHistorySink(
            willCapture: { pausePlayback() },
            began: { start in events.yield(.began(start, Self.windows(settings, start: start.startedAt))) },
            audio: { id, samples in events.yield(.audio(id, samples)) },
            transcribed: { id, text in events.yield(.transcribed(id, text)) },
            settledWithFieldGroup: { id, outcome, group in events.yield(.settled(id, outcome, group)) },
            untranscribed: { id in events.yield(.untranscribed(id)) },
            discarded: { id in events.yield(.discarded(id)) })
    }

    /// Whether a dictation that begins now is kept: history is on and the library is open (D13).
    @MainActor var isKeeping: Bool {
        settings.keep != .off && attached.withLock { $0 }
    }

    /// The open library, or nil when it is closed or locked. Sessions that began without a store stay dropped.
    func attach(_ store: (any DictationHistoryStore)?) {
        for id in Array(sessions.keys) {
            for check in sessions[id]?.transcriptChecks ?? [] { check.reply.finish() }
            sessions[id]?.transcriptChecks.removeAll()
        }
        self.store = store
        attachment = UUID()
        attached.withLock { $0 = store != nil }
    }

    /// Waits until every event enqueued before the call has been applied.
    nonisolated func flush() async {
        await withCheckedContinuation { events.yield(.barrier($0)) }
    }

    /// Check the exact retained transcript after the terminal events already in the queue.
    nonisolated func hasCommittedTranscript(session: UUID) async -> Bool {
        guard !Task.isCancelled else { return false }
        for await committed in requestCommittedTranscript(session: session) {
            return committed && !Task.isCancelled
        }
        return false
    }

    /// What became of a dictation's words. `failed` is never the person's choice; `reported` when `notSaved` already
    /// said so.
    enum SaveResult: Equatable, Sendable {
        case saved, off
        case failed(reported: Bool)
    }

    /// The store edition's paste asks this after it settled (add-macos-testflight D3).
    func saveResult(session: UUID) async -> SaveResult {
        if await hasCommittedTranscript(session: session) { return .saved }
        return offSession == session ? .off : .failed(reported: reportedSession == session)
    }

    /// Call before settlement to require proof of that event's exact stored outcome.
    nonisolated func requestCommittedTranscript(session: UUID, requiringOutcome: Bool = false) -> AsyncStream<Bool> {
        let (responses, reply) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(1))
        events.yield(.committedTranscript(session, TranscriptCheck(requiringOutcome: requiringOutcome, reply: reply)))
        return responses
    }

    /// Only the exact failed session's committed, readable audio earns a Retry notice.
    func hasRetryAudio(session: UUID) async -> Bool {
        guard await isKeeping, !Task.isCancelled else { return false }
        // The controller enqueues the terminal journal event before it publishes the settled signal.
        await flush()
        guard !Task.isCancelled, let store else { return false }
        return (try? await store.historyDictation(id: Self.key(session), verifyingRetryAudio: true)) != nil
    }

    /// The changes from now on, in order, until the stream is dropped.
    func changes() -> AsyncStream<DictationHistoryChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: DictationHistoryChange.self)
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    /// Tells every subscriber about a change made outside the sink (retention, recovery, the Dictations actions).
    func post(_ change: DictationHistoryChange) {
        for subscriber in subscribers.values { subscriber.yield(change) }
    }

    /// The journal windows for a session beginning at `start`.
    @MainActor static func windows(_ settings: DictationHistorySettings, start: Date) -> Windows {
        Windows(
            expiresAt: settings.keep.seconds.map { start.addingTimeInterval($0) },
            audioExpiresAt: settings.effectiveAudioSeconds.map { start.addingTimeInterval($0) },
            keep: settings.keep != .off, untilTranscribed: settings.audio == .untilTranscribed)
    }

    /// The stored outcome for how a transcribed session ended (D1). `discarded` never follows `transcribed`; it is
    /// stored as cancelled if it ever does. A secure-field outcome maps to `held` here but is never stored: `settle`
    /// discards that session instead (fix-secure-field-history D3).
    static func outcomeCode(_ outcome: DictationOutcome) -> DictationOutcomeCode {
        switch outcome {
        case .inserted(.verified): .inserted
        case .inserted(.unverified): .insertedUnverified
        case .failed(.copiedInstead): .copied
        case .failed(.notInserted): .held
        case .failed: .failed
        case .cancelled, .discarded, .command: .cancelled
        }
    }

    /// `diskFull` for a full disk (the store's `diskFull` or SQLite's `SQLITE_FULL`), else a store error's case name,
    /// or `other`; never text.
    static func reason(_ error: any Error) -> String {
        if StoreError.isDiskFull(error) { return "diskFull" }
        if let error = error as? StoreError { return String(describing: error) }
        return "other"
    }

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
    }

    private func apply(_ event: Event) async {
        switch event {
        case .barrier(let continuation):
            continuation.resume()
        case .committedTranscript(let id, let check):
            if let session = sessions[id] {
                if session.windows.keep {
                    sessions[id]?.transcriptChecks.append(check)
                } else {
                    check.reply.finish()
                }
            } else {
                await confirmTranscript(id, for: [check], attachment: attachment)
            }
        case .publication(let id, let job, let current):
            publish(id, job: job, attachment: current)
        case .began(let start, let windows):
            await begin(start, windows: windows)
        case .audio(let id, let samples):
            await append(id, samples: samples)
        case .transcribed(let id, let text):
            await finish(id, text: text)
        case .settled(let id, let outcome, let group):
            await settle(id, outcome: outcome, fieldGroupID: group)
        case .untranscribed(let id):
            // Don't keep still allows a failed transcription its 24-hour recovery window.
            guard let session = sessions.removeValue(forKey: id) else { return }
            for check in session.transcriptChecks { check.reply.finish() }
            guard let store else { return }
            let current = attachment
            let job = await store.historyPublication(id: Self.key(id))
            if await run("history journal failed", { try await store.markUntranscribed(id: id) }) {
                publish(id, job: job, attachment: current)
            }
        case .discarded(let id):
            await discard(id, reason: "ended")
        }
    }

    private func begin(_ start: DictationHistoryStart, windows: Windows) async {
        if !windows.keep { offSession = start.id }
        guard let store else {
            HaloLog.app.notice("history unavailable reason=notOpen")
            return
        }
        do {
            try await store.beginDictationJournal(
                id: start.id, createdAt: start.startedAt, language: start.language.rawValue,
                mode: start.mode.rawValue, appName: start.appName, bundleID: start.bundleID,
                expiresAt: windows.expiresAt, audioExpiresAt: windows.audioExpiresAt, timeZone: TimeZone.current)
            sessions[start.id] = Session(windows: windows)
        } catch {
            HaloLog.app.notice("history unavailable reason=\(Self.reason(error), privacy: .public)")
        }
    }

    /// After the first failed append the session takes no more audio; its text is still kept.
    private func append(_ id: UUID, samples: [Float]) async {
        guard var session = sessions[id], !session.appendFailed, let store else { return }
        do {
            try await store.appendJournal(id: id, samples: samples)
        } catch {
            session.appendFailed = true
            sessions[id] = session
            HaloLog.app.notice("history journal failed reason=\(Self.reason(error), privacy: .public)")
        }
    }

    /// Stores the words. Under "Don't keep" nothing is written: the journal is discarded when the session settles.
    /// The list hears of the dictation once, when it settles.
    private func finish(_ id: UUID, text: DictationHistoryText) async {
        guard let session = sessions[id], session.windows.keep, let store else { return }
        let transcript = text.transcript
        // The raw text is the snapped text with its snippets expanded; the log says what personalization changed
        // (add-personalization D10, D23). The word count is of the service's words, what Halo heard, counted here on
        // the history actor after insertion (add-speech-timing D5).
        let fields = DictationTextFields(
            rawText: text.rawText ?? transcript.text, cleanedText: text.cleanedText ?? transcript.text,
            cleanupModel: text.cleanupModel, cleanupMilliseconds: text.cleanupMilliseconds,
            engine: transcript.engine.rawValue, language: transcript.language.rawValue,
            audioMilliseconds: transcript.audioMilliseconds, decodeMilliseconds: transcript.decodeMilliseconds,
            replacements: Self.stored(text.replacements), speechMilliseconds: transcript.speechMilliseconds,
            wordCount: SpeakingWords.count(transcript.text, language: transcript.language))
        do {
            try await store.finishDictationJournal(id: id, text: fields, discardAudio: session.windows.untilTranscribed)
        } catch {
            HaloLog.app.notice("history journal failed reason=\(Self.reason(error), privacy: .public)")
            // The bar may already have said "Saved to Dictations"; say that it was not (QA RES-2).
            reportedSession = id
            post(.notSaved(id: Self.key(id), diskFull: StoreError.isDiskFull(error)))
            return
        }
    }

    /// Independent journal commits satisfy the History barrier immediately. The subscriber
    /// change follows primary publication without keeping the next dictation behind Vault.
    private func publish(_ id: UUID, job: (@Sendable () async throws -> Bool)?, attachment current: UUID) {
        let key = Self.key(id)
        guard let job else {
            if attachment == current { post(.changed(id: key)) }
            return
        }
        Task {
            do {
                if try await job(), attachment == current { post(.changed(id: key)) }
            } catch {
                HaloLog.app.notice("history journal failed reason=\(Self.reason(error), privacy: .public)")
            }
        }
    }

    private func confirmTranscript(
        _ id: UUID, for checks: [TranscriptCheck], attachment current: UUID, settledOutcome: DictationOutcomeCode? = nil
    ) async {
        guard !checks.isEmpty else { return }
        let source = attachment == current ? store : nil
        let record = try? await source?.historyDictation(id: Self.key(id), verifyingRetryAudio: false)
        let committed = attachment == current && record?.state == .done
        let outcomeCommitted = settledOutcome.map { record?.outcome == $0 } ?? false
        for check in checks {
            check.reply.yield(committed && (!check.requiringOutcome || outcomeCommitted))
            check.reply.finish()
        }
    }

    private func settle(_ id: UUID, outcome: DictationOutcome, fieldGroupID: UUID?) async {
        guard let session = sessions[id] else { return }
        guard session.windows.keep else {
            await discard(id, reason: "notKept")
            return
        }
        // A password-field target keeps nothing, even if a caller sent its words first (fix-secure-field-history D3).
        if case .failed(.notInserted(.secureField, _)) = outcome {
            await discard(id, reason: "secureField")
            return
        }
        sessions[id] = nil
        guard let store else {
            for check in session.transcriptChecks { check.reply.finish() }
            return
        }
        let code = Self.outcomeCode(outcome)
        let current = attachment
        let job = await store.historyPublication(id: Self.key(id))
        let outcomeWritten = await run(
            "history journal failed", { try await store.setDictationOutcome(id: id, code, fieldGroupID: fieldGroupID) })
        await confirmTranscript(
            id, for: session.transcriptChecks, attachment: current, settledOutcome: outcomeWritten ? code : nil)
        if let job {
            // A confirmation already requested for this session should read the committed
            // journal before the background claim competes for it.
            events.yield(.publication(id, job, current))
        } else {
            publish(id, job: nil, attachment: current)
        }
    }

    private func discard(_ id: UUID, reason: String) async {
        guard let session = sessions.removeValue(forKey: id) else { return }
        for check in session.transcriptChecks { check.reply.finish() }
        guard let store else { return }
        if await run("history journal failed", { try await store.discardDictation(id: id) }) {
            HaloLog.app.notice("history discard reason=\(reason, privacy: .public)")
            post(.removed(id: Self.key(id)))
        }
    }

    /// Runs one store call; a failure is logged as `<line> reason=<code>` and reported as false.
    private func run(_ line: String, _ operation: () async throws -> Void) async -> Bool {
        do {
            try await operation()
            return true
        } catch {
            HaloLog.app.notice("\(line, privacy: .public) reason=\(Self.reason(error), privacy: .public)")
            return false
        }
    }

    /// The store's id for a session: its lowercased UUID.
    static func key(_ id: UUID) -> String { id.uuidString.lowercased() }

    /// The replacement log as the library stores it (add-personalization D10).
    static func stored(_ replacements: [LoggedReplacement]) -> [StoredReplacement] {
        replacements.map {
            StoredReplacement(
                original: $0.original, replacement: $0.replacement, occurrence: $0.occurrence, kind: $0.kind,
                source: $0.source, note: $0.note)
        }
    }
}
