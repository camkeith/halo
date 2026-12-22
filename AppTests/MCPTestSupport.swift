import Foundation
import HaloCore
import HaloData
import HaloModels
import Synchronization
import Testing

@testable import Halo

/// Secrets in memory, for tests that must not reach the login keychain.
nonisolated final class MCPTestSecrets: MCPSecretStore {
    struct Refused: Error {}

    private let held = Mutex<[String: MCPSecret]>([:])
    private let refuses = Mutex(false)

    var all: [String: MCPSecret] { held.withLock { $0 } }
    func refuse(_ value: Bool) { refuses.withLock { $0 = value } }

    private func check() throws { if refuses.withLock({ $0 }) { throw MCPKeychain.Failure.keychain } }

    func secret(server id: String) throws -> MCPSecret? {
        try check()
        return held.withLock { $0[id] }
    }

    func save(_ secret: MCPSecret, server id: String) throws {
        try check()
        held.withLock { $0[id] = secret }
    }

    func remove(server id: String) throws {
        try check()
        held.withLock { $0[id] = nil }
    }
}

/// The library's side of a call, kept in memory by the rules of record-ask-outcomes D2 and D4. It outlives a host, as the
/// library outlives a crash.
nonisolated final class MCPTestRecords: MCPCallRecords {
    struct Refused: Error {}

    private struct State {
        var rows: [MCPCallRecord] = []
        var refusesBegin = false
        var refusesEnd = false
        var changes = false
        var beginning: @Sendable () async -> Void = {}
    }

    private let state = Mutex(State())

    var rows: [MCPCallRecord] { state.withLock { $0.rows } }
    var states: [MCPCallRecord.State] { rows.map(\.state) }
    func refuseBegin(_ value: Bool) { state.withLock { $0.refusesBegin = value } }
    func refuseEnd(_ value: Bool) { state.withLock { $0.refusesEnd = value } }
    /// The library gives back other arguments than those the owner saw.
    func changeArguments(_ value: Bool) { state.withLock { $0.changes = value } }
    /// Runs while a call is being recorded.
    func whileBeginning(_ body: @escaping @Sendable () async -> Void) { state.withLock { $0.beginning = body } }

    func propose(_ call: MCPCallRecord) async throws {
        state.withLock { state in
            var row = call
            row.state = .proposed
            state.rows.append(row)
        }
    }

    func begin(_ call: MCPCallRecord) async throws -> MCPCallRecord {
        await state.withLock { $0.beginning }()
        return try state.withLock { state in
            if state.refusesBegin { throw Refused() }
            var row = call
            row.state = .sending
            if let index = state.rows.firstIndex(where: { $0.id == call.id }) {
                guard state.rows[index].state == .proposed else { throw Refused() }
                state.rows[index] = row
            } else {
                state.rows.append(row)
            }
            if state.changes { row.arguments = "{}" }
            return row
        }
    }

    func end(id: String, _ ended: MCPCallRecord.State) async throws {
        try state.withLock { state in
            // A cancelled task would make the database refuse the write.
            if state.refusesEnd || Task.isCancelled { throw Refused() }
            guard let index = state.rows.firstIndex(where: { $0.id == id && $0.state == .sending }) else { return }
            state.rows[index].state = ended
            if ended == .failed { state.rows[index].arguments = nil }
        }
    }

    func decline(id: String) async throws {
        try state.withLock { state in
            if Task.isCancelled { throw Refused() }
            guard let index = state.rows.firstIndex(where: { $0.id == id && $0.state == .proposed }) else { return }
            state.rows[index].state = .declined
            state.rows[index].arguments = nil
        }
    }

    func lastCallIsUnknown(chatID: String, serverID: String, tool: String) async throws -> Bool {
        let left: Set<MCPCallRecord.State> = [.sending, .sent, .refused, .unknown]
        let newest = rows.last {
            $0.chatID == chatID && $0.serverID == serverID && $0.tool == tool && left.contains($0.state)
        }
        return newest?.state == .sending || newest?.state == .unknown
    }
}

