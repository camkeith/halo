import Foundation
import HaloCore
import os

/// The object `HaloSpeech.xpc` exports (add-speech-service D2). NSXPC delivers one connection's messages in order,
/// one at a time, so session bookkeeping happens synchronously in each callback under a lock and only model work is
/// asynchronous: appends reach the session in the order sent, and a finish sees every append sent before it.
/// Dictation and always-on may be open together on one Parakeet runner; each `SpeechSessionKind` holds at most
/// one session, except the meeting kinds, which hold one per track, so a meeting never cancels or replaces a dictation
/// or history session (add-meeting-capture D7). Their model calls, including sliding appends, go through
/// `AneScheduler`. Meeting sessions take their calls through one ordered operation stream each.
public final class SpeechServiceResponder: NSObject, HaloSpeechServiceXPC, Sendable {
    private typealias Opened = Result<(SpeechEngineID, any TranscriptionSession), SpeechServiceError>

    private struct OpenSession: Sendable {
        let id: String
        let kind: SpeechSessionKind
        let language: DictationLanguage
        let audio: AsyncStream<[Float]>.Continuation
        /// Opens the engine's session, feeds it every chunk in order, and returns it once the stream ends.
        let consumer: Task<Opened, Never>
        /// Set when `finishSession` arrives, so the appends it drains start no re-warm (D7).
        let finishing: OSAllocatedUnfairLock<Bool>
        /// The session's boost session, started by `setVocabulary` (add-personalization D6).
        let boost: PendingBoost
        /// A history session that asked for word times (add-transcript-player D4).
        let wordTimes: Bool
        /// Set by `cancelSession` while a timing pass finishes; the pass stops before its next window.
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        var invalid = false
        var samples = 0

        /// Cancels the engine's session once the consumer has handed it over.
        func cancel() {
            audio.finish()
            Task(priority: .userInitiated) {
                if case .success((_, let session)) = await consumer.value { await session.cancel() }
            }
        }
    }

    private typealias OpenedMeeting = Result<(SpeechEngineID, any MeetingSessionHandling), SpeechServiceError>

    /// One call to a meeting session, in arrival order.
    private enum MeetingOperation: Sendable {
        case audio([Float], reply: (@Sendable (Data) -> Void)?)
        case reference([Float])
        case gate(Bool)
    }

    private struct OpenMeeting: Sendable {
        let id: String
        let slot: Slot
        let operations: AsyncStream<MeetingOperation>.Continuation
        /// Opens the engine's session, applies every operation in order, and returns it once the stream ends.
        let consumer: Task<OpenedMeeting, Never>

        func cancel() {
            operations.finish()
            Task(priority: .utility) {
                if case .success((_, let session)) = await consumer.value { await session.cancel() }
            }
        }
    }

    /// A kind's slot; meeting kinds have one per track.
    private struct Slot: Hashable, Sendable {
        let kind: SpeechSessionKind
        let track: MeetingTrack?
    }

    private struct Table: Sendable {
        var byID: [String: OpenSession] = [:]
        var meetings: [String: OpenMeeting] = [:]
        /// The open session id for each slot (at most one per slot).
        var bySlot: [Slot: String] = [:]
        /// Timing passes still finishing, so `cancelSession` can stop them between windows.
        var timing: [String: OSAllocatedUnfairLock<Bool>] = [:]
        /// Meeting passes still finishing (a speaker separation can wait as long as a live meeting runs), so
        /// `cancelSession` and `deinit` stop them and free their audio (add-meeting-speakers D4). They no longer hold
        /// a slot or the P3 class.
        var finishingMeetings: [String: OpenMeeting] = [:]

        /// Removes the session in `slot`, if any, and returns what to cancel.
        mutating func vacate(_ slot: Slot) -> (session: OpenSession?, meeting: OpenMeeting?) {
            guard let id = bySlot.removeValue(forKey: slot) else { return (nil, nil) }
            return (byID.removeValue(forKey: id), meetings.removeValue(forKey: id))
        }
    }

