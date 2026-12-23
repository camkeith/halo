#if DEBUG
    import Foundation
    import HaloCore
    import HaloModels
    import Network
    import Synchronization
    import Testing

    @testable import Halo

    /// Signing in with the browser, over made-up servers and a stand-in for the browser (add-agent-tools D12, task 6.1).
    /// Only the callback uses a socket, and that is 127.0.0.1.
    @MainActor @Suite(.timeLimit(.minutes(2)), .serialized) struct MCPSignInTests {
        /// Answers by host and path.
        private nonisolated final class Web: URLProtocol, @unchecked Sendable {
            struct Answer: Sendable {
                var status = 200
                var json: String
            }

            static let answers = Mutex<[String: Answer]>([:])
            static let requests = Mutex<[(address: String, body: String)]>([])
            /// Addresses whose answers wait for `release`, with those that wait now.
            static let held = Mutex<[String: [@Sendable () -> Void]]>([:])

            static func hold(_ address: String) { held.withLock { $0[address] = [] } }
            static func release(_ address: String) {
                for answer in held.withLock({ $0.removeValue(forKey: address) }) ?? [] { answer() }
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                guard let url = request.url else { return }
                var body = Data()
                if let stream = request.httpBodyStream {
                    stream.open()
                    var buffer = [UInt8](repeating: 0, count: 4_096)
                    while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                        body += buffer[..<count]
                    }
                    stream.close()
                }
                let address = url.absoluteString
                Self.requests.withLock { $0.append((address, String(decoding: body, as: UTF8.self))) }
                let waits = Self.held.withLock { held in
                    held[address]?.append { self.answer(url, address) }
                    return held[address] != nil
                }
                if !waits { answer(url, address) }
            }

            private func answer(_ url: URL, _ address: String) {
                let answer = Self.answers.withLock { $0[address] } ?? Answer(status: 404, json: "")
                guard
                    let response = HTTPURLResponse(
                        url: url, statusCode: answer.status, httpVersion: nil, headerFields: [:])
                else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(answer.json.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        /// Two made-up hosts: the server and the one that signs people in.
        @MainActor private final class World {
            let id = UUID().uuidString.lowercased()
            var server: String { "https://mcp-\(id).invalid/v1" }
            var issuer: String { "https://auth-\(id).invalid" }
            let network: ModelEgressSettings
            private let suite = "halo-mcp-signin-\(UUID().uuidString)"
            let opened = Mutex<[URL]>([])

            init(resource: String? = nil, registers: Bool = true) {
                network = ModelEgressSettings(defaults: UserDefaults(suiteName: suite) ?? .standard)
                let server = server
                let issuer = issuer
                set(
                    "https://mcp-\(id).invalid/.well-known/oauth-protected-resource/v1",
                    #"{"resource":"\#(resource ?? server)","authorization_servers":["\#(issuer)"],"scopes_supported":["read"]}"#
                )
                let registration = registers ? #""registration_endpoint":"\#(issuer)/register","# : ""
                set(
                    "\(issuer)/.well-known/oauth-authorization-server",
                    #"{"issuer":"\#(issuer)","authorization_endpoint":"\#(issuer)/authorize","#
                        + #""token_endpoint":"\#(issuer)/token",\#(registration)"#
                        + #""code_challenge_methods_supported":["S256"]}"#)
                set("\(issuer)/register", #"{"client_id":"client-1"}"#)
                set(
                    "\(issuer)/token",
                    #"{"access_token":"a1","refresh_token":"r1","expires_in":3600,"token_type":"bearer"}"#)
            }

            func set(_ address: String, _ json: String, status: Int = 200) {
                Web.answers.withLock { $0[address] = .init(status: status, json: json) }
            }

            func requests(_ part: String) -> [String] {
                Web.requests.withLock { $0 }.filter { $0.address.contains(id) && $0.address.contains(part) }.map(\.body)
            }

            /// `browser` gets the page Halo opened.
            func signIn(
                wait: Duration = .seconds(60), browser: @escaping @Sendable (URL) async -> Void = { _ in }
            ) -> MCPSignIn {
                MCPSignIn(
                    egress: network.policy,
                    open: { url in
                        self.opened.withLock { $0.append(url) }
                        Task { await browser(url) }
                        return true
                    },
                    configuration: {
                        let configuration = MCPHTTPTransport.configuration(seconds: MCPSignIn.seconds)
                        configuration.protocolClasses = [Web.self]
                        return configuration
                    }, wait: wait, now: { Date(timeIntervalSince1970: 1_000) })
            }
        }

        private nonisolated static func items(_ url: URL) -> [String: String] {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
        }

        /// Asks the local address for `path`, as a browser would, and gives back the answer. Empty when it is closed.
        @discardableResult private nonisolated static func visit(_ redirect: String, _ path: String) async -> String {
            guard let port = URLComponents(string: redirect)?.port.flatMap({ NWEndpoint.Port(rawValue: UInt16($0)) })
            else { return "" }
            let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
            defer { connection.cancel() }
            return await withCheckedContinuation { continuation in
                let once = Mutex<CheckedContinuation<String, Never>?>(continuation)
                let finish: @Sendable (String) -> Void = { text in once.withLock { $0.take() }?.resume(returning: text)
                }
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        connection.send(
                            content: Data("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8),
                            completion: .contentProcessed { _ in })
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { data, _, _, _ in
                            finish(String(decoding: data ?? Data(), as: UTF8.self))
                        }
                    case .failed, .waiting, .cancelled: finish("")
                    default: break
                    }
                }
                connection.start(queue: .global())
            }
        }

        private nonisolated static func back(_ url: URL, state: String? = nil, code: String = "c1") async -> String {
            let items = items(url)
            return await visit(
                items["redirect_uri"] ?? "", "/callback?code=\(code)&state=\(state ?? items["state"] ?? "")")
        }

        @Test func theOwnerSignsInAndTheTokensComeFromTheRightPlace() async throws {
            let world = World()
            let pages = Mutex<[String]>([])
            let signIn = world.signIn { url in
                let page = await Self.back(url)
                pages.withLock { $0.append(page) }
            }
            let plan = try await signIn.plan(server: world.server, challenge: nil)
            #expect(plan.host == "auth-\(world.id).invalid" && !plan.needsClientID)
            // Reading about the sign-in opens nothing and registers nothing.
            #expect(world.opened.withLock { $0.isEmpty } && world.requests("/register").isEmpty)

            let session = try await signIn.signIn(plan)
            #expect(session.tokens.access == "a1" && session.tokens.refresh == "r1")
            #expect(session.tokens.expires == Date(timeIntervalSince1970: 4_600))
            #expect(session.tokenEndpoint == "\(world.issuer)/token" && session.resource == world.server)
            let opened = try #require(world.opened.withLock { $0 }.first)
            #expect(world.opened.withLock { $0.count } == 1)
            let items = Self.items(opened)
            #expect(items["client_id"] == "client-1" && items["scope"] == "read")
            #expect(items["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
            let exchange = try #require(world.requests("/token").first)
            #expect(exchange.contains("code=c1") && exchange.contains("code_verifier="))
            try await mcpWait { pages.withLock { $0.count } == 1 }
            #expect(pages.withLock { $0 }.first?.contains("Done. Go back to Halo.") == true)
            // The local address is closed afterwards, so the same answer cannot be used again.
            #expect(await Self.back(opened).isEmpty)
            #expect(world.requests("/token").count == 1)
        }

        /// Any page can guess the port. It gets nothing, and it does not end the sign-in either.
        @Test func anAnswerHaloDidNotAskForIsRefusedAndTheRightOneStillWorks() async throws {
            let world = World()
            let refused = Mutex<[String]>([])
            let signIn = world.signIn { url in
                let redirect = Self.items(url)["redirect_uri"] ?? ""
                for page in [
                    await Self.visit(redirect, "/favicon.ico"), await Self.back(url, state: "guess", code: "evil"),
                    await Self.visit(redirect, "/callback?code=evil"),
                ] { refused.withLock { $0.append(page) } }
                _ = await Self.back(url)
            }
            let session = try await signIn.signIn(try await signIn.plan(server: world.server, challenge: nil))
            #expect(session.tokens.access == "a1")
            #expect(refused.withLock { $0 }.map { $0.hasPrefix("HTTP/1.1 404") } == [true, true, true])
            #expect(world.requests("/token").allSatisfy { !$0.contains("evil") })
        }

        @Test func aServerThatSaysNoEndsTheSignIn() async throws {
            let world = World()
            let signIn = world.signIn { url in
                let items = Self.items(url)
                await Self.visit(
                    items["redirect_uri"] ?? "", "/callback?error=access_denied&state=\(items["state"] ?? "")")
            }
            let plan = try await signIn.plan(server: world.server, challenge: nil)
            await #expect(throws: MCPSignInFlow.Refusal.refused("access_denied")) { try await signIn.signIn(plan) }
            #expect(world.requests("/token").isEmpty)
        }

        @Test func metadataThatSpeaksForAnotherServerIsRefused() async {
            let world = World(resource: "https://another.invalid/v1")
            await #expect(throws: MCPSignInFlow.Refusal.foreignOrigin) {
                try await world.signIn().plan(server: world.server, challenge: nil)
            }
            await #expect(throws: MCPSignInFlow.Refusal.foreignOrigin) {
                try await world.signIn().plan(
                    server: world.server, challenge: #"Bearer resource_metadata="https://another.invalid/x""#)
            }
            #expect(world.requests("https://auth-").isEmpty)
        }

        @Test func aServerThatRegistersNobodyNeedsAClientID() async throws {
            let world = World(registers: false)
            let signIn = world.signIn { _ = await Self.back($0) }
            let plan = try await signIn.plan(server: world.server, challenge: nil)
            #expect(plan.needsClientID)
            await #expect(throws: MCPSignInFlow.Refusal.needsClientID) { try await signIn.signIn(plan) }
            #expect(world.opened.withLock { $0.isEmpty })
            #expect(try await signIn.signIn(plan, clientID: "mine").client.id == "mine")
        }

        @Test func nobodyComesBack() async throws {
            let world = World()
            let signIn = world.signIn(wait: .milliseconds(100))
            let plan = try await signIn.plan(server: world.server, challenge: nil)
            await #expect(throws: MCPSignInFlow.Refusal.timedOut) { try await signIn.signIn(plan) }
        }

        @Test func offlineAndCancelEndAWaitingSignIn() async throws {
            for cancels in [true, false] {
                let world = World()
                let signIn = world.signIn()
                let plan = try await signIn.plan(server: world.server, challenge: nil)
                let running = Task { try await signIn.signIn(plan) }
                try await mcpWait { world.opened.withLock { $0.count } == 1 }
                if cancels { running.cancel() } else { world.network.setOffline(true) }
                do {
                    _ = try await running.value
                    Issue.record("It signed in")
                } catch {
                    #expect(cancels ? error is CancellationError : error as? MCPFailure == .offline)
                }
                // The local address is closed.
                let opened = try #require(world.opened.withLock { $0 }.first)
                #expect(await Self.back(opened).isEmpty)
            }
        }

        @Test func aRefreshGoesToTheAddressOfTheSignInAndKeepsTheOldTokenWhenNoneComes() async throws {
            let world = World()
            let session = MCPSecret.Session(
                tokens: .init(access: "a0", refresh: "r0", expires: Date(timeIntervalSince1970: 900)),
                client: .init(id: "client-1"), tokenEndpoint: "\(world.issuer)/token", resource: world.server)
            world.set("\(world.issuer)/token", #"{"access_token":"a2"}"#)
            let renewed = try await world.signIn().refresh(session)
            #expect(renewed.tokens == .init(access: "a2", refresh: "r0"))
            #expect(world.requests("/token").first?.contains("refresh_token=r0") == true)

            world.set("\(world.issuer)/token", #"{"error":"invalid_grant"}"#, status: 400)
            await #expect(throws: MCPSignInFlow.Refusal.refused("invalid_grant")) {
                try await world.signIn().refresh(session)
            }
            // A server that is down has not refused anything, so the sign-in is not thrown away.
            world.set("\(world.issuer)/token", "", status: 503)
            await #expect(throws: MCPFailure.rejected(status: 503)) { try await world.signIn().refresh(session) }
        }

        // MARK: In use

        private func stale(_ world: World, refresh: String? = "r0") -> MCPSecret {
            .session(
                .init(
                    tokens: .init(access: "a0", refresh: refresh, expires: Date(timeIntervalSince1970: 900)),
                    client: .init(id: "client-1"), tokenEndpoint: "\(world.issuer)/token", resource: world.server))
        }

        /// A server may take each refresh token only once, so two calls at the same time make one request.
        @Test func twoCallsAtOnceRefreshOnce() async throws {
            let world = World()
            let fixture = try await MCPFixture(signIn: world.signIn())
            let id = try await fixture.add()
            try fixture.secrets.save(stale(world), server: id)
            fixture.server.state.withLock { $0.token = "a1" }
            async let one: Void = fixture.tools.use(id) { _ in }
            async let two: Void = fixture.tools.use(id) { _ in }
            _ = try await (one, two)
            #expect(world.requests("/token").count == 1)
            guard case .session(let kept)? = fixture.secrets.all[id] else { return #expect(Bool(false), "no session") }
            #expect(kept.tokens.access == "a1" && kept.tokens.refresh == "r1")
            await fixture.close()
        }

        enum Act: CaseIterable, Sendable { case signOut, remove, signInAsSomeoneElse }
        enum Wait: CaseIterable, Sendable {
            /// The token is renewed.
            case refresh
            /// The server is about to refuse the token, after which Halo would renew it.
            case handshake
            /// The token was renewed, and the server is about to take it.
            case handshakeAfterRefresh
        }

        /// What the owner does while Halo waits for a server must hold when the server answers.
        @Test(arguments: Act.allCases, Wait.allCases)
        func whatTheOwnerDidMeanwhileHolds(act: Act, wait: Wait) async throws {
            let world = World()
            let fixture = try await MCPFixture(signIn: world.signIn())
            let id = try await fixture.add()
            let fresh = MCPSecret.Session(
                tokens: .init(access: "a0", refresh: "r0", expires: Date(timeIntervalSince1970: 9_000)),
                client: .init(id: "client-1"), tokenEndpoint: "\(world.issuer)/token", resource: world.server)
            try fixture.secrets.save(wait == .handshake ? .session(fresh) : stale(world), server: id)
            fixture.server.state.withLock { $0.refuses = ["a0"] }
            await fixture.tools.open(fixture.store)
            let handshakes = fixture.server.methods.filter { $0 == .initialize }.count
            if wait == .refresh { Web.hold("\(world.issuer)/token") } else { fixture.server.handshakes.close() }

            var used = false
            let running = Task { try await fixture.tools.use(id) { _ in used = true } }
            try await mcpWait {
                wait == .refresh
                    ? world.requests("/token").count == 1
                    : fixture.server.methods.filter { $0 == .initialize }.count > handshakes
            }
            var other = fresh
            other.tokens = .init(access: "b1", refresh: "s1", expires: Date(timeIntervalSince1970: 9_000))
            let acting = Task { [other] in
                switch act {
                case .signOut: fixture.tools.signOut(id)
                case .remove: _ = await fixture.tools.remove(id)
                case .signInAsSomeoneElse: _ = await fixture.tools.finishSignIn(id, session: other)
                }
            }
            try await mcpWait {
                act == .signInAsSomeoneElse
                    ? fixture.secrets.all[id] == .session(other) : fixture.secrets.all.isEmpty
            }
            Web.release("\(world.issuer)/token")
            fixture.server.handshakes.open()
            await acting.value
            await #expect(throws: MCPFailure.cancelled) { try await running.value }

            #expect(!used)
            #expect(fixture.secrets.all == (act == .signInAsSomeoneElse ? [id: .session(other)] : [:]))
            // The refused token was not renewed behind the owner's back.
            #expect(world.requests("/token").count == (wait == .handshake ? 0 : 1))
            switch act {
            case .signOut: #expect(fixture.tools.status(of: id) == .signedOut)
            case .remove: #expect(fixture.tools.entries.isEmpty)
            case .signInAsSomeoneElse:
                #expect(fixture.tools.status(of: id) == .idle && fixture.tools.signedIn == [id])
            }
            await fixture.close()
        }

        @Test func aRefreshThatFailsAsksTheOwnerToSignInAgain() async throws {
            let world = World()
            world.set("\(world.issuer)/token", #"{"error":"invalid_grant"}"#, status: 400)
            let fixture = try await MCPFixture(signIn: world.signIn())
            let id = try await fixture.add()
            try fixture.secrets.save(stale(world), server: id)
            await fixture.tools.open(fixture.store)
            #expect(fixture.tools.signedIn == [id])
            let before = fixture.server.methods.count
            await #expect(throws: MCPFailure.needsSignIn(challenge: nil)) { try await fixture.tools.use(id) { _ in } }
            #expect(fixture.tools.status(of: id) == .signedOut)
            #expect(fixture.server.methods.count == before)
            await fixture.close()
        }
    }
#endif
