import Foundation
import HaloCore
import Synchronization
import Testing

/// One session with one server, over recorded bytes (add-agent-tools task 5.3). No network: the fake transport hands
/// back exactly what a server sent.
@Suite struct MCPConnectionTests {
    /// What the fake transport answers with.
    struct Recorded: Sendable {
        var status = 200
        var headers: [String: String] = ["content-type": "application/json"]
        /// The body in the pieces a server sent it in.
        var pieces: [String] = []
        /// Thrown instead of answering, as Offline does.
        var refusal: (any Error)?

        static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Recorded {
            Recorded(
                status: status, headers: ["content-type": "application/json"].merging(headers) { _, new in new },
                pieces: [text])
        }

        static func events(_ pieces: [String]) -> Recorded {
            Recorded(status: 200, headers: ["content-type": "text/event-stream"], pieces: pieces)
        }
    }

    final class Fake: MCPTransport, @unchecked Sendable {
        /// Runs while the message with this number is on its way, counted from 1.
        let during: @Sendable (Int) async -> Void

        private struct State {
            var answers: [Recorded]
            var sent: [MCPOutgoing] = []
            var headers: [[String: String]] = []
            var refusals: [Data] = []
            var closes: [[String: String]] = []
        }

        private let state: Mutex<State>

        init(_ answers: [Recorded], during: @escaping @Sendable (Int) async -> Void = { _ in }) {
            state = Mutex(State(answers: answers))
            self.during = during
        }

        /// The headers of every close, in order.
        var closes: [[String: String]] { state.withLock { $0.closes } }

        var sent: [MCPOutgoing] { state.withLock { $0.sent } }
        var headersSent: [[String: String]] { state.withLock { $0.headers } }
        var refusals: [Data] { state.withLock { $0.refusals } }

        func exchange<Value: Sendable>(
            _ message: MCPOutgoing, headers: [String: String],
            read: @escaping @Sendable (MCPAnswer) async throws -> Value
        ) async throws -> Value {
            let recorded: Recorded = try state.withLock { state in
                state.sent.append(message)
                state.headers.append(headers)
                guard !state.answers.isEmpty else { throw MCPFailure.notReached }
                return state.answers.removeFirst()
            }
            await during(sent.count)
            if let refusal = recorded.refusal { throw refusal }
            let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
            for piece in recorded.pieces { continuation.yield(Data(piece.utf8)) }
            continuation.finish()
            return try await read(MCPAnswer(status: recorded.status, headers: recorded.headers, body: stream))
        }

        func respond(_ body: Data, headers: [String: String]) async {
            state.withLock { $0.refusals.append(body) }
        }

        func close(headers: [String: String]) async { state.withLock { $0.closes.append(headers) } }
    }

    private static let handshake = Recorded.json(
        #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-11-25","serverInfo":{"name":"Linear"}}}"#,
        headers: ["mcp-session-id": "abc"])
    private static let initialized = Recorded.json("", status: 202)
    private static let none = try! MCPArguments("{}", schema: "{}")

    /// The failure of one call, and how far it came.
    private static func error(of connection: MCPConnection) async -> MCPCallError? {
        do {
            _ = try await connection.call(name: "t", arguments: none)
            return nil
        } catch {
            return error
        }
    }