    private let ping: PingResponder
    private let engine: SpeechEngine
    private let cleanupModel: any CleanupModel
    private let cleanupThreads: Int
    private let open = OSAllocatedUnfairLock<Table>(initialState: Table())

    /// `cleanup` defaults to the engine's s1-mini host; tests pass a fake.
    public init(ping: PingResponder, engine: SpeechEngine, cleanup: (any CleanupModel)? = nil) {
        self.ping = ping
        self.engine = engine
        self.cleanupModel = cleanup ?? engine.cleanup
        self.cleanupThreads = CleanupEngine.machineParameters().threads
    }

    /// A dropped connection releases its sessions, so a dictation or live meeting left open by a crashed app never
    /// holds the P3 class of the shared engine (add-meeting-capture D8).
    deinit {
        let (sessions, meetings, finishing) = open.withLock { table in
            defer { table = Table() }
            return (Array(table.byID.values), Array(table.meetings.values), Array(table.finishingMeetings.values))
        }
        for meeting in finishing { meeting.cancel() }
        for session in sessions {
            engine.sessionClosed(session.kind)
            session.cancel()
        }
        for meeting in meetings {
            engine.sessionClosed(meeting.slot.kind)
            meeting.cancel()
        }
    }

    /// Never starts a load (D3): the launch diagnostic and a test host only ping.
    public func ping(withReply reply: @escaping @Sendable (Data) -> Void) {
        ping.ping(withReply: reply)
    }

    public func prepare(withReply reply: @escaping @Sendable (Data) -> Void) {
        Task {
            let status = await engine.prepare()
            reply((try? status.jsonData()) ?? Data())
        }
    }

    /// Never starts a load: a check waits with it (add-model-self-test D2 step 2) and the app follows loads already
    /// running (QA DIAG-5).
    public func status(withReply reply: @escaping @Sendable (Data) -> Void) {
        Task {
            let status = await engine.currentStatus()
            reply((try? status.jsonData()) ?? Data())
        }
    }

    public func prewarm(language: String, preferredEngine: String) {
        guard let language = DictationLanguage(rawValue: language) else { return }
        let preferred = SpeechEngineID(rawValue: preferredEngine)
        Task(priority: .userInitiated) {
            await engine.startLoadsIfNeeded()
            await engine.prewarm(language: language, preferred: preferred)
        }
    }

    public func beginSession(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let request = try? SpeechSessionRequest(jsonData: request) else {
            Self.send(SessionStartOutcome.failed(.engineFailed(description: "bad request")), to: reply)
            return
        }
        // Always-on opens a meeting session with no runner: speech flags only (add-always-on D7).
        if request.kind == .meetingLive || request.kind == .meetingRepass || request.kind == .alwaysOn {
            beginMeeting(request, reply: reply)
            return
        }
        let engine = engine
        let (audio, input) = AsyncStream<[Float]>.makeStream()
        let finishing = OSAllocatedUnfairLock(initialState: false)
        let boost = PendingBoost()
        // Registered before the consumer can reply, so anything the client sends after the reply finds the session.
        let slot = Slot(kind: request.kind, track: nil)
        let replaced = open.withLock { table -> OpenSession? in
            let replaced = table.vacate(slot).session
            engine.sessionOpened(request.kind)
            let consumer = Task<Opened, Never>(priority: .userInitiated) {
                await engine.startLoadsIfNeeded()
                let opened = await engine.beginSession(
                    language: request.language, kind: request.kind,
                    finishing: { finishing.withLock { $0 } }, preferred: request.preferredEngine, boost: boost,
                    wordTimes: request.wordTimes)
                switch opened {
                case .success((let id, let session)):
                    Self.send(SessionStartOutcome.started(id), to: reply)
                    for await chunk in audio { await session.append(chunk) }
                case .failure(let error):
                    Self.send(SessionStartOutcome.failed(error), to: reply)
                }
                return opened
            }
            let session = OpenSession(
                id: request.sessionID.uuidString, kind: request.kind, language: request.language, audio: input,
                consumer: consumer, finishing: finishing, boost: boost,
                wordTimes: request.kind == .history && request.wordTimes)
            table.byID[session.id] = session
            table.bySlot[slot] = session.id
            return replaced
        }
        if let replaced {
            engine.sessionClosed(replaced.kind)
            replaced.cancel()
        }
    }

