#if DEBUG
    import Foundation
    import Synchronization
    import Testing

    @testable import Halo

    struct AskWebHTTPTransportTests {
        private enum Loading: Sendable {
            case started, stopped
        }

        private final class Probe: Sendable {
            private let startCount = Mutex(0)
            private let loading = AsyncStream<Loading>.makeStream()
            var starts: Int { startCount.withLock { $0 } }
            var events: AsyncStream<Loading> { loading.stream }

            func record(_ event: Loading) {
                if event == .started { startCount.withLock { $0 += 1 } }
                loading.continuation.yield(event)
            }

            func finish() { loading.continuation.finish() }
        }

        private final class Fixture: URLProtocol, @unchecked Sendable {
            static let probes = Mutex<[URL: Probe]>([:])

            nonisolated override class func canInit(with request: URLRequest) -> Bool { true }
            nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            nonisolated override func startLoading() {
                guard let url = request.url else { return }
                Self.probes.withLock { $0[url] }?.record(.started)
                guard url.path != "/held" else { return }
                if url.path == "/timed-out" {
                    client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                    return
                }

                let status = Int(url.lastPathComponent) ?? 200
                var headers: [String: String] = [:]
                if status == 302 { headers["Location"] = "https://redirect-target.invalid/never" }
                if url.path == "/declared-large" {
                    headers["Content-Length"] = String(AskWebHTTPTransport.maximumBodyBytes + 1)
                }
                guard
                    let response = HTTPURLResponse(
                        url: url, statusCode: status, httpVersion: nil, headerFields: headers)
                else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if url.path == "/limit" || url.path == "/large" {
                    let block = Data(repeating: 1, count: AskWebHTTPTransport.maximumBodyBytes / 2)
                    client?.urlProtocol(self, didLoad: block)
                    client?.urlProtocol(self, didLoad: block)
                    if url.path == "/large" { client?.urlProtocol(self, didLoad: Data([1])) }
                } else {
                    client?.urlProtocol(self, didLoad: Data("{}".utf8))
                }
                client?.urlProtocolDidFinishLoading(self)
            }

            nonisolated override func stopLoading() {
                guard let url = request.url else { return }
                Self.probes.withLock { $0[url] }?.record(.stopped)
            }
        }

        private func fixtureURL(_ path: String) throws -> URL {
            try #require(URL(string: "https://ask-web-fixture.invalid/\(path)?\(UUID())"))
        }

        private func monitored(_ url: URL) -> Probe {
            let probe = Probe()
            Fixture.probes.withLock { $0[url] = probe }
            return probe
        }

        private func stopMonitoring(_ url: URL) {
            Fixture.probes.withLock { $0.removeValue(forKey: url) }?.finish()
        }

        private func fetch(
            _ url: URL,
            configuration: URLSessionConfiguration = AskWebHTTPTransport.configuration(),
            start: AskWebHTTPTransport.Start = { resume in
                resume()
                return true
            }
        ) async throws -> Data {
            configuration.protocolClasses = [Fixture.self]
            return try await AskWebHTTPTransport.body(
                for: URLRequest(url: url), configuration: configuration, start: start)
        }

        @Test func isolatedConfiguration() {
            let config = AskWebHTTPTransport.configuration()
            #expect(config.urlCache == nil && config.urlCredentialStorage == nil && config.httpCookieStorage == nil)
            #expect(!config.httpShouldSetCookies && !config.waitsForConnectivity)
            #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
            #expect(config.timeoutIntervalForRequest == 8)
            #expect(config.timeoutIntervalForResource == 12)
        }

        @Test func deniedStartNeverReachesTheProtocol() async throws {
            let url = try fixtureURL("denied")
            let probe = monitored(url)
            defer { stopMonitoring(url) }
            let authorizations = Mutex(0)
            await #expect(throws: CancellationError.self) {
                try await fetch(url) { _ in
                    authorizations.withLock { $0 += 1 }
                    return false
                }
            }
            #expect(authorizations.withLock { $0 } == 1)
            #expect(probe.starts == 0)
        }

        @Test func approvedStartRunsOneRequest() async throws {
            let url = try fixtureURL("approved")
            let probe = monitored(url)
            defer { stopMonitoring(url) }
            let authorizations = Mutex(0)
            let body = try await fetch(url) { resume in
                authorizations.withLock { $0 += 1 }
                resume()
                return true
            }
            #expect(body == Data("{}".utf8))
            #expect(authorizations.withLock { $0 } == 1)
            #expect(probe.starts == 1)
        }

        @Test func reportsTimeoutWithoutRetryingTheRequest() async throws {
            let url = try fixtureURL("timed-out")
            let probe = monitored(url)
            defer { stopMonitoring(url) }
            let authorizations = Mutex(0)
            do {
                _ = try await fetch(url) { resume in
                    authorizations.withLock { $0 += 1 }
                    resume()
                    return true
                }
                Issue.record("Expected the HTTP transport to throw timedOut.")
            } catch {
                #expect((error as? URLError)?.code == .timedOut)
            }
            #expect(authorizations.withLock { $0 } == 1)
            #expect(probe.starts == 1)
        }

        @Test(.timeLimit(.minutes(1)), arguments: [true, false])
        func elapsedTimeoutEndsAnUnfinishedRequest(shortenRequestTimeout: Bool) async throws {
            let url = try fixtureURL("held")
            let probe = monitored(url)
            defer { stopMonitoring(url) }
            let configuration = AskWebHTTPTransport.configuration()
            if shortenRequestTimeout {
                configuration.timeoutIntervalForRequest = 0.3
            } else {
                configuration.timeoutIntervalForResource = 0.3
            }

            let start = ContinuousClock.now
            await #expect {
                try await fetch(url, configuration: configuration)
            } throws: {
                ($0 as? URLError)?.code == .timedOut
            }
            let elapsed = start.duration(to: .now)
            #expect(elapsed >= .milliseconds(200))
            // Allow Foundation's timer granularity and runner jitter while ruling out the unchanged longer timer.
            #expect(elapsed < .seconds(7))
            #expect(probe.starts == 1)
        }

        @Test func acceptsOnlyBoundedBodies() async throws {
            #expect(try await fetch(fixtureURL("limit")).count == AskWebHTTPTransport.maximumBodyBytes)
            for path in ["large", "declared-large"] {
                await #expect(throws: AskWebHTTPTransport.Failure.responseTooLarge) {
                    try await fetch(fixtureURL(path))
                }
            }
        }

        @Test(arguments: [302, 401, 403, 429, 500]) func rejectsHTTPFailures(status: Int) async {
            await #expect(throws: AskWebHTTPTransport.Failure.rejected(status: status)) {
                try await fetch(fixtureURL(String(status)))
            }
        }

        @Test func cancelledTaskSkipsAuthorizationAndRequest() async throws {
            let url = try fixtureURL("cancelled")
            let probe = monitored(url)
            defer { stopMonitoring(url) }
            let authorizations = Mutex(0)
            let (release, ready) = AsyncStream<Void>.makeStream()
            let request = Task {
                var gate = release.makeAsyncIterator()
                _ = await gate.next()
                return try await fetch(url) { resume in
                    authorizations.withLock { $0 += 1 }
                    resume()
                    return true
                }
            }
            request.cancel()
            ready.finish()
            await #expect(throws: CancellationError.self) { try await request.value }
            #expect(authorizations.withLock { $0 } == 0)
            #expect(probe.starts == 0)
        }

        @Test(.timeLimit(.minutes(1))) func cancellationStopsTheActiveTask() async throws {
            let url = try fixtureURL("held")
            let probe = monitored(url)
            defer { stopMonitoring(url) }
            let request = Task { try await fetch(url) }
            defer { request.cancel() }
            var events = probe.events.makeAsyncIterator()
            #expect(await events.next() == .started)
            request.cancel()
            await #expect(throws: CancellationError.self) { try await request.value }
            #expect(await events.next() == .stopped)
            #expect(probe.starts == 1)
        }

        @Test func redirectDelegateRejectsEveryDestination() async throws {
            let from = try fixtureURL("search")
            let to = try #require(URL(string: "https://redirect-target.invalid/search"))
            let redirect = try #require(
                HTTPURLResponse(url: from, statusCode: 307, httpVersion: nil, headerFields: nil))
            let session = URLSession(configuration: AskWebHTTPTransport.configuration())
            defer { session.invalidateAndCancel() }
            let original = session.dataTask(with: from)
            let (_, result) = AsyncThrowingStream<Data, Error>.makeStream()
            let allowed = await AskWebHTTPTransport.ReceiveResponse(result).urlSession(
                session, task: original, willPerformHTTPRedirection: redirect, newRequest: URLRequest(url: to))
            #expect(allowed == nil)
        }
    }
#endif
