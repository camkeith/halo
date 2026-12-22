import AppKit
import HaloCore
import HaloModels

/// Sign in to a server with the browser (add-agent-tools D12, slice 6): the metadata, a client, PKCE, one local
/// callback, the tokens, and later their refresh. The browser opens only from `signIn`, which only the owner's press
/// calls. The rules are in `MCPSignInFlow`; this reaches out.
nonisolated struct MCPSignIn: Sendable {
    typealias Flow = MCPSignInFlow

    /// What Halo learned about a server's sign-in before the browser opens.
    struct Plan: Equatable, Sendable {
        var server: String
        var resource: Flow.Resource
        var endpoints: Flow.Endpoints
        var challenge: Flow.Challenge

        /// The address the owner sees before pressing Sign In.
        var host: String { URLComponents(string: endpoints.authorization)?.host ?? endpoints.authorization }
        /// The server registers no clients by itself, so the owner enters an id.
        var needsClientID: Bool { endpoints.registration == nil }
    }

    /// Answers to sign-in requests are short.
    static let maximumBytes = 256 * 1_024
    static let seconds = 20.0

    let egress: ModelEgressPolicy
    /// Opens the browser. False means that macOS could not.
    var open: @MainActor @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var configuration: @Sendable () -> URLSessionConfiguration = {
        MCPHTTPTransport.configuration(seconds: MCPSignIn.seconds)
    }
    var wait: Duration = .seconds(Flow.waitSeconds)
    var now: @Sendable () -> Date = { Date() }

    // MARK: Before the browser

    /// Reads who signs people in to `server`. It sends no token and opens nothing.
    func plan(server: String, challenge header: String?) async throws -> Plan {
        let permit = egress.permit()
        let challenge = Flow.Challenge(header)
        var resource: Flow.Resource?
        for address in try Flow.resourceMetadataAddresses(server: server, challenge: challenge) {
            guard let json = try await document(address, permit: permit) else { continue }
            resource = try Flow.resource(metadata: json, server: server)
            break
        }
        // A server that names no metadata may still be one of the first kind, which signs people in itself.
        if resource == nil, challenge.metadata == nil { resource = Flow.Resource(withoutMetadata: server) }
        guard let resource else { throw Flow.Refusal.malformed }
        for address in try Flow.serverMetadataAddresses(issuer: resource.issuer) {
            guard let json = try await document(address, permit: permit) else { continue }
            let endpoints = try Flow.endpoints(metadata: json, issuer: resource.issuer)
            return Plan(server: server, resource: resource, endpoints: endpoints, challenge: challenge)
        }
        throw Flow.Refusal.malformed
    }

    // MARK: The browser

    /// Opens the browser and waits for its one answer. Cancelling the task ends it and closes the local address.
    /// - Parameter clientID: what the owner entered, for a server that registers no clients.
    func signIn(_ plan: Plan, clientID: String? = nil) async throws -> MCPSecret.Session {
        let permit = egress.permit()
        let listener = try await MCPCallbackListener.start()
        defer { listener.stop() }
        let attempt = Flow.attempt(port: listener.port)
        let client = try await client(for: plan, clientID: clientID, redirect: attempt.redirect, permit: permit)
        guard
            let url = Flow.authorizationURL(
                plan.endpoints, attempt: attempt, client: client, resource: plan.resource, challenge: plan.challenge)
        else { throw Flow.Refusal.malformed }
        guard !egress.isOffline else { throw MCPFailure.offline }
        guard await open(url) else { throw Flow.Refusal.cancelled }
        let code = try await code(from: listener, attempt: attempt, permit: permit)
        let tokens = try await tokens(
            from: plan.endpoints.token,
            Flow.codeExchange(code: code, attempt: attempt, client: client, resource: plan.resource.identifier),
            permit: permit)
        return MCPSecret.Session(
            tokens: tokens, client: client, tokenEndpoint: plan.endpoints.token, resource: plan.resource.identifier)
    }

    /// Waits for the browser. Offline, Stop and five minutes end it.
    private func code(
        from listener: MCPCallbackListener, attempt: Flow.Attempt, permit: ModelEgressPolicy.Permit
    ) async throws -> String {
        do {
            return try await withThrowingTaskGroup(of: String.self) { group in
                defer { group.cancelAll() }
                group.addTask {
                    try await egress.request(permit) {
                        try await listener.first { path in
                            // Another page of the browser, such as its icon, or an answer Halo did not ask for.
                            guard path.hasPrefix(Flow.callbackPath + "?") else { return nil }
                            do {
                                return try Flow.code(callback: path, attempt: attempt)
                            } catch Flow.Refusal.unknownState {
                                return nil
                            }
                        }
                    }
                }
                group.addTask {
                    try await Task.sleep(for: wait)
                    throw Flow.Refusal.timedOut
                }
                guard let code = try await group.next() else { throw Flow.Refusal.cancelled }
                return code
            }
        } catch is CancellationError where egress.isOffline {
            throw MCPFailure.offline
        }
    }

    private func client(
        for plan: Plan, clientID: String?, redirect: String, permit: ModelEgressPolicy.Permit
    ) async throws -> Flow.Client {
        if let clientID, !clientID.isEmpty { return Flow.Client(id: clientID) }
        guard let registration = plan.endpoints.registration else { throw Flow.Refusal.needsClientID }
        let body = Flow.registration(
            redirect: redirect, acceptsPublicClients: plan.endpoints.acceptsPublicClients)
        let (status, json) = try await send(
            request(registration, body: body, type: "application/json"), permit: permit)
        guard (200..<300).contains(status) else { throw Flow.Refusal.needsClientID }
        return try Flow.client(registration: json)
    }

    // MARK: Later

    /// New tokens for a sign-in whose access token has run out. They come only from the address of the sign-in.
    func refresh(_ session: MCPSecret.Session) async throws -> MCPSecret.Session {
        guard let token = session.tokens.refresh else { throw Flow.Refusal.refused("no refresh token") }
        var renewed = session
        renewed.tokens = try await tokens(
            from: session.tokenEndpoint,
            Flow.refresh(token: token, client: session.client, resource: session.resource), permit: egress.permit())
        // A server that sends no new refresh token means the old one to go on.
        if renewed.tokens.refresh == nil { renewed.tokens.refresh = token }
        return renewed
    }

    // MARK: Requests

    private func tokens(
        from endpoint: String, _ body: Data, permit: ModelEgressPolicy.Permit
    ) async throws -> Flow.Tokens {
        let (status, json) = try await send(
            request(endpoint, body: body, type: "application/x-www-form-urlencoded"), permit: permit)
        // An error comes as 400 with a JSON body that says which. A server that is down is not a refusal.
        guard status < 500 else { throw MCPFailure.rejected(status: status) }
        let tokens = try Flow.tokens(json, now: now())
        guard (200..<300).contains(status), MCPSecret.isUsableToken(tokens.access) else { throw Flow.Refusal.malformed }
        return tokens
    }

    /// One metadata document, or nil when the server has none at this address.
    private func document(_ address: String, permit: ModelEgressPolicy.Permit) async throws -> String? {
        let (status, json) = try await send(request(address, body: nil, type: nil), permit: permit)
        return (200..<300).contains(status) ? json : nil
    }

    private func request(_ address: String, body: Data?, type: String?) throws -> URLRequest {
        guard let url = MCPAddress.valid(address) else { throw Flow.Refusal.malformed }
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
        return request
    }

    private func send(
        _ request: URLRequest, permit: ModelEgressPolicy.Permit
    ) async throws -> (status: Int, json: String) {
        try await MCPHTTPTransport.send(
            request, configuration: configuration(), maximumBytes: Self.maximumBytes, egress: egress, permit: permit
        ) { answer in
            var body = Data()
            for try await data in answer.body { body += data }
            return (answer.status, String(decoding: body, as: UTF8.self))
        }
    }
}