    /// Opens a meeting or always-on session in its track's slot; a second session in the same slot replaces the first.
    /// An always-on session has no track, so it has its own slot and a dictation never replaces it.
    private func beginMeeting(_ request: SpeechSessionRequest, reply: @escaping @Sendable (Data) -> Void) {
        let engine = engine
        let slot = Slot(kind: request.kind, track: request.track)
        let (operations, input) = AsyncStream<MeetingOperation>.makeStream()
        let replaced = open.withLock { table -> OpenMeeting? in
            let replaced = table.vacate(slot).meeting
            engine.sessionOpened(request.kind)
            // Weak: a dropped connection releases the responder, whose deinit closes every session (D8).
            let consumer = Task<OpenedMeeting, Never>(priority: .utility) { [weak self] in
                await engine.startLoadsIfNeeded()
                let opened = await engine.beginMeetingSession(request)
                switch opened {
                case .success((let id, let session)):
                    Self.send(SessionStartOutcome.started(id), to: reply)
                    for await operation in operations {
                        switch operation {
                        case .audio(let samples, let reply):
                            let update = await session.append(samples)
                            if let reply { Self.send(LiveUpdateOutcome.updated(update), to: reply) }
                        case .reference(let samples):
                            await session.appendReference(samples)
                        case .gate(let on):
                            await session.setGate(on)
                        }
                    }
                case .failure(let error):
                    // A session that never opened releases its slot and its P3 claim before the app hears (D8), even
                    // if the app never cancels it; the calls already queued still get the failure.
                    self?.cancelSession(sessionID: request.sessionID.uuidString)
                    Self.send(SessionStartOutcome.failed(error), to: reply)
                    for await operation in operations {
                        guard case .audio(_, let reply?) = operation else { continue }
                        Self.send(LiveUpdateOutcome.failed(error), to: reply)
                    }
                }
                return opened
            }
            let meeting = OpenMeeting(
                id: request.sessionID.uuidString, slot: slot, operations: input, consumer: consumer)
            table.meetings[meeting.id] = meeting
            table.bySlot[slot] = meeting.id
            return replaced
        }
        if let replaced {
            engine.sessionClosed(replaced.slot.kind)
            replaced.cancel()
        }
    }

    public func appendAudio(sessionID: String, samples: Data) {
        let chunk = try? SpeechAudioFormat.samples(from: samples)
        open.withLock { table in
            if let meeting = table.meetings[sessionID] {
                if let chunk { meeting.operations.yield(.audio(chunk, reply: nil)) }
                return
            }
            guard var session = table.byID[sessionID] else { return }
            guard let chunk else {
                session.invalid = true
                table.byID[sessionID] = session
                return
            }
            session.samples += chunk.count
            session.audio.yield(chunk)
            table.byID[sessionID] = session
        }
    }

