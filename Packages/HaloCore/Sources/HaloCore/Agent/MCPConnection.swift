import Foundation

/// One answer from a server, as it arrives. The transport keeps the headers whatever the status, because a 401 carries
/// the sign-in challenge and a 404 can mean the session is gone (add-agent-tools, task 5.3).
public struct MCPAnswer: Sendable {
    public var status: Int
    /// Header names lower-cased.
    public var headers: [String: String]
    /// The body in the pieces the transport received.
    public var body: AsyncThrowingStream<Data, any Error>

    public init(status: Int, headers: [String: String], body: AsyncThrowingStream<Data, any Error>) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// Whether the body is an event stream rather than one JSON object.
    var isEventStream: Bool {
        (headers["content-type"] ?? "").lowercased().hasPrefix("text/event-stream")
    }
}

/// What carries Halo's messages to one server: HTTPS in `App/MCP/MCPHTTPTransport.swift`, a program's pipes in
/// `App/MCP/MCPProgram.swift`. It refuses redirects, cookies and caches, and it bounds the time of every exchange.
/// After `close` it is over: `exchange` refuses with an error that says that nothing left, whatever was on its way.
public protocol MCPTransport: Sendable {
    /// Sends one message and hands its answer to `read`. The request lives exactly as long as this call: Offline, Stop
    /// and the time limit end it also while `read` still takes the body. It throws an `MCPFailure`, and one whose
    /// `reach` is `notSent` only when no byte of `message` left the Mac.
    /// - Parameter headers: `MCP-Protocol-Version` and `Mcp-Session-Id` when Halo has them.
    func exchange<Value: Sendable>(
        _ message: MCPOutgoing, headers: [String: String],
        read: @escaping @Sendable (MCPAnswer) async throws -> Value
    ) async throws -> Value
    /// Answers a request the server made inside an answer.
    func respond(_ body: Data, headers: [String: String]) async
    /// Ends the session on the far side.
    func close(headers: [String: String]) async
    /// Nothing can be sent any more, such as after a program ended by itself.
    var isOver: Bool { get }
    /// Quit: leaves nothing running and does not wait for the far side.
    func closeNow()
}

extension MCPTransport {
    public var isOver: Bool { false }
    public func closeNow() {}
}

