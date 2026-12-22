import Foundation
import HaloCore
import HaloData
import HaloModels
import Observation

/// The servers the owner connected, their tools and their live sessions (add-agent-tools D11 to D13). Settings shows
/// and changes them; `MCPHost` calls their tools. Nothing here contacts a server or starts a program before the owner
/// pressed Connect, Check Again or Sign In, or allowed a call.
@MainActor @Observable final class ConnectedTools {
    /// What Settings says about one server.
    enum Status: Equatable {
        case idle
        case connecting
        case failed(String)
        /// The tokens are gone or no longer taken.
        case signedOut
    }

    /// What the owner typed into Add.
    struct Draft: Equatable, Sendable {
        var name = ""
        var kind = MCPServerKind.http
        /// An HTTPS address, or the path of the program.
        var address = ""
        var token = ""
        var arguments: [String] = []
        var variables: [MCPSecret.Variable] = []

        /// Why Connect cannot start yet, or nil when it can.
        var problem: String? {
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a name." }
            switch kind {
            case .http:
                if MCPAddress.valid(address) == nil {
                    return "Enter an HTTPS address without a username, password or fragment."
                }
                if !token.isEmpty, !MCPSecret.isUsableToken(token) {
                    return "Enter a token without spaces or control characters."
                }
            case .program:
                if !address.hasPrefix("/") { return "Choose a program." }
                if variables.contains(where: { !MCPProgramPlan.isUsableName($0.name) }) {
                    return "A variable’s name can hold only letters, digits and underscores."
                }
            }
            return nil
        }
    }

    enum AddOutcome: Equatable {
        case added(String)
        /// The server wants a sign-in in the browser, and this is where.
        case needsSignIn(MCPSignIn.Plan)
        case failed(String)
    }

    /// Everything that reaches out, so tests can stand in for it.
    struct Reach {
        var secrets: any MCPSecretStore
        var signIn: MCPSignIn
        /// A server at an address.
        var http: @MainActor (URL, String?) -> any MCPTransport
        /// A program on this Mac.
        var program: @MainActor (MCPServerRecord, [MCPSecret.Variable]) -> any MCPTransport
        var idle: Duration = .seconds(MCPProgramPlan.idleSeconds)
    }

    private struct Session {
        var connection: MCPConnection
        var transport: any MCPTransport
        /// Its key in `open`.
        var key: UUID
        /// The token it was made with. A new one makes a new session.
        var token: String?
        var ready: Task<Void, any Error>
        var idle: Task<Void, Never>?
        var uses = 0
    }

    private(set) var entries: [MCPServerEntry] = []
    /// The servers that were signed in to with the browser, for Sign Out.
    private(set) var signedIn: Set<String> = []
    private var statuses: [String: Status] = [:]
    let egress: ModelEgressPolicy
    /// A server was removed or changed, or Offline came on, so permissions end. Nil means all servers.
    @ObservationIgnored var permissionsEnd: (String?) -> Void = { _ in }
    @ObservationIgnored private let reach: Reach
    @ObservationIgnored private var store: LocalStore?
    @ObservationIgnored private var sessions: [String: Session] = [:]
    @ObservationIgnored private var renewals: [String: Task<MCPSecret.Session, any Error>] = [:]
    /// Raised by Sign Out, Remove and a new sign-in. Work that began with an older one may neither save nor use what it
    /// holds, or it would undo what the owner just did.
    @ObservationIgnored private var credentials: [String: Int] = [:]
    /// Every transport that may still run, also one that is only being tried or is on its way to its end. Quit ends them.
    @ObservationIgnored private var open: [UUID: any MCPTransport] = [:]
    @ObservationIgnored private var offline: ModelEgressPolicy.OfflineObservation?

    init(egress: ModelEgressPolicy, reach: Reach) {
        self.egress = egress
        self.reach = reach
        isOffline = egress.isOffline
        offline = egress.observeOffline { [weak self] offline in
            guard let self else { return }
            isOffline = offline
            if offline {
                for id in Array(sessions.keys) { end(id) }
                permissionsEnd(nil)
            }
        }
    }