    public func finishSession(sessionID: String, withReply reply: @escaping @Sendable (Data) -> Void) {
        let received = ContinuousClock.now
        let finished = open.withLock { table -> OpenSession? in
            guard let session = table.byID[sessionID] else { return nil }
            table.byID[sessionID] = nil
            let slot = Slot(kind: session.kind, track: nil)
            if table.bySlot[slot] == sessionID {
                table.bySlot[slot] = nil
            }
            if session.wordTimes { table.timing[sessionID] = session.cancelled }
            return session
        }
        guard let finished else {
            Self.send(TranscriptionOutcome.failed(.sessionNotFound), to: reply)
            return
        }
        if finished.invalid {
            engine.sessionClosed(finished.kind)
            finished.cancel()
            Self.send(TranscriptionOutcome.failed(.invalidAudio), to: reply)
            return
        }
        if finished.samples == 0 {
            engine.sessionClosed(finished.kind)
            // No model runs: an Apple session's finish() would finalize in Apple's process (D2).
            finished.cancel()
            Task(priority: .userInitiated) {
                switch await finished.consumer.value {
                case .success((let engine, _)):
                    let transcript = Transcript(
                        text: "", engine: engine, language: finished.language, mode: .batch, audioMilliseconds: 0,
                        decodeMilliseconds: Self.milliseconds(since: received))
                    Self.send(TranscriptionOutcome.transcribed(transcript), to: reply)
                case .failure(let error):
                    Self.send(TranscriptionOutcome.failed(error), to: reply)
                }
            }
            return
        }
        finished.finishing.withLock { $0 = true }
        finished.audio.finish()
        let engine = engine
        if finished.wordTimes {
            // A history session never holds the P3 class, so it closes before its timing pass runs.
            engine.sessionClosed(finished.kind)
            finishTiming(finished, sessionID: sessionID, reply: reply)
            return
        }
        Task(priority: .userInitiated) {
            // The session keeps the P3 class blocked until its final pass is done, so a repass block that waited
            // while it was open cannot take the ANE before the final is queued (add-meeting-capture D8).
            defer { engine.sessionClosed(finished.kind) }
            let signposter = HaloLog.signposter
            let interval = signposter.beginInterval("finalPass", id: signposter.makeSignpostID())
            defer { signposter.endInterval("finalPass", interval) }
            let outcome: TranscriptionOutcome
            switch await finished.consumer.value {
            case .success((let engine, let session)):
                do {
                    let (text, mode, boost, speechMilliseconds) = try await session.finish()
                    if let line = Self.boostLine(boost) {
                        HaloLog.speech.notice("\(line, privacy: .public)")
                    }
                    let transcript = Transcript(
                        text: text, engine: engine, language: finished.language, mode: mode,
                        audioMilliseconds: finished.samples * 1_000 / SpeechAudioFormat.sampleRate,
                        decodeMilliseconds: Self.milliseconds(since: received),
                        boostReplacements: Self.boostReplacements(boost), speechMilliseconds: speechMilliseconds)
                    HaloLog.speech.notice(
                        "session end engine=\(engine.rawValue, privacy: .public) mode=\(mode.rawValue, privacy: .public) audioMs=\(transcript.audioMilliseconds, privacy: .public) decodeMs=\(transcript.decodeMilliseconds, privacy: .public)"
                    )
                    outcome = .transcribed(transcript)
                } catch {
                    outcome = .failed(.engineFailed(description: String(describing: error)))
                }
            case .failure(let error):
                outcome = .failed(error)
            }
            Self.send(outcome, to: reply)
        }
    }

    public func cancelSession(sessionID: String) {
        let finishing = open.withLock { $0.finishingMeetings.removeValue(forKey: sessionID) }
        finishing?.cancel()
        let (session, meeting) = open.withLock { table -> (OpenSession?, OpenMeeting?) in
            table.timing[sessionID]?.withLock { $0 = true }
            if let session = table.byID.removeValue(forKey: sessionID) {
                let slot = Slot(kind: session.kind, track: nil)
                if table.bySlot[slot] == sessionID { table.bySlot[slot] = nil }
                return (session, nil)
            }
            if let meeting = table.meetings.removeValue(forKey: sessionID) {
                if table.bySlot[meeting.slot] == sessionID { table.bySlot[meeting.slot] = nil }
                return (nil, meeting)
            }
            return (nil, nil)
        }
        if let session {
            engine.sessionClosed(session.kind)
            session.cancel()
        }
        if let meeting {
            engine.sessionClosed(meeting.slot.kind)
            meeting.cancel()
        }
    }

