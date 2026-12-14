import Foundation
import os

/// The app's typed side of `HaloSpeechServiceXPC` (add-speech-service D2). Errors are `SpeechServiceError` from a
/// reply, thrown as is, or `ServiceClientError` for the connection. Send `appendAudio` calls from one task, in order.
public actor SpeechServiceClient {
    /// Begins a latency interval and returns the closure that ends it; tests inject a recorder.
    typealias LatencyInterval = @Sendable (StaticString) -> @Sendable () -> Void

    private let endpoint: NSXPCListenerEndpoint?
    private let latencyInterval: LatencyInterval
    private var connection: NSXPCConnection?
    /// The last `prepareBoosting` value, sent again after an interruption so a relaunched service loads the model
    /// while the user has a boostable term (add-personalization D6).
    private var boostingEnabled: Bool?
    /// Counts interruptions. The interruption handler bumps it on the connection's queue before its hop to the
    /// actor, and `beginSession` reads it when the service's reply arrives, so the hop can tell a session of the
    /// service that died from one the relaunched service accepted in the gap (QA RES-4).
    private let interruptions = OSAllocatedUnfairLock(initialState: 0)
    /// Sessions the service accepted and the client has not finished or cancelled, each with the interruption count
    /// its acceptance was read under.
    private var openSessions: [UUID: Int] = [:]
    /// Sessions that were open when the service was interrupted: they died with it, so their audio is dropped and
    /// their finish fails at once instead of waiting behind the relaunched service's model loads (QA RES-4).
    private var lostSessions: Set<UUID> = []

    /// The speech service embedded in the running app.
    public static func embedded() -> SpeechServiceClient {
        SpeechServiceClient(endpoint: nil)
    }

    /// A client for an explicit listener endpoint (tests use `NSXPCListener.anonymous()`).
    public init(endpoint: NSXPCListenerEndpoint?) {
        self.init(endpoint: endpoint, latencyInterval: Self.signpostInterval)
    }

    init(endpoint: NSXPCListenerEndpoint?, latencyInterval: @escaping LatencyInterval) {
        self.endpoint = endpoint
        self.latencyInterval = latencyInterval
    }

    /// The `latency` signposter's interval, the production `LatencyInterval`.
    private static let signpostInterval: LatencyInterval = { name in
        let signposter = HaloLog.signposter
        let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
        return { signposter.endInterval(name, state) }
    }

    isolated deinit {
        connection?.invalidate()
    }

    /// Starts the service's model loads if needed and returns its status at once.
    public func prepare() async throws -> SpeechServiceStatus {
        try await request { service, reply in service.prepare(withReply: reply) }
    }

    /// One way: warms the engine that would serve `language` (key-down), honoring `preferred` when it can serve.
    public func prewarm(_ language: DictationLanguage, preferred: SpeechEngineID? = nil) {
        proxy()?.prewarm(language: language.rawValue, preferredEngine: preferred?.rawValue ?? "")
    }

    /// Opens a session; returns the engine chosen for its language.
    public func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID {
        let data = try request.jsonData()
        let interruptions = interruptions
        let acceptedUnder = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let outcome: SessionStartOutcome = try await self.request { service, reply in
            service.beginSession(data) { @Sendable data in
                let count = interruptions.withLock { $0 }
                acceptedUnder.withLock { $0 = count }
                reply(data)
            }
        }
        switch outcome {
        case .started(let engine):
            sessionAccepted(request.sessionID, under: acceptedUnder.withLock { $0 } ?? interruptions.withLock { $0 })
            return engine
        case .failed(let error): throw error
        }
    }

    /// Records a session the service accepted, with the interruption count its reply was read under. A count below
    /// the current one means that service died after its reply was read, and the interruption's hop may already
    /// have run without this session, so it is lost at once (QA RES-4, #175).
    func sessionAccepted(_ id: UUID, under count: Int) {
        if count < interruptions.withLock({ $0 }) {
            lostSessions.insert(id)
        } else {
            openSessions[id] = count
        }
    }

    /// One way: 16 kHz mono samples for an open session. A session lost in an interruption takes no more audio.
    public func appendAudio(sessionID: UUID, samples: [Float]) {
        guard !lostSessions.contains(sessionID) else { return }
        proxy()?.appendAudio(sessionID: sessionID.uuidString, samples: SpeechAudioFormat.data(from: samples))
    }

    /// Ends the session's audio and returns its transcript. A `.history` pass (a retry or recovery) skips the
    /// `endOfSpeechToText` signpost and logs `historyPass` instead, so it never mixes into dictation latency
    /// (add-dictation-history D9).
    public func finishSession(sessionID: UUID, kind: SpeechSessionKind = .dictation) async throws -> Transcript {
        openSessions[sessionID] = nil
        if lostSessions.remove(sessionID) != nil { throw SpeechServiceError.sessionNotFound }
        let endInterval = kind == .history ? nil : latencyInterval("endOfSpeechToText")
        defer { endInterval?() }
        let clock = ContinuousClock()
        let start = clock.now
        let outcome: TranscriptionOutcome = try await request { service, reply in
            service.finishSession(sessionID: sessionID.uuidString, withReply: reply)
        }
        switch outcome {
        case .transcribed(let transcript):
            let ms = (clock.now - start) / .milliseconds(1)
            if kind == .history {
                HaloLog.speech.notice(
                    "historyPass ms=\(ms, format: .fixed(precision: 1), privacy: .public) engine=\(transcript.engine.rawValue, privacy: .public)"
                )
                return transcript
            }
            HaloLog.speech.notice(
                "endOfSpeechToText ms=\(ms, format: .fixed(precision: 1), privacy: .public) engine=\(transcript.engine.rawValue, privacy: .public) mode=\(transcript.mode.rawValue, privacy: .public) audioMs=\(transcript.audioMilliseconds, privacy: .public)"
            )
            return transcript
        case .failed(let error):
            throw error
        }
    }

    /// Appends 16 kHz mono samples to a live meeting session and returns its caption update (add-meeting-capture
    /// D7). Never inside a latency interval.
    public func appendAudioForUpdate(sessionID: UUID, samples: [Float]) async throws -> LiveTranscriptUpdate {
        let data = SpeechAudioFormat.data(from: samples)
        let outcome: LiveUpdateOutcome = try await request { service, reply in
            service.appendAudioForUpdate(sessionID: sessionID.uuidString, samples: data, withReply: reply)
        }
        switch outcome {
        case .updated(let update): return update
        case .failed(let error): throw error
        }
    }

    /// One way: Others-track samples for a repass opened with `echoReference`, aligned with its Me samples.
    public func appendMeetingReference(sessionID: UUID, samples: [Float]) {
        proxy()?.appendMeetingReference(sessionID: sessionID.uuidString, samples: SpeechAudioFormat.data(from: samples))
    }

    /// One way: turns bleed gating of a live Me session on or off.
    public func setMeetingGate(sessionID: UUID, on: Bool) {
        proxy()?.setMeetingGate(sessionID: sessionID.uuidString, on: on)
    }

    /// Ends a `meetingLive` or `meetingRepass` session and returns its segments. It logs one `meetingLive` or
    /// `meetingRepass` line with codes and milliseconds only and never opens the `endOfSpeechToText` interval, so
    /// meeting work never mixes into dictation latency. A service failure throws `MeetingPassFailure`.
    public func finishMeetingSession(sessionID: UUID, kind: SpeechSessionKind) async throws -> MeetingTranscript {
        let clock = ContinuousClock()
        let start = clock.now
        let outcome: MeetingTranscriptOutcome = try await request { service, reply in
            service.finishMeetingSession(sessionID: sessionID.uuidString, withReply: reply)
        }
        switch outcome {
        case .transcribed(let transcript):
            let ms = (clock.now - start) / .milliseconds(1)
            HaloLog.speech.notice(
                "\(kind.rawValue, privacy: .public) ms=\(ms, format: .fixed(precision: 1), privacy: .public) engine=\(transcript.engine.rawValue, privacy: .public) audioMs=\(transcript.audioMilliseconds, privacy: .public) decodeMs=\(transcript.decodeMilliseconds, privacy: .public)"
            )
            return transcript
        case .failed(let failure):
            throw failure
        }
    }

    /// Runs the service's cleanup model on rule-pre-passed text; a model failure is a reply, not a throw.
    public func cleanup(_ request: CleanupModelRequest) async throws -> CleanupModelReply {
        let data = try request.jsonData()
        return try await self.request { service, reply in service.cleanup(data, withReply: reply) }
    }

    /// One way: drops an open session.
    public func cancelSession(sessionID: UUID) {
        openSessions[sessionID] = nil
        if lostSessions.remove(sessionID) != nil { return }
        proxy()?.cancelSession(sessionID: sessionID.uuidString)
    }

    /// One way: the open session's boost terms (add-personalization D6). Send it after `beginSession` replied and
    /// before `finishSession`; terms are never logged. A request that does not encode is dropped.
    public func setVocabulary(_ request: BoostVocabularyRequest) {
        guard let data = try? request.jsonData() else { return }
        proxy()?.setVocabulary(data)
    }

    /// One way: loads the boosting model while the user has a boostable dictionary term, unloads it otherwise.
    public func prepareBoosting(enabled: Bool) {
        boostingEnabled = enabled
        proxy()?.prepareBoosting(enabled: enabled)
    }

    /// Relaunches the service and restarts its loads before the next key-down (D2 "Interruption"), boosting's
    /// included when it was enabled. The sessions accepted before interruption `count` died with that service and
    /// are marked lost; one the relaunched service accepted before this hop ran stays open (QA RES-4).
    func connectionInterrupted(count: Int) {
        let lost = openSessions.filter { $0.value < count }.keys
        HaloLog.xpc.error(
            "connection interrupted service=speech lostSessions=\(lost.count, privacy: .public), sending prepare")
        for id in lost { openSessions[id] = nil }
        lostSessions.formUnion(lost)
        let service = proxy()
        service?.prepare { _ in }
        if boostingEnabled == true { service?.prepareBoosting(enabled: true) }
    }

    /// Counts one interruption and returns the new count; the interruption handler calls it before its hop.
    nonisolated func countInterruption() -> Int {
        interruptions.withLock {
            $0 += 1
            return $0
        }
    }

    /// Whether the held connection has an interruption handler; tests read it.
    var hasInterruptionHandler: Bool { connection?.interruptionHandler != nil }

    private func request<Reply: SpeechJSONMessage & Sendable>(
        _ send: (any HaloSpeechServiceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws -> Reply {
        try await XPCConnection.call(on: activeConnection(), as: (any HaloSpeechServiceXPC).self) { service, finish in
            send(service) { @Sendable data in
                do {
                    finish(.success(try Reply(jsonData: data)))
                } catch {
                    finish(.failure(.badReply(description: String(describing: error))))
                }
            }
        }
    }

    /// A proxy for one-way messages; their failures surface through the connection's handlers.
    private func proxy() -> (any HaloSpeechServiceXPC)? {
        activeConnection().remoteObjectProxy as? any HaloSpeechServiceXPC
    }

    private func activeConnection() -> NSXPCConnection {
        if let connection { return connection }
        let connection = XPCConnection.open(
            kind: .speech, endpoint: endpoint, interface: NSXPCInterface(with: HaloSpeechServiceXPC.self),
            interruptionHandler: { @Sendable [weak self] in
                guard let count = self?.countInterruption() else { return }
                Task { await self?.connectionInterrupted(count: count) }
            },
            invalidated: { @Sendable [weak self] id in
                Task { await self?.connectionInvalidated(id) }
            })
        self.connection = connection
        return connection
    }

    /// Drops the invalidated connection so the next call reconnects.
    private func connectionInvalidated(_ id: ObjectIdentifier) {
        if let connection, ObjectIdentifier(connection) == id {
            self.connection = nil
        }
    }
}