    private(set) var isOffline: Bool

    func status(of id: String) -> Status { statuses[id] ?? .idle }

    func entry(_ id: String) -> MCPServerEntry? { entries.first { $0.id == id } }

    // MARK: The library

    /// The library opened. Reads the servers and contacts none.
    func open(_ store: LocalStore) async {
        self.store = store
        await reload()
    }

    private func reload() async {
        guard let store else { return }
        do {
            entries = try await store.mcpServers()
            signedIn = Set(
                entries.map(\.id).filter {
                    if case .session? = try? reach.secrets.secret(server: $0) { true } else { false }
                })
        } catch {
            HaloLog.llm.notice("mcp list failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
    }

    // MARK: Adding and removing

    /// Contacts the server, and saves it with its tools only when it answered.
    /// - Parameter session: the sign-in that was just made for it.
    func add(_ draft: Draft, session: MCPSecret.Session? = nil) async -> AddOutcome {
        if let problem = draft.problem { return .failed(problem) }
        guard let store else { return .failed("Open your library first.") }
        guard !egress.isOffline else { return .failed(MCPFailure.offline.sentence) }
        let server = MCPServerRecord(
            id: UUID().uuidString.lowercased(), name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: draft.kind, address: draft.address.trimmingCharacters(in: .whitespacesAndNewlines),
            arguments: draft.arguments, createdAt: .now)
        let secret: MCPSecret? =
            switch draft.kind {
            case .http: session.map { .session($0) } ?? (draft.token.isEmpty ? nil : .token(draft.token))
            case .program: draft.variables.isEmpty ? nil : .variables(draft.variables)
            }
        guard let transport = transport(for: server, secret: secret) else {
            return .failed(MCPFailure.malformed.sentence)
        }
        let key = UUID()
        open[key] = transport
        let connection = MCPConnection(transport: transport, accepted: Self.accepted(server.kind))
        let clock = ContinuousClock()
        let started = clock.now
        do {
            let tools = try await connection.tools(serverID: server.id)
            logConnect(ok: true, since: started)
            logTools(tools)
            close(connection, key: key)
            try Task.checkCancellation()
            var saved = server
            saved.connectedAt = .now
            if let secret { try reach.secrets.save(secret, server: server.id) }
            do {
                try await store.addMCPServer(saved, tools: tools)
            } catch {
                try? reach.secrets.remove(server: server.id)
                throw error
            }
            await reload()
            return .added(server.id)
        } catch {
            close(connection, key: key)
            let failure = MCPFailure(error)
            logConnect(ok: false, since: started)
            if error is MCPKeychain.Failure { return .failed("Halo could not save the token in the keychain.") }
            if error is StoreError { return .failed("Halo could not save the server in your library.") }
            // A token the owner typed was refused: a sign-in is not what they asked for.
            if case .needsSignIn(let challenge) = failure, draft.token.isEmpty, session == nil {
                return await signInPlan(server.address, challenge: challenge)
            }
            return .failed(failure.sentence)
        }
    }

    private func signInPlan(_ address: String, challenge: String?) async -> AddOutcome {
        guard ConnectedToolsOffer.signIn() else {
            return .failed("This server needs a token.")
        }
        do {
            return .needsSignIn(try await reach.signIn.plan(server: address, challenge: challenge))
        } catch let refusal as MCPSignInFlow.Refusal {
            log(MCPLogLine.signIn(ok: false, reason: refusal.code))
            // Without readable sign-in information a personal token is the way in.
            return .failed("This server needs a token. \(refusal.sentence)")
        } catch {
            return .failed(MCPFailure(error).sentence)
        }
    }

    /// Opens the browser for `plan`. The owner pressed Sign In.
    func signIn(_ plan: MCPSignIn.Plan, clientID: String?) async throws(SignInError) -> MCPSecret.Session {
        do {
            let session = try await reach.signIn.signIn(plan, clientID: clientID)
            log(MCPLogLine.signIn(ok: true))
            return session
        } catch {
            let refusal = error as? MCPSignInFlow.Refusal ?? (error is CancellationError ? .cancelled : nil)
            log(MCPLogLine.signIn(ok: false, reason: refusal?.code ?? MCPFailure(error).code))
            throw SignInError(sentence: refusal?.sentence ?? MCPFailure(error).sentence)
        }
    }

    struct SignInError: Error, Equatable { var sentence: String }

    /// Where the owner signs in again to a server that is already here. `finishSignIn` keeps what comes of it.
    func planSignIn(_ id: String) async -> AddOutcome {
        guard let server = entry(id)?.server else { return .failed(MCPFailure.notReached.sentence) }
        return await signInPlan(server.address, challenge: nil)
    }

    func finishSignIn(_ id: String, session: MCPSecret.Session) async -> String? {
        guard entry(id) != nil else { return nil }
        endCredential(id)
        do {
            try reach.secrets.save(.session(session), server: id)
        } catch {
            return "Halo could not save the sign-in in the keychain."
        }
        end(id)
        await checkAgain(id)
        return nil
    }

    /// Forgets the sign-in on this Mac. The server's tools stay, and need a new one.
    func signOut(_ id: String) {
        endCredential(id)
        do {
            try reach.secrets.remove(server: id)
        } catch {
            statuses[id] = .failed("Halo could not remove the sign-in from the keychain.")
            return
        }
        end(id)
        permissionsEnd(id)
        signedIn.remove(id)
        statuses[id] = .signedOut
    }

    /// Removes the server, its tools, its session and its secret. The secret goes first: a keychain that refuses
    /// leaves the server in the list, so the owner can try again.
    func remove(_ id: String) async -> String? {
        guard let store else { return nil }
        endCredential(id)
        do {
            try reach.secrets.remove(server: id)
        } catch {
            return "Halo could not remove the token from the keychain."
        }
        end(id)
        permissionsEnd(id)
        do {
            try await store.removeMCPServer(id: id)
        } catch {
            return "Halo could not remove the server from your library."
        }
        statuses[id] = nil
        entries.removeAll { $0.id == id }
        return nil
    }

    // MARK: Choices

    func choose(_ choice: MCPToolChoice, for tool: MCPToolRecord) async {
        await change {
            try await $0.chooseMCPTool(
                serverID: tool.serverID, name: tool.name, digest: tool.digest, choice: choice)
        }
    }

    /// Set All To, for the tools that Settings showed. Gives back a sentence when the server had others by then.
    func chooseAll(_ choice: MCPToolChoice, of id: String, seen: [MCPToolRecord]) async -> String? {
        let left = await change { try await $0.chooseAllMCPTools(serverID: id, seen: seen, choice: choice) } ?? []
        guard !left.isEmpty else { return nil }
        return left.count == 1
            ? "1 tool changed while you were choosing, so its setting stayed. Look at it again."
            : "\(left.count) tools changed while you were choosing, so their settings stayed. Look at them again."
    }

    /// Reset Settings: servers and tokens stay, and every tool asks once per chat again.
    func reset() async {
        permissionsEnd(nil)
        await change { try await $0.resetMCPToolChoices() }
    }

    @discardableResult private func change<Value: Sendable>(
        _ write: @Sendable (LocalStore) async throws -> Value
    ) async -> Value? {
        guard let store else { return nil }
        var value: Value?
        do {
            value = try await write(store)
        } catch {
            HaloLog.llm.notice("mcp choice failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
        await reload()
        return value
    }

    // MARK: Sessions

    /// Check Again: a new session, and the tools as the server sends them now.
    func checkAgain(_ id: String) async {
        end(id)
        _ = try? await use(id) { _ in }
    }

    /// Runs `body` with a connected session of `id` whose tools were compared with those the owner saw. The session
    /// stays for `idle` after its last use. When it can no longer be trusted to work it is dropped, and the next use
    /// starts afresh.
    func use<Value>(_ id: String, _ body: (MCPConnection) async throws -> Value) async throws -> Value {
        guard let server = entry(id)?.server else { throw MCPFailure.notReached }
        let credential = credentials[id]
        let connection: MCPConnection
        do {
            connection = try await connected(server, credential: credential)
        } catch {
            // The owner signed out, removed the server or signed in anew. The session and the status are theirs now.
            guard credentials[id] == credential else { throw MCPFailure.cancelled }
            end(id)
            statuses[id] = Self.status(after: error, signedIn: signedIn.contains(id))
            throw error
        }
        sessions[id]?.uses += 1
        defer { release(id, connection) }
        do {
            return try await body(connection)
        } catch {
            switch (error as? MCPCallError)?.failure ?? MCPFailure(error) {
            // The server is as well as it was: it said no, or the owner stopped waiting.
            case .server, .cancelled, .timedOut, .sessionExpired: break
            // The token ended during the session. The next use renews it, or says that the owner has to sign in.
            case .needsSignIn: end(id)
            default:
                end(id)
                statuses[id] = Self.status(after: error, signedIn: signedIn.contains(id))
            }
            throw error
        }
    }

    private static func status(after error: any Error, signedIn: Bool) -> Status {
        if error is MCPKeychain.Failure { return .failed("Halo could not read the token from the keychain.") }
        switch (error as? MCPCallError)?.failure ?? MCPFailure(error) {
        case .cancelled, .offline: return .idle
        case .needsSignIn where signedIn: return .signedOut
        case let failure: return .failed(failure.sentence)
        }
    }

    /// The session may have ended meanwhile and another one be in its place, which this use does not count for.
    private func release(_ id: String, _ connection: MCPConnection) {
        guard sessions[id]?.connection === connection else { return }
        sessions[id]?.uses -= 1
        sessions[id]?.idle?.cancel()
        sessions[id]?.idle = Task { [weak self, idle = reach.idle] in
            guard (try? await Task.sleep(for: idle)) != nil, let self, sessions[id]?.uses == 0 else { return }
            end(id)
        }
    }

    /// - Parameter credential: what `credentials` said when the use began. It is checked after every wait.
    private func connected(_ server: MCPServerRecord, credential: Int?) async throws -> MCPConnection {
        let id = server.id
        guard !egress.isOffline else { throw MCPFailure.offline }
        var secret = try reach.secrets.secret(server: id)
        if case .session(let session)? = secret, session.tokens.isStale(now: reach.signIn.now()) {
            secret = .session(try await renewed(session, for: id, credential: credential))
        }
        do {
            return try await connected(server, secret: secret, credential: credential)
        } catch MCPFailure.needsSignIn {
            try requireCredential(credential, of: id)
            // A token can end before its time. Only the handshake went out, so it is tried once more with a new one.
            guard case .session(let session)? = secret, session.tokens.refresh != nil else {
                throw MCPFailure.needsSignIn(challenge: nil)
            }
            let renewed = try await renewed(session, for: id, credential: credential)
            return try await connected(server, secret: .session(renewed), credential: credential)
        }
    }

    private func requireCredential(_ credential: Int?, of id: String) throws(MCPFailure) {
        guard credentials[id] == credential else { throw .cancelled }
    }

    private func connected(
        _ server: MCPServerRecord, secret: MCPSecret?, credential: Int?
    ) async throws -> MCPConnection {
        let id = server.id
        let token = Self.token(in: secret)
        if let live = sessions[id], live.token == token, !live.transport.isOver {
            try await live.ready.value
            try requireCredential(credential, of: id)
            return live.connection
        }
        end(id)
        guard let transport = transport(for: server, secret: secret) else { throw MCPFailure.malformed }
        let connection = MCPConnection(transport: transport, accepted: Self.accepted(server.kind))
        statuses[id] = .connecting
        let ready = Task { try await self.check(connection, of: id, credential: credential) }
        let key = UUID()
        open[key] = transport
        sessions[id] = Session(connection: connection, transport: transport, key: key, token: token, ready: ready)
        try await withTaskCancellationHandler {
            try await ready.value
        } onCancel: {
            ready.cancel()
        }
        try requireCredential(credential, of: id)
        return connection
    }

    /// The handshake and the tool list. A tool that is not what the owner saw is off from here on (D11).
    private func check(_ connection: MCPConnection, of id: String, credential: Int?) async throws {
        let clock = ContinuousClock()
        let started = clock.now
        do {
            let fetched = try await connection.tools(serverID: id)
            logConnect(ok: true, since: started)
            logTools(fetched)
            try requireCredential(credential, of: id)
            guard try await store?.updateMCPTools(serverID: id, fetched: fetched, connectedAt: .now) != nil else {
                throw MCPFailure.cancelled
            }
            await reload()
            try requireCredential(credential, of: id)
            statuses[id] = .idle
        } catch {
            logConnect(ok: false, since: started)
            throw error
        }
    }

    /// One refresh at a time: a server may take each refresh token only once.
    private func renewed(
        _ session: MCPSecret.Session, for id: String, credential: Int?
    ) async throws -> MCPSecret.Session {
        try requireCredential(credential, of: id)
        if let running = renewals[id] {
            let renewed = try await running.value
            try requireCredential(credential, of: id)
            return renewed
        }
        let task = Task {
            let renewed = try await reach.signIn.refresh(session)
            // Remove and Sign Out may have deleted the secret meanwhile. It must not come back.
            try Task.checkCancellation()
            try requireCredential(credential, of: id)
            try reach.secrets.save(.session(renewed), server: id)
            return renewed
        }
        renewals[id] = task
        defer { if renewals[id] == task { renewals[id] = nil } }
        do {
            let renewed = try await task.value
            try requireCredential(credential, of: id)
            return renewed
        } catch is MCPSignInFlow.Refusal {
            // The server no longer takes the sign-in, so the owner signs in again.
            throw MCPFailure.needsSignIn(challenge: nil)
        }
    }

    /// What was read, renewed or connected with the secret until now is over.
    private func endCredential(_ id: String) {
        credentials[id, default: 0] += 1
        renewals.removeValue(forKey: id)?.cancel()
    }

    private func transport(for server: MCPServerRecord, secret: MCPSecret?) -> (any MCPTransport)? {
        switch server.kind {
        case .http: return MCPAddress.valid(server.address).map { reach.http($0, Self.token(in: secret)) }
        case .program:
            if case .variables(let variables)? = secret { return reach.program(server, variables) }
            return reach.program(server, [])
        }
    }

    private static func token(in secret: MCPSecret?) -> String? {
        switch secret {
        case .token(let token)?: token
        case .session(let session)?: session.tokens.access
        case .variables?, nil: nil
        }
    }

    private static func accepted(_ kind: MCPServerKind) -> [String] {
        kind == .program ? MCPProtocol.programAccepted : MCPProtocol.accepted
    }

    /// Ends a session: the far side is told when Offline allows it, and a program is stopped.
    private func end(_ id: String) {
        guard let session = sessions.removeValue(forKey: id) else { return }
        session.idle?.cancel()
        session.ready.cancel()
        close(session.connection, key: session.key)
    }

    private func close(_ connection: MCPConnection, key: UUID) {
        Task {
            await connection.close()
            open[key] = nil
        }
    }

    /// Quit. No program is left after it, also none that was being added or had not finished stopping.
    func quit() {
        for transport in open.values { transport.closeNow() }
        open = [:]
        sessions = [:]
    }

    // MARK: Logging

    private func log(_ line: String) { HaloLog.llm.notice("\(line, privacy: .public)") }

    private func logConnect(ok: Bool, since started: ContinuousClock.Instant) {
        log(MCPLogLine.connect(ok: ok, milliseconds: Int((ContinuousClock.now - started) / .milliseconds(1))))
    }

    private func logTools(_ tools: [MCPToolRecord]) {
        log(MCPLogLine.tools(count: tools.count, withheld: tools.count { MCPOffer.isTooLarge($0) }))
    }
}