    /// Routed by the open session (add-meeting-capture D7, add-always-on D7): a meeting or always-on session applies
    /// the samples and replies with its update, speech flags included; a dictation or history session takes the
    /// samples as `appendAudio` would and has no live update, so it replies with an empty one.
    public func appendAudioForUpdate(
        sessionID: String, samples: Data, withReply reply: @escaping @Sendable (Data) -> Void
    ) {
        guard let chunk = try? SpeechAudioFormat.samples(from: samples) else {
            Self.send(LiveUpdateOutcome.failed(.invalidAudio), to: reply)
            return
        }
        let routed = open.withLock { table -> Bool? in
            if let meeting = table.meetings[sessionID] {
                meeting.operations.yield(.audio(chunk, reply: reply))
                return true
            }
            return table.byID[sessionID] == nil ? nil : false
        }
        switch routed {
        case true?:
            return
        case false?:
            appendAudio(sessionID: sessionID, samples: samples)
            let empty = LiveTranscriptUpdate(confirmed: [], volatile: "", speech: [])
            Self.send(LiveUpdateOutcome.updated(empty), to: reply)
        case nil:
            Self.send(LiveUpdateOutcome.failed(.sessionNotFound), to: reply)
        }
    }

    public func appendMeetingReference(sessionID: String, samples: Data) {
        guard let chunk = try? SpeechAudioFormat.samples(from: samples) else { return }
        open.withLock { table in _ = table.meetings[sessionID]?.operations.yield(.reference(chunk)) }
    }

    public func setMeetingGate(sessionID: String, on: Bool) {
        open.withLock { table in _ = table.meetings[sessionID]?.operations.yield(.gate(on)) }
    }

    /// Ends a meeting session after every operation sent before it, and replies with its transcript. Until it has
    /// replied, `cancelSession` still reaches it; a cancelled finish replies too.
    public func finishMeetingSession(sessionID: String, withReply reply: @escaping @Sendable (Data) -> Void) {
        let finished = open.withLock { table -> OpenMeeting? in
            guard let meeting = table.meetings.removeValue(forKey: sessionID) else { return nil }
            if table.bySlot[meeting.slot] == sessionID { table.bySlot[meeting.slot] = nil }
            table.finishingMeetings[sessionID] = meeting
            return meeting
        }
        guard let finished else {
            Self.send(
                MeetingTranscriptOutcome.failed(MeetingPassFailure(error: .sessionNotFound, stoppedMilliseconds: 0)),
                to: reply)
            return
        }
        engine.sessionClosed(finished.slot.kind)
        finished.operations.finish()
        let open = open
        Task(priority: .utility) {
            defer { _ = open.withLock { $0.finishingMeetings.removeValue(forKey: sessionID) } }
            switch await finished.consumer.value {
            case .success((_, let session)):
                Self.send(await session.finish(), to: reply)
            case .failure(let error):
                Self.send(
                    MeetingTranscriptOutcome.failed(MeetingPassFailure(error: error, stoppedMilliseconds: 0)),
                    to: reply)
            }
        }
    }

    /// The timing pass of a history session that asked for word times (add-transcript-player D4), inside a
    /// `wordTiming` signpost interval. A `cancelSession` during it stops the pass before its next window and replies
    /// `sessionNotFound` (the app has already dropped it). Logs the engine, milliseconds and a code only.
    private func finishTiming(_ finished: OpenSession, sessionID: String, reply: @escaping @Sendable (Data) -> Void) {
        let open = open
        let received = ContinuousClock.now
        Task(priority: .utility) {
            let signposter = HaloLog.signposter
            let interval = signposter.beginInterval("wordTiming", id: signposter.makeSignpostID())
            defer {
                signposter.endInterval("wordTiming", interval)
                _ = open.withLock { $0.timing.removeValue(forKey: sessionID) }
            }
            let outcome: TranscriptionOutcome
            switch await finished.consumer.value {
            case .success((let engine, let session)):
                let cancelled = finished.cancelled
                do {
                    guard let timed = session as? any WordTimedSession else {
                        throw SpeechServiceError.engineFailed(description: "no word times")
                    }
                    let (text, words) = try await timed.finishWithWords(isCancelled: { cancelled.withLock { $0 } })
                    let ms = Self.milliseconds(since: received)
                    HaloLog.speech.notice(
                        "\(WordTimingLogLine.line(engine: engine, milliseconds: ms, failure: nil), privacy: .public)")
                    outcome = .transcribed(
                        Transcript(
                            text: text, engine: engine, language: finished.language, mode: .batch,
                            audioMilliseconds: finished.samples * 1_000 / SpeechAudioFormat.sampleRate,
                            decodeMilliseconds: ms, words: words))
                } catch {
                    let wasCancelled = error is WordTimingCancelled || cancelled.withLock { $0 }
                    let line = WordTimingLogLine.line(
                        engine: engine, milliseconds: Self.milliseconds(since: received),
                        failure: wasCancelled ? "cancelled" : "engine")
                    HaloLog.speech.notice("\(line, privacy: .public)")
                    outcome = .failed(
                        wasCancelled ? .sessionNotFound : .engineFailed(description: String(describing: error)))
                }
            case .failure(let error):
                outcome = .failed(error)
            }
            Self.send(outcome, to: reply)
        }
    }