/// One live session with one server: connect, list, call, close (add-agent-tools D12). It owns no network code and no
/// setting; the transport does the reaching out, and `ModelEgressPolicy` gates it there.
public actor MCPConnection {
    private let transport: any MCPTransport
    private let accepted: [String]
    private var version: String?
    private var sessionID: String?
    private var nextID = 2
    private var closed = false

    public init(transport: any MCPTransport, accepted: [String] = MCPProtocol.accepted) {
        self.transport = transport
        self.accepted = accepted
    }

    public var isConnected: Bool { version != nil && !closed }

    // MARK: Connecting

    /// The handshake, then `notifications/initialized`. It contacts the server, so only Connect and a call reach it.
    @discardableResult public func connect() async throws -> String {
        guard !closed else { throw MCPFailure.cancelled }
        if let version { return version }
        let (json, session) = try await result(of: .initialize(), id: 1)
        let version = try MCPCatalog.version(initialize: json, accepted: accepted)
        guard !closed else {
            // It was closed while the server answered, so the server holds a session that nobody will use.
            var headers = ["MCP-Protocol-Version": version]
            headers["Mcp-Session-Id"] = session
            await transport.close(headers: headers)
            throw MCPFailure.cancelled
        }
        self.version = version
        sessionID = session
        do {
            try await send(.initialized())
        } catch MCPFailure.rejected {
            // Some servers refuse the notification and still answer everything after it.
        } catch {
            self.version = nil
            throw error
        }
        guard !closed else { throw MCPFailure.cancelled }
        return version
    }

    // MARK: Tools

    /// Every tool, over as many pages as the server sends. Bounded by `MCPProtocol.tools` and `toolListBytes`.
    public func tools(serverID: String) async throws -> [MCPToolRecord] {
        try await connect()
        var tools: [MCPToolRecord] = []
        var cursor: String?
        var bytes = 0
        var pages = 0
        repeat {
            pages += 1
            guard pages <= 32 else { throw MCPFailure.tooLarge }
            guard !closed else { throw MCPFailure.cancelled }
            let id = takeID()
            let (json, _) = try await result(of: .toolsList(id: id, cursor: cursor), id: id)
            bytes += json.utf8.count
            guard bytes <= MCPProtocol.toolListBytes else { throw MCPFailure.tooLarge }
            let page = try MCPCatalog.page(tools: json, serverID: serverID)
            // The first of two tools with one name stays: the model and the owner could not tell them apart.
            for tool in page.tools where !tools.contains(where: { $0.name == tool.name }) { tools.append(tool) }
            guard tools.count <= MCPProtocol.tools else { throw MCPFailure.tooLarge }
            // A server that keeps handing back the same cursor would never end.
            if let next = page.cursor, next == cursor { throw MCPFailure.malformed }
            cursor = page.cursor
        } while cursor != nil
        return tools
    }

    /// One call, sent at most once. When Halo stops waiting for it, the server is told so.
    public func call(name: String, arguments: MCPArguments) async throws(MCPCallError) -> MCPCatalog.CallResult {
        do {
            try await connect()
        } catch {
            // Only the handshake was sent, none of the arguments.
            throw MCPCallError(MCPFailure(error), reach: .notSent)
        }
        guard !closed else { throw MCPCallError(.cancelled, reach: .notSent) }
        let id = takeID()
        do {
            let (json, _) = try await result(of: .toolsCall(id: id, name: name, arguments: arguments.json), id: id)
            return try MCPCatalog.result(call: json)
        } catch {
            let failure = MCPFailure(error)
            if failure == .sessionExpired { version = nil }
            if failure == .cancelled || failure == .timedOut {
                // In a task of its own, because this one is already cancelled. Offline refuses it in the transport.
                Task { try? await self.send(.cancelled(id: id)) }
            }
            throw MCPCallError(failure, reach: failure.reach)
        }
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        await transport.close(headers: headers())
    }

    // MARK: Sending

    private func takeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    private func headers() -> [String: String] {
        var headers: [String: String] = [:]
        if let version { headers["MCP-Protocol-Version"] = version }
        if version != nil, let sessionID { headers["Mcp-Session-Id"] = sessionID }
        return headers
    }

    /// A notification, whose answer is empty.
    private func send(_ message: MCPOutgoing) async throws {
        let hasSession = version != nil && sessionID != nil
        try await transport.exchange(message, headers: headers()) { answer in
            try Self.check(answer, hasSession: hasSession)
        }
    }

    /// The result with `id`, and the session id the answer came with.
    private func result(of message: MCPOutgoing, id: Int) async throws -> (json: String, session: String?) {
        let headers = headers()
        let transport = transport
        return try await transport.exchange(message, headers: headers) { answer in
            try Self.check(answer, hasSession: headers["Mcp-Session-Id"] != nil)
            let json = try await Self.result(in: answer, id: id) { await transport.respond($0, headers: headers) }
            return (json, answer.headers["mcp-session-id"].flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    private static func check(_ answer: MCPAnswer, hasSession: Bool) throws(MCPFailure) {
        switch answer.status {
        case 200..<300: return
        case 300..<400: throw .redirected
        case 401: throw .needsSignIn(challenge: answer.headers["www-authenticate"])
        // The session the server gave is gone. The next call connects again; this one is never repeated.
        case 404 where hasSession: throw .sessionExpired
        default: throw .rejected(status: answer.status)
        }
    }

    /// The one result with `id`. An event stream may carry notifications and the server's own requests first; those
    /// are answered or dropped, and nothing in them is read as a result.
    private static func result(
        in answer: MCPAnswer, id: Int, respond: @Sendable (Data) async -> Void
    ) async throws -> String {
        func take(_ payload: Data) async throws -> String? {
            for message in try MCPIncoming.read(payload) {
                switch message {
                case .result(id, let json): return json
                case .failure(id, let code, let message): throw MCPFailure.server(code: code, message: message)
                case .request(let request, let method): await respond(MCPIncoming.answer(id: request, method: method))
                case .result, .failure, .notification: break
                }
            }
            return nil
        }
        if answer.isEventStream {
            var stream = MCPEventStream()
            for try await bytes in answer.body {
                for payload in try stream.read(bytes) {
                    if let json = try await take(payload) { return json }
                }
            }
            if let payload = stream.finish(), let json = try await take(payload) { return json }
            // A server may close the stream and expect Halo to ask for the rest with GET. Halo does not (D12).
            throw MCPFailure.dropped
        }
        var body = Data()
        for try await bytes in answer.body {
            body += bytes
            guard body.count <= MCPProtocol.answerBytes else { throw MCPFailure.tooLarge }
        }
        guard let json = try await take(body) else { throw MCPFailure.malformed }
        return json
    }
}