    private static func toolsAnswer(id: Int, names: [String], cursor: String? = nil) -> Recorded {
        let tools = names.map {
            #"{"name":\#(MCPJSON.text($0)),"description":"d","inputSchema":{"type":"object","properties":{}}}"#
        }
        let next = cursor.map { #","nextCursor":\#(MCPJSON.text($0))"# } ?? ""
        return .json(#"{"jsonrpc":"2.0","id":\#(id),"result":{"tools":[\#(tools.joined(separator: ","))]\#(next)}}"#)
    }

    // MARK: Connecting

    @Test func theHandshakeKeepsTheSessionIDAndSendsItBack() async throws {
        let fake = Fake([Self.handshake, Self.initialized, Self.toolsAnswer(id: 2, names: ["a"])])
        let connection = MCPConnection(transport: fake)
        #expect(try await connection.connect() == "2025-11-25")
        _ = try await connection.tools(serverID: "s1")
        // The handshake carries no session id; everything after it does.
        #expect(fake.headersSent.first?["Mcp-Session-Id"] == nil)
        #expect(fake.headersSent.last?["Mcp-Session-Id"] == "abc")
        #expect(fake.headersSent.last?["MCP-Protocol-Version"] == "2025-11-25")
        #expect(fake.sent.map(\.method) == [.initialize, .initialized, .toolsList])
    }

    @Test func aVersionHaloDoesNotKnowStopsTheSession() async throws {
        let fake = Fake([.json(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2026-07-28"}}"#)])
        let connection = MCPConnection(transport: fake)
        await #expect(throws: MCPFailure.unknownVersion) { try await connection.connect() }
        #expect(await connection.isConnected == false)
    }

    @Test func connectingTwiceContactsTheServerOnce() async throws {
        let fake = Fake([Self.handshake, Self.initialized])
        let connection = MCPConnection(transport: fake)
        _ = try await connection.connect()
        _ = try await connection.connect()
        #expect(fake.sent.count == 2)
    }

    // MARK: Tools

    @Test func everyPageOfToolsIsRead() async throws {
        let fake = Fake([
            Self.handshake, Self.initialized,
            Self.toolsAnswer(id: 2, names: ["a", "b"], cursor: "p2"),
            Self.toolsAnswer(id: 3, names: ["c"]),
        ])
        let tools = try await MCPConnection(transport: fake).tools(serverID: "s1")
        #expect(tools.map(\.name) == ["a", "b", "c"])
        #expect(fake.sent.last?.parameters == #"{"cursor":"p2"}"#)
    }

    @Test func aCursorThatNeverMovesIsMalformed() async throws {
        let fake = Fake([
            Self.handshake, Self.initialized,
            Self.toolsAnswer(id: 2, names: ["a"], cursor: "p"),
            Self.toolsAnswer(id: 3, names: ["b"], cursor: "p"),
        ])
        await #expect(throws: MCPFailure.malformed) {
            try await MCPConnection(transport: fake).tools(serverID: "s1")
        }
    }

    @Test func theSecondToolOfOneNameIsLeftOut() async throws {
        let fake = Fake([Self.handshake, Self.initialized, Self.toolsAnswer(id: 2, names: ["a", "a", "b"])])
        #expect(try await MCPConnection(transport: fake).tools(serverID: "s1").map(\.name) == ["a", "b"])
    }

    // MARK: Calls

    @Test func anEventStreamAnswerIsReadToItsResult() async throws {
        let stream = Recorded.events([
            "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\n",
            "data: {\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"done\"}]}}\n\n",
        ])
        let fake = Fake([Self.handshake, Self.initialized, stream])
        let result = try await MCPConnection(transport: fake).call(name: "t", arguments: Self.none)
        #expect(result.text == "done")
    }

    @Test func aRequestFromTheServerIsRefusedAndTheResultStillArrives() async throws {
        let stream = Recorded.events([
            "data: {\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"sampling/createMessage\"}\n\n",
            "data: {\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"ok\"}]}}\n\n",
        ])
        let fake = Fake([Self.handshake, Self.initialized, stream])
        let result = try await MCPConnection(transport: fake).call(name: "t", arguments: Self.none)
        #expect(result.text == "ok")
        #expect(
            fake.refusals.map { String(decoding: $0, as: UTF8.self) }
                == [#"{"jsonrpc":"2.0","id":11,"error":{"code":-32601,"message":"method not found"}}"#])
    }

    /// The next call connects again, with a new session. Halo never sends the first one a second time.
    @Test func anExpiredSessionEndsTheCallAndTheNextOneConnectsAgain() async throws {
        let fake = Fake([
            Self.handshake, Self.initialized, .json("", status: 404), Self.handshake, Self.initialized,
            .json(#"{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"ok"}]}}"#),
        ])
        let connection = MCPConnection(transport: fake)
        #expect(await Self.error(of: connection) == MCPCallError(.sessionExpired, reach: .answered))
        #expect(await connection.isConnected == false)
        #expect(try await connection.call(name: "t", arguments: Self.none).text == "ok")
        #expect(
            fake.sent.map(\.method) == [
                .initialize, .initialized, .toolsCall, .initialize, .initialized, .toolsCall,
            ])
        // The second handshake carries nothing of the old session.
        #expect(fake.headersSent[3].isEmpty)
    }

    @Test func aRedirectIsAnErrorSoNoTokenReachesAnotherHost() async throws {
        let fake = Fake([.json("", status: 302, headers: ["location": "https://elsewhere.example/"])])
        await #expect(throws: MCPFailure.redirected) { try await MCPConnection(transport: fake).connect() }
    }

    @Test func a401CarriesTheSignInChallenge() async throws {
        let fake = Fake([
            .json("", status: 401, headers: ["www-authenticate": #"Bearer resource_metadata="https://a/.well-known""#])
        ])
        let connection = MCPConnection(transport: fake)
        await #expect(
            throws: MCPFailure.needsSignIn(challenge: #"Bearer resource_metadata="https://a/.well-known""#)
        ) { try await connection.connect() }
    }

    @Test func aBodyPastTheLimitStopsTheCall() async throws {
        let big = String(repeating: "x", count: MCPProtocol.answerBytes + 1)
        let fake = Fake([Self.handshake, Self.initialized, .json(big)])
        #expect(await Self.error(of: MCPConnection(transport: fake)) == MCPCallError(.tooLarge, reach: .unknown))
    }

    /// The card may say "Nothing was sent" only when it is true.
    @Test func aHandshakeThatFailsSentNoneOfTheArguments() async throws {
        let fake = Fake([.json("", status: 500)])
        #expect(
            await Self.error(of: MCPConnection(transport: fake))
                == MCPCallError(.rejected(status: 500), reach: .notSent))
        #expect(fake.sent.map(\.method) == [.initialize])
    }

    @Test func offlineBeforeTheCallSendsNothing() async throws {
        let fake = Fake([Recorded(refusal: MCPFailure.offline)])
        #expect(await Self.error(of: MCPConnection(transport: fake)) == MCPCallError(.offline, reach: .notSent))
        #expect(fake.sent.count == 1)
    }

    @Test func aCallHaloStopsWaitingForIsTakenBackOnceAndNeverSentAgain() async throws {
        let fake = Fake([
            Self.handshake, Self.initialized, Recorded(refusal: CancellationError()), .json("", status: 202),
        ])
        let connection = MCPConnection(transport: fake)
        #expect(await Self.error(of: connection) == MCPCallError(.cancelled, reach: .unknown))
        while fake.sent.count < 4 { await Task.yield() }
        #expect(fake.sent.map(\.method) == [.initialize, .initialized, .toolsCall, .cancelled])
        #expect(fake.sent.last?.parameters == #"{"requestId":2}"#)
    }

    @Test func aStreamThatEndsWithoutTheAnswerIsUnknown() async throws {
        let stream = Recorded.events(["data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\n"])
        let fake = Fake([Self.handshake, Self.initialized, stream])
        #expect(await Self.error(of: MCPConnection(transport: fake)) == MCPCallError(.dropped, reach: .unknown))
    }

    @Test func aServersOwnErrorComesBackWithItsCode() async throws {
        let fake = Fake([
            Self.handshake, Self.initialized,
            .json(#"{"jsonrpc":"2.0","id":2,"error":{"code":-32602,"message":"bad id"}}"#),
        ])
        #expect(
            await Self.error(of: MCPConnection(transport: fake))
                == MCPCallError(.server(code: -32602, message: "bad id"), reach: .answered))
    }

    @Test func anAnswerToAnotherRequestIsNotTheResult() async throws {
        let fake = Fake([
            Self.handshake, Self.initialized,
            .json(#"{"jsonrpc":"2.0","id":9,"result":{"content":[{"type":"text","text":"other"}]}}"#),
        ])
        #expect(await Self.error(of: MCPConnection(transport: fake)) == MCPCallError(.malformed, reach: .unknown))
    }

    @Test func closingEndsTheSessionOnceAndNothingRunsAfterIt() async throws {
        let fake = Fake([Self.handshake, Self.initialized])
        let connection = MCPConnection(transport: fake)
        _ = try await connection.connect()
        await connection.close()
        #expect(fake.closes.map { $0["Mcp-Session-Id"] } == ["abc"])
        await #expect(throws: MCPFailure.cancelled) { try await connection.connect() }
    }

    /// Offline, or Remove, while the handshake runs. This transport goes on answering, so only the connection stands
    /// between the closed session and the arguments.
    @Test(arguments: [1, 2]) func closingDuringTheHandshakeSendsNoArguments(message: Int) async throws {
        let box = Mutex<MCPConnection?>(nil)
        let fake = Fake([
            Self.handshake, Self.initialized,
            .json(#"{"jsonrpc":"2.0","id":2,"result":{"content":[]}}"#),
        ]) { number in
            if number == message { await box.withLock { $0 }?.close() }
        }
        let connection = MCPConnection(transport: fake)
        box.withLock { $0 = connection }
        #expect(await Self.error(of: connection) == MCPCallError(.cancelled, reach: .notSent))
        #expect(!fake.sent.map(\.method).contains(.toolsCall))
        // The session that the server made meanwhile is ended there.
        #expect(fake.closes.last?["Mcp-Session-Id"] == "abc")
        #expect(await !connection.isConnected)
    }

    @Test func closingBetweenTwoPagesAsksForNoMore() async throws {
        let box = Mutex<MCPConnection?>(nil)
        let fake = Fake([
            Self.handshake, Self.initialized, Self.toolsAnswer(id: 2, names: ["a"], cursor: "p2"),
            Self.toolsAnswer(id: 3, names: ["b"]),
        ]) { number in
            if number == 3 { await box.withLock { $0 }?.close() }
        }
        let connection = MCPConnection(transport: fake)
        box.withLock { $0 = connection }
        await #expect(throws: MCPFailure.cancelled) { try await connection.tools(serverID: "s1") }
        #expect(fake.sent.count == 3)
    }
}