    /// Starts building the open session's boost session (add-personalization D6). Ignored for an unknown session
    /// (finishing removes it from the table), an empty vocabulary or a second vocabulary; a session that is not in
    /// English logs `boost skipped reason=language` and builds nothing. Terms are never logged.
    public func setVocabulary(_ request: Data) {
        guard let request = try? BoostVocabularyRequest(jsonData: request), !request.terms.isEmpty else { return }
        let target = open.withLock { table in
            table.byID[request.sessionID.uuidString].map { ($0.language, $0.boost) }
        }
        guard let (language, boost) = target else { return }
        guard language == .en else {
            HaloLog.speech.notice("\(PersonalizationLogLine.boostSkipped(.language), privacy: .public)")
            return
        }
        let (boosting, terms) = (engine.boosting, request.terms)
        boost.start { await boosting.makeSession(terms: terms) }
    }

    /// Loads the boosting model while the user has a dictionary, and unloads it otherwise (add-personalization D6).
    public func prepareBoosting(enabled: Bool) {
        engine.boosting.request(enabled: enabled)
    }

    /// The service's log line for a finished session's boosting, built from counts only (D18).
    static func boostLine(_ outcome: BoostOutcome?) -> String? {
        switch outcome {
        case nil, .rescored(_, nil)?: nil
        case .rescored(let replacements, let milliseconds?)?:
            PersonalizationLogLine.boostResult(replacements: replacements.count, milliseconds: milliseconds)
        case .skipped(let reason)?: PersonalizationLogLine.boostSkipped(reason)
        }
    }

    /// The transcript's replacements: nil unless rescoring ran.
    static func boostReplacements(_ outcome: BoostOutcome?) -> [BoostReplacement]? {
        if case .rescored(let replacements, _)? = outcome { return replacements }
        return nil
    }

    /// Runs the cleanup model (add-dictation-cleanup D7). A request that does not decode gets `modelFailed`.
    public func cleanup(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        let (model, threads) = (cleanupModel, cleanupThreads)
        Task(priority: .userInitiated) {
            let answer: CleanupModelReply
            if let request = try? CleanupModelRequest(jsonData: request) {
                answer = await model.generate(request)
            } else {
                answer = CleanupModelReply(text: nil, failure: .modelFailed, modelMilliseconds: nil)
            }
            HaloLog.speech.notice("\(Self.cleanupLine(reply: answer, threads: threads), privacy: .public)")
            Self.send(answer, to: reply)
        }
    }

    /// The one log line per cleanup request: codes and milliseconds only, never the text, its length or tokens.
    public static func cleanupLine(reply: CleanupModelReply, threads: Int) -> String {
        let result = reply.failure?.rawValue ?? (reply.text == nil ? CleanupModelFailure.modelFailed.rawValue : "ok")
        let ms = reply.modelMilliseconds.map(String.init) ?? "none"
        return "cleanup model result=\(result) modelMs=\(ms) threads=\(threads)"
    }

    private static func send(_ message: some SpeechJSONMessage, to reply: @Sendable (Data) -> Void) {
        reply((try? message.jsonData()) ?? Data())
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        Int((ContinuousClock.now - start) / .milliseconds(1))
    }
}