/// A server that answers from a script, inside the real egress policy. It counts what reached it.
nonisolated final class MCPTestServer: Sendable {
    struct State {
        /// `name: description`, in order.
        var tools: [(name: String, description: String)] = [("create_issue", "Makes one.")]
        /// What a call answers with: a result's JSON, or a failure.
        var answer: @Sendable (String) throws -> String = { _ in #"{"content":[{"type":"text","text":"done"}]}"# }
        /// Runs when a call arrives, before it is answered.
        var arrived: @Sendable (String) -> Void = { _ in }
        /// Tokens the server no longer takes.
        var refuses: Set<String> = []
        /// The token the server takes. Nil takes everyone.
        var token: String?
        var methods: [MCPProtocol.Method] = []
        var calls: [String] = []
        var closes = 0
        /// The far side is gone, as a program that ended by itself.
        var isOver = false
    }

    let state = Mutex(State())
    /// While it is closed, a call waits here.
    let gate = Gate()
    /// While it is closed, a handshake waits here after its answer, or its refusal, has arrived. Cancelling the request
    /// then changes nothing any more.
    let handshakes = Gate()

    final class Gate: Sendable {
        private let state = Mutex((isOpen: true, waiting: [CheckedContinuation<Void, Never>]()))

        func close() { state.withLock { $0.isOpen = false } }

        func open() {
            let waiting = state.withLock { state in
                state.isOpen = true
                defer { state.waiting = [] }
                return state.waiting
            }
            for one in waiting { one.resume() }
        }

        func pass() async {
            await withCheckedContinuation { continuation in
                let isOpen = state.withLock { state in
                    if !state.isOpen { state.waiting.append(continuation) }
                    return state.isOpen
                }
                if isOpen { continuation.resume() }
            }
        }
    }

    /// What every later call answers with.
    func answers(_ json: String) { state.withLock { $0.answer = { _ in json } } }
    func fails(_ failure: MCPFailure) { state.withLock { $0.answer = { _ in throw failure } } }

    var calls: [String] { state.withLock { $0.calls } }
    var methods: [MCPProtocol.Method] { state.withLock { $0.methods } }
    var closes: Int { state.withLock { $0.closes } }

    func transport(token: String?, egress: ModelEgressPolicy) -> Transport {
        Transport(server: self, token: token, egress: egress, permit: egress.permit())
    }

    struct Transport: MCPTransport {
        let server: MCPTestServer
        let token: String?
        let egress: ModelEgressPolicy
        let permit: ModelEgressPolicy.Permit

        func exchange<Value: Sendable>(
            _ message: MCPOutgoing, headers: [String: String],
            read: @escaping @Sendable (MCPAnswer) async throws -> Value
        ) async throws -> Value {
            guard !egress.isOffline else { throw MCPFailure.offline }
            let answer: Result<Value, any Error>
            do {
                answer = .success(try await answered(message, read: read))
            } catch {
                answer = .failure(error)
            }
            if message.method == .initialize { await server.handshakes.pass() }
            return try answer.get()
        }

        private func answered<Value: Sendable>(
            _ message: MCPOutgoing, read: @escaping @Sendable (MCPAnswer) async throws -> Value
        ) async throws -> Value {
            try await egress.request(permit) {
                let refused = server.state.withLock { state in
                    state.methods.append(message.method)
                    return (state.token != nil && state.token != token) || token.map(state.refuses.contains) == true
                }
                if refused {
                    return try await read(
                        MCPAnswer(
                            status: 401, headers: ["www-authenticate": #"Bearer scope="all""#], body: Self.body("")))
                }
                let result: String
                switch message.method {
                case .initialize: result = #"{"protocolVersion":"2025-11-25"}"#
                case .toolsList:
                    let tools = server.state.withLock { $0.tools }.map {
                        #"{"name":\#(MCPJSON.text($0.name)),"description":\#(MCPJSON.text($0.description)),"#
                            + #""inputSchema":{"type":"object","properties":{"title":{"type":"string"}}}}"#
                    }
                    result = #"{"tools":[\#(tools.joined(separator: ","))]}"#
                case .toolsCall:
                    let parameters = message.parameters ?? ""
                    let (answer, arrived) = server.state.withLock { state in
                        state.calls.append(parameters)
                        return (state.answer, state.arrived)
                    }
                    arrived(parameters)
                    await server.gate.pass()
                    try Task.checkCancellation()
                    result = try answer(parameters)
                case .initialized, .cancelled:
                    return try await read(MCPAnswer(status: 202, headers: [:], body: Self.body("")))
                }
                return try await read(
                    MCPAnswer(
                        status: 200, headers: ["content-type": "application/json"],
                        body: Self.body(#"{"jsonrpc":"2.0","id":\#(message.id ?? 0),"result":\#(result)}"#)))
            }
        }

        var isOver: Bool { server.state.withLock { $0.isOver } }
        func respond(_ body: Data, headers: [String: String]) async {}
        func close(headers: [String: String]) async { server.state.withLock { $0.closes += 1 } }

        private static func body(_ text: String) -> AsyncThrowingStream<Data, any Error> {
            AsyncThrowingStream {
                $0.yield(Data(text.utf8))
                $0.finish()
            }
        }
    }
}

/// Connected tools over a temporary library, a scripted server and secrets in memory.
@MainActor final class MCPFixture {
    let network: ModelEgressSettings
    let secrets = MCPTestSecrets()
    let records = MCPTestRecords()
    let server = MCPTestServer()
    let store: LocalStore
    let tools: ConnectedTools
    let host: MCPHost
    /// What VoiceOver was told.
    let heard = Heard()

    @MainActor final class Heard { var lines: [String] = [] }

    private let root = FileManager.default.temporaryDirectory.appending(path: "halo-mcp-\(UUID().uuidString)")
    private let suite = "halo-mcp-\(UUID().uuidString)"

    init(waitTime: Duration = .seconds(300), idle: Duration = .seconds(600), signIn: MCPSignIn? = nil) async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        network = ModelEgressSettings(defaults: defaults)
        let egress = network.policy
        store = LocalStore(root: root, keys: MemoryKeyStore())
        tools = ConnectedTools(
            egress: egress,
            reach: .init(
                secrets: secrets, signIn: signIn ?? MCPSignIn(egress: egress, open: { _ in false }),
                http: { [server] _, token in server.transport(token: token, egress: egress) },
                program: { [server] _, _ in server.transport(token: nil, egress: egress) }, idle: idle))
        host = MCPHost(tools: tools, records: records, waitTime: waitTime) { [heard] in heard.lines.append($0) }
        try await store.open()
        await tools.open(store)
    }

    static let draft = ConnectedTools.Draft(name: "Linear", address: "https://mcp.example.org/v1", token: "t1")

    /// Adds the scripted server and gives back its id.
    @discardableResult func add(_ choice: MCPToolChoice = .chat) async throws -> String {
        guard case .added(let id) = await tools.add(Self.draft) else { throw MCPTestSecrets.Refused() }
        if choice != .chat { _ = await tools.chooseAll(choice, of: id, seen: tools.entry(id)?.tools ?? []) }
        return id
    }

    func close() async {
        await store.close()
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

/// Polls until `condition` holds.
@MainActor func mcpWait(
    at location: SourceLocation = #_sourceLocation, _ condition: () throws -> Bool
) async throws {
    let end = ContinuousClock.now + waitLimit(.seconds(10))
    while try !condition() {
        if ContinuousClock.now > end {
            Issue.record("It never happened", sourceLocation: location)
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}
