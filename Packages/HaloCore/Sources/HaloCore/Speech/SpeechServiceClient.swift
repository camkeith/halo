import Foundation
import os

/// The app's typed side of `HaloSpeechServiceXPC` (add-speech-service D2). Errors are `SpeechServiceError` from a
/// reply, thrown as is, or `ServiceClientError` for the connection. Send `appendAudio` calls from one task, in order.
public actor SpeechServiceClient {
    /// Begins a latency interval and returns the closure that ends it; tests inject a recorder.
    typealias LatencyInterval = @Sendable (StaticString) -> @Sendable () -> Void

    /// The latest status any call of this client read (add-model-self-test D9).
    public nonisolated let latest = LatestSpeechStatus()

    /// The interruptions of the current connection. The interruption handler counts its own connection's
    /// interruption on the connection's queue before its hop to the actor, and `beginSession` reads the count when
    /// the service's reply arrives, so the hop can tell a session of the service that died from one the relaunched
    /// service accepted in the gap (QA RES-4). A retired connection's late interruption is not counted.
    struct InterruptionCount {
        var transport: UUID?
        var count = 0
    }

    private let destination: XPCConnection.Destination
    private let peerSigning: PeerSigningPolicy.Configuration
    private let latencyInterval: LatencyInterval
    private var transport: XPCConnection.Transport?
    private var connection: NSXPCConnection? { transport?.connection }
    #if !HALO_DISTRIBUTION
        var connectionIdentity: UUID? { transport?.id }
    #endif
    /// The last `prepareBoosting` value, sent again after an interruption so a relaunched service loads the model
    /// while the user has a boostable term (add-personalization D6).
    private var boostingEnabled: Bool?
    /// Set when a transport is dropped: its replacement restarts the loads before anything else (D2, D6).
    private var restartLoadsOnConnect = false
    /// The last transport whose peer replied. Its interruption or failure is the running service exiting; a
    /// transport that never answered was refused or never launched, and must not reconnect on its own.
    private var answeredTransportID: UUID?
    private let interruptions = OSAllocatedUnfairLock(initialState: InterruptionCount())
    /// Sessions the service accepted and the client has not finished or cancelled, each with the interruption count
    /// its acceptance was read under.
    private var openSessions: [UUID: Int] = [:]
    /// Sessions that were open when their service was interrupted or their connection retired: they died with it, so
    /// their audio is dropped and their finish fails at once instead of waiting behind the relaunched service's model
    /// loads (QA RES-4).
    private var lostSessions: Set<UUID> = []

    /// The speech service embedded in the running app.
    public static func embedded(peerSigning: PeerSigningPolicy.Configuration) -> SpeechServiceClient {
        SpeechServiceClient(destination: .embedded, latencyInterval: Self.signpostInterval, peerSigning: peerSigning)
    }

    #if !HALO_DISTRIBUTION
        public static func embedded() -> SpeechServiceClient { embedded(peerSigning: nil) }

        /// A client for an explicit listener endpoint (tests use `NSXPCListener.anonymous()`).
        public init(endpoint: NSXPCListenerEndpoint?) {
            self.init(endpoint: endpoint, latencyInterval: Self.signpostInterval)
        }

        init(endpoint: NSXPCListenerEndpoint, peerSigning: PeerSigningPolicy?) {
            self.init(endpoint: endpoint, latencyInterval: Self.signpostInterval, peerSigning: peerSigning)
        }

        init(
            endpoint: NSXPCListenerEndpoint?, latencyInterval: @escaping LatencyInterval,
            peerSigning: PeerSigningPolicy? = nil
        ) {
            self.init(
                destination: .init(testEndpoint: endpoint), latencyInterval: latencyInterval, peerSigning: peerSigning)
        }
    #endif

    private init(
        destination: XPCConnection.Destination, latencyInterval: @escaping LatencyInterval,
        peerSigning: PeerSigningPolicy.Configuration
    ) {
        self.destination = destination
        self.latencyInterval = latencyInterval
        self.peerSigning = peerSigning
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
        await noted(try await request { service, reply in service.prepare(withReply: reply) })
    }

    /// The service's status as it is: starts no load, so a model that is not installed or failed reads as such.
    public func status() async throws -> SpeechServiceStatus {
        await noted(try await request { service, reply in service.status(withReply: reply) })
    }

    private func noted(_ status: SpeechServiceStatus) async -> SpeechServiceStatus {
        await latest.note(status)
        return status
    }

    /// Follows the loads already running: from `status`, reads `status()` every `interval` while a speech engine is
    /// loading and hands each read to `note`; like every read it also reaches `latest`. It never calls `prepare`, which
    /// marks every model that is not installed or failed loading again: polling that would never end on a Mac without
    /// Parakeet v2, and would restart a failed load every interval (QA DIAG-5). Ends when nothing loads, a read fails or
    /// the task is cancelled.
    public func followLoads(
        from status: SpeechServiceStatus, interval: Duration = .seconds(1),
        note: @Sendable (SpeechServiceStatus) async -> Void = { _ in }
    ) async {
        var status = status
        while status.isLoading {
            do { try await Task.sleep(for: interval) } catch { return }
            guard let next = try? await self.status() else { return }
            status = next
            await note(next)
        }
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
        // `request` sends on this same transport: nothing suspends before it reads `activeTransport()` again.
        let transportID = activeTransport().id
        let outcome: SessionStartOutcome = try await self.request { service, reply in
            service.beginSession(data) { @Sendable data in
                let count = interruptions.withLock { $0.count }
                acceptedUnder.withLock { $0 = count }
                reply(data)
            }
        }
        switch outcome {
        case .started(let engine):
            sessionAccepted(
                request.sessionID, on: transportID,
                under: acceptedUnder.withLock { $0 } ?? interruptions.withLock { $0.count })
            return engine
        case .failed(let error): throw error
        }
    }

    /// Records a session the service accepted on `transportID`, with the interruption count its reply was read under.
    /// A count below the current one means that service died after its reply was read, and the interruption's hop may
    /// already have run without this session, so it is lost at once (QA RES-4, #175); so is a session whose
    /// connection was retired meanwhile.
    func sessionAccepted(_ id: UUID, on transportID: UUID, under count: Int) {
        if transport?.id != transportID || count < interruptions.withLock({ $0.count }) {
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
    /// (add-dictation-history D9); a `.selfTest` pass skips it too and logs `selfTest` (add-model-self-test D5).
    public func finishSession(sessionID: UUID, kind: SpeechSessionKind = .dictation) async throws -> Transcript {
        openSessions[sessionID] = nil
        if lostSessions.remove(sessionID) != nil { throw SpeechServiceError.sessionNotFound }
        let endInterval = kind == .history || kind == .selfTest ? nil : latencyInterval("endOfSpeechToText")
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
                // Not kept: a meeting that plays makes one pass a line. A retry keeps its own `history retry` line.
                HaloLog.speech.info(
                    "historyPass ms=\(ms, format: .fixed(precision: 1), privacy: .public) engine=\(transcript.engine.rawValue, privacy: .public)"
                )
                return transcript
            }
            if kind == .selfTest {
                HaloLog.speech.notice(
                    "selfTest ms=\(ms, format: .fixed(precision: 1), privacy: .public) engine=\(transcript.engine.rawValue, privacy: .public)"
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
        restartLoads(on: activeTransport())
    }

    /// Acts on the interruption only when connection `id` is the current one and its service had answered. A late
    /// interruption of a dropped connection is ignored: retiring it marked its sessions lost, and the replacement
    /// restarts the loads.
    func connectionInterrupted(_ id: UUID, count: Int) {
        guard transport?.id == id, answeredTransportID == id else { return }
        connectionInterrupted(count: count)
    }

    /// Counts one interruption of connection `id` and returns the new count, or nil when `id` is not the current
    /// connection; the interruption handler calls it before its hop.
    nonisolated func countInterruption(of id: UUID) -> Int? {
        interruptions.withLock { state in
            guard state.transport == id else { return nil }
            state.count += 1
            return state.count
        }
    }

    private func restartLoads(on active: XPCConnection.Transport) {
        let service = active.connection.remoteObjectProxy as? any HaloSpeechServiceXPC
        let id = active.id
        service?.prepare { @Sendable [weak self] data in
            let status = try? SpeechServiceStatus(jsonData: data)
            Task {
                await self?.transportAnswered(id)
                // The relaunched service has nothing loaded yet, which every reader of the old status must hear.
                if let status { _ = await self?.noted(status) }
            }
        }
        if boostingEnabled == true { service?.prepareBoosting(enabled: true) }
    }

    private func transportAnswered(_ id: UUID) {
        if transport?.id == id { answeredTransportID = id }
    }

    /// Whether the held connection has an interruption handler; tests read it.
    var hasInterruptionHandler: Bool { connection?.interruptionHandler != nil }

    private func request<Reply: SpeechJSONMessage & Sendable>(
        _ send: (any HaloSpeechServiceXPC, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws -> Reply {
        let active = activeTransport()
        do {
            let reply: Reply = try await XPCConnection.call(
                on: active.connection, authenticated: PeerSigningPolicy.authenticates(peerSigning),
                as: (any HaloSpeechServiceXPC).self
            ) { service, finish in
                send(service) { @Sendable data in
                    do {
                        finish(.success(try Reply(jsonData: data)))
                    } catch {
                        finish(.failure(.badReply(description: String(describing: error))))
                    }
                }
            }
            answeredTransportID = active.id
            return reply
        } catch let error as ServiceClientError {
            if case .connectionFailed = error {
                // A rejected peer can fail the call without promptly delivering invalidation.
                connectionInvalidated(active.id)
                active.connection.invalidate()
                // The service had answered on this connection, so it exited during the call: reconnect now so the
                // replacement restarts the loads before the next key-down (D2, D6), whichever of this failure and
                // the interruption arrives first.
                if answeredTransportID == active.id { _ = activeTransport() }
            }
            throw error
        }
    }

    /// A proxy for one-way messages; their failures surface through the connection's handlers.
    private func proxy() -> (any HaloSpeechServiceXPC)? {
        activeTransport().connection.remoteObjectProxy as? any HaloSpeechServiceXPC
    }

    private func activeTransport() -> XPCConnection.Transport {
        if let transport { return transport }
        let active = XPCConnection.open(
            kind: .speech, destination: destination, peerSigning: peerSigning,
            interface: NSXPCInterface(with: HaloSpeechServiceXPC.self),
            interruptionHandler: { @Sendable [weak self] id in
                guard let count = self?.countInterruption(of: id) else { return }
                Task { await self?.connectionInterrupted(id, count: count) }
            },
            invalidated: { @Sendable [weak self] id in
                Task { await self?.connectionInvalidated(id) }
            })
        transport = active
        let id = active.id
        interruptions.withLock { $0.transport = id }
        if restartLoadsOnConnect {
            restartLoadsOnConnect = false
            restartLoads(on: active)
        }
        return active
    }

    /// Drops the invalidated connection so the next call reconnects and restarts the loads first. Its service's
    /// open sessions are gone with it, so they are lost (QA RES-4).
    private func connectionInvalidated(_ id: UUID) {
        guard transport?.id == id else { return }
        transport = nil
        interruptions.withLock { $0.transport = nil }
        restartLoadsOnConnect = true
        lostSessions.formUnion(openSessions.keys)
        openSessions.removeAll()
    }
}
