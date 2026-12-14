import Foundation
import os

/// The app's typed side of `HaloSpeechServiceXPC` (add-speech-service D2). Errors are `SpeechServiceError` from a
/// reply, thrown as is, or `ServiceClientError` for the connection. Send `appendAudio` calls from one task, in order.
public actor SpeechServiceClient {
    /// Begins a latency interval and returns the closure that ends it; tests inject a recorder.
    typealias LatencyInterval = @Sendable (StaticString) -> @Sendable () -> Void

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
        try await request { service, reply in service.prepare(withReply: reply) }
    }

    /// One way: warms the engine that would serve `language` (key-down), honoring `preferred` when it can serve.
    public func prewarm(_ language: DictationLanguage, preferred: SpeechEngineID? = nil) {
        proxy()?.prewarm(language: language.rawValue, preferredEngine: preferred?.rawValue ?? "")
    }

    /// Opens a session; returns the engine chosen for its language.
    public func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID {
        let data = try request.jsonData()
        let outcome: SessionStartOutcome = try await self.request { service, reply in
            service.beginSession(data, withReply: reply)
        }
        switch outcome {
        case .started(let engine): return engine
        case .failed(let error): throw error
        }
    }

    /// One way: 16 kHz mono samples for an open session.
    public func appendAudio(sessionID: UUID, samples: [Float]) {
        proxy()?.appendAudio(sessionID: sessionID.uuidString, samples: SpeechAudioFormat.data(from: samples))
    }

    /// Ends the session's audio and returns its transcript. A `.history` pass (a retry or recovery) skips the
    /// `endOfSpeechToText` signpost and logs `historyPass` instead, so it never mixes into dictation latency
    /// (add-dictation-history D9).
    public func finishSession(sessionID: UUID, kind: SpeechSessionKind = .dictation) async throws -> Transcript {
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

    /// Runs the service's cleanup model on rule-pre-passed text; a model failure is a reply, not a throw.
    public func cleanup(_ request: CleanupModelRequest) async throws -> CleanupModelReply {
        let data = try request.jsonData()
        return try await self.request { service, reply in service.cleanup(data, withReply: reply) }
    }

    /// One way: drops an open session.
    public func cancelSession(sessionID: UUID) {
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
    /// included when it was enabled.
    func connectionInterrupted() {
        HaloLog.xpc.error("connection interrupted service=speech, sending prepare")
        restartLoads(on: activeTransport())
    }

    /// Restarts the loads on the interrupted connection when its service had answered. A late interruption of a
    /// dropped connection is ignored: a failed call already reconnected and restarted the loads.
    func connectionInterrupted(_ id: UUID) {
        guard transport?.id == id, answeredTransportID == id else { return }
        connectionInterrupted()
    }

    private func restartLoads(on active: XPCConnection.Transport) {
        let service = active.connection.remoteObjectProxy as? any HaloSpeechServiceXPC
        let id = active.id
        service?.prepare { @Sendable [weak self] _ in Task { await self?.transportAnswered(id) } }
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
            interruptionHandler: { @Sendable [weak self] id in Task { await self?.connectionInterrupted(id) } },
            invalidated: { @Sendable [weak self] id in
                Task { await self?.connectionInvalidated(id) }
            })
        transport = active
        if restartLoadsOnConnect {
            restartLoadsOnConnect = false
            restartLoads(on: active)
        }
        return active
    }

    /// Drops the invalidated connection so the next call reconnects and restarts the loads first.
    private func connectionInvalidated(_ id: UUID) {
        guard transport?.id == id else { return }
        transport = nil
        restartLoadsOnConnect = true
    }
}
