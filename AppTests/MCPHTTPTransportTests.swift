#if DEBUG
    import Foundation
    import HaloCore
    import HaloModels
    import Synchronization
    import Testing

    @testable import Halo

    /// Halo's messages over HTTPS: what goes out, where it may go, and what is true when it ends early (add-agent-tools
    /// D12, task 5.3). Every request is answered by a `URLProtocol`, so none reaches a network.
    @MainActor @Suite struct MCPHTTPTransportTests {
        private nonisolated struct Seen: Sendable {
            var request: URLRequest
            var body: String
        }

        /// The path says how the fixture answers.
        private nonisolated final class Fixture: URLProtocol, @unchecked Sendable {
            static let seen = Mutex<[String: [Seen]]>([:])

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            private static func body(of request: URLRequest) -> String {
                guard let stream = request.httpBodyStream else {
                    return String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                }
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4_096)
                while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                    data += buffer[..<count]
                }
                return String(decoding: data, as: UTF8.self)
            }

            override func startLoading() {
                guard let url = request.url, let host = url.host else { return }
                let seen = Seen(request: request, body: Self.body(of: request))
                Self.seen.withLock { $0[host, default: []].append(seen) }
                let path = url.lastPathComponent
                if let code = Int(path), code < 0 {
                    client?.urlProtocol(self, didFailWithError: URLError(URLError.Code(rawValue: code)))
                    return
                }
                if path == "held" { return }
                var headers = ["Content-Type": "application/json", "Mcp-Session-Id": "s1"]
                if path == "302" { headers["Location"] = "https://elsewhere.invalid/" }
                if path == "401" { headers["WWW-Authenticate"] = "Bearer scope=\"a\"" }
                if path == "stream" { headers["Content-Type"] = "text/event-stream" }
                guard
                    let response = HTTPURLResponse(
                        url: url, statusCode: Int(path) ?? 200, httpVersion: nil, headerFields: headers)
                else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                switch path {
                case "stream":
                    // The stream stays open after the answer, as some servers leave it.
                    client?.urlProtocol(
                        self, didLoad: Data("data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"a\":1}}\n\n".utf8))
                    return
                case "half":
                    client?.urlProtocol(self, didLoad: Data("{\"jsonrpc\"".utf8))
                    return
                case "large":
                    client?.urlProtocol(self, didLoad: Data(repeating: 32, count: MCPProtocol.toolListBytes + 1))
                default: client?.urlProtocol(self, didLoad: Data("{}".utf8))
                }
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        @MainActor private final class Server {
            let network: ModelEgressSettings
            let host = "mcp-\(UUID().uuidString.lowercased()).invalid"
            private let suite = "halo-mcp-http-\(UUID().uuidString)"

            init() { network = ModelEgressSettings(defaults: UserDefaults(suiteName: suite) ?? .standard) }

            func transport(_ path: String, token: String? = "secret-token") -> MCPHTTPTransport {
                MCPHTTPTransport(
                    address: URL(string: "https://\(host)/\(path)")!, token: token, egress: network.policy,
                    configuration: {
                        let configuration = MCPHTTPTransport.configuration()
                        configuration.protocolClasses = [Fixture.self]
                        return configuration
                    })
            }

            var seen: [Seen] { Fixture.seen.withLock { $0[host] ?? [] } }

            func close() {
                Fixture.seen.withLock { $0[host] = nil }
                UserDefaults.standard.removePersistentDomain(forName: suite)
            }
        }

        /// The failure of one message.
        private func failure(_ transport: MCPHTTPTransport) async -> MCPFailure? {
            do {
                try await transport.exchange(.initialize(), headers: [:]) { answer in
                    for try await _ in answer.body {}
                }
                return nil
            } catch {
                return error as? MCPFailure
            }
        }

        @Test func aMessageCarriesTheTokenAndTheSessionAndNothingElseOfHalos() async throws {
            let server = Server()
            defer { server.close() }
            let answer = try await server.transport("mcp").exchange(
                .initialize(), headers: ["Mcp-Session-Id": "s0", "MCP-Protocol-Version": "2025-11-25"]
            ) { answer in (answer.status, answer.headers["mcp-session-id"]) }
            #expect(answer.0 == 200 && answer.1 == "s1")
            let seen = try #require(server.seen.first)
            #expect(server.seen.count == 1)
            #expect(seen.request.httpMethod == "POST")
            #expect(seen.body == String(decoding: MCPOutgoing.initialize().body, as: UTF8.self))
            #expect(seen.request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token")
            #expect(seen.request.value(forHTTPHeaderField: "Mcp-Session-Id") == "s0")
            #expect(seen.request.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2025-11-25")
            #expect(seen.request.value(forHTTPHeaderField: "Accept") == "application/json, text/event-stream")
            #expect(seen.request.value(forHTTPHeaderField: "Cookie") == nil)
        }

        @Test func withoutATokenThereIsNoAuthorization() async throws {
            let server = Server()
            defer { server.close() }
            #expect(await failure(server.transport("mcp", token: nil)) == nil)
            #expect(server.seen.first?.request.value(forHTTPHeaderField: "Authorization") == nil)
        }

        /// The connection reads the status and the headers, whatever the status is.
        @Test(arguments: [302, 401, 404, 500]) func everyStatusReachesTheConnection(status: Int) async throws {
            let server = Server()
            defer { server.close() }
            let answer = try await server.transport(String(status)).exchange(.initialize(), headers: [:]) {
                ($0.status, $0.headers["www-authenticate"])
            }
            #expect(answer.0 == status)
            #expect(answer.1 == (status == 401 ? "Bearer scope=\"a\"" : nil))
            // A redirect was not followed.
            #expect(server.seen.count == 1)
        }

        /// The answer is taken as it arrives: this stream never ends.
        @Test(.timeLimit(.minutes(1))) func anOpenStreamGivesItsAnswerAtOnce() async throws {
            let server = Server()
            defer { server.close() }
            let connection = MCPConnection(transport: server.transport("stream"))
            // The result has no version, which shows that it was read.
            await #expect(throws: MCPFailure.malformed) { try await connection.connect() }
        }

        @Test func aBodyPastTheLimitEndsTheRequest() async {
            let server = Server()
            defer { server.close() }
            #expect(await failure(server.transport("large")) == .tooLarge)
        }

        @Test func offlineBeforeAMessageSendsNothing() async {
            let server = Server()
            defer { server.close() }
            let transport = server.transport("mcp")
            server.network.setOffline(true)
            #expect(await failure(transport) == .offline)
            // The session is over for good, also after Offline is off again, and still nothing left.
            server.network.setOffline(false)
            #expect(await failure(transport) == .notReached)
            #expect(server.seen.isEmpty)
        }

        @Test(.timeLimit(.minutes(1)), arguments: ["held", "half"])
        func offlineDuringAMessageEndsIt(path: String) async throws {
            let server = Server()
            defer { server.close() }
            let transport = server.transport(path)
            let running = Task { await failure(transport) }
            try await mcpWait { server.seen.count == 1 }
            server.network.setOffline(true)
            // It left, so nothing may say that it did not.
            #expect(await running.value == .cancelled)
        }

        @Test func onlyAConnectionThatWasNeverMadeCountsAsNotReached() async {
            let server = Server()
            defer { server.close() }
            let expected: [(URLError.Code, MCPFailure)] = [
                (.cannotFindHost, .notReached), (.cannotConnectToHost, .notReached),
                (.notConnectedToInternet, .notReached), (.serverCertificateUntrusted, .notReached),
                (.networkConnectionLost, .dropped), (.badServerResponse, .dropped), (.timedOut, .timedOut),
            ]
            for (code, failure) in expected {
                #expect(await self.failure(server.transport(String(code.rawValue))) == failure)
            }
        }

        @Test func closingEndsTheSessionOnTheServer() async {
            let server = Server()
            defer { server.close() }
            await server.transport("mcp").close(headers: [:])
            #expect(server.seen.isEmpty)
            let transport = server.transport("mcp")
            await transport.close(headers: ["Mcp-Session-Id": "s1"])
            #expect(server.seen.map(\.request.httpMethod) == ["DELETE"])
            // And nothing can follow it.
            #expect(await failure(transport) == .notReached)
            #expect(server.seen.count == 1)
        }

        @Test func theLimitsAreThoseOfTheDesign() {
            let configuration = MCPHTTPTransport.configuration()
            #expect(configuration.timeoutIntervalForResource == 60 && configuration.timeoutIntervalForRequest == 60)
            #expect(configuration.httpCookieStorage == nil && configuration.urlCache == nil)
        }

        @Test func theKeychainItemIsItsOwnAndDoesNotSync() {
            let query = MCPKeychain(bundleIdentifier: "test.halo").query(server: "s1")
            #expect(query[kSecClass] as? String == kSecClassGenericPassword as String)
            #expect(query[kSecAttrService] as? String == HaloEdition.keychainService("test.halo.mcp"))
            #expect(query[kSecAttrAccount] as? String == "s1")
            #expect(query[kSecAttrSynchronizable] as? Bool == false)
        }
    }
#endif
