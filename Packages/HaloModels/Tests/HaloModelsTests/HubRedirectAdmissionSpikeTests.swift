import CryptoKit
import Foundation
import HaloCore
import HuggingFace
import Network
import Synchronization
import Testing

@testable import HaloModels

@Suite(.serialized) struct HubRedirectAdmissionSpikeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HALO_HUB_REDIRECT_SPIKE"] == "1"))
    func nativeSourceDoesNotSendStoredCookies() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-native-cookie-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let policy = ModelEgressPolicy(isOffline: false)
        let server = try RedirectServer(policy: policy)
        defer { server.stop() }
        let host = try await server.start()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        let cookie = try #require(
            HTTPCookie(properties: [
                .domain: "127.0.0.1", .path: "/", .name: "fixture", .value: "private",
            ]))
        let cookies = try #require(configuration.httpCookieStorage)
        cookies.setCookie(cookie)
        try #require(cookies.cookies(for: host)?.contains(cookie) == true)

        let cache = HubCache(cacheDirectory: ModelStoreLocation.hubCacheDirectory(root: root))
        let repo = Repo.ID(namespace: "halo-test", name: "stub")
        let partial = try cache.incompleteBlobPath(repo: repo, kind: .model, etag: StubRedirect.digest)
        try FileManager.default.createDirectory(
            at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try StubRedirect.prefix.write(to: partial)
        let destination = root.appending(path: "staged/blob.bin")
        let source = HubModelFileSource(root: root, configuration: configuration, host: host)
        try await source.download(
            repo: "halo-test/stub", revision: StubRedirect.revision, path: "blob.bin", to: destination,
            progress: Progress(totalUnitCount: 8), egress: policy, permit: policy.permit())

        let observed = server.state.withLock { $0 }
        let path = "/halo-test/stub/resolve/\(StubRedirect.revision)/blob.bin"
        #expect(observed.wire == ["HEAD \(path)", "GET \(path)"])
        #expect(observed.cookieMethods.isEmpty)
        #expect(observed.resumedRange == "bytes=4-")
        #expect(try Data(contentsOf: destination) == StubRedirect.body)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HALO_HUB_REDIRECT_SPIKE"] == "1"))
    func nativeSourceDoesNotAnswerChallengesWithStoredCredentials() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-native-credential-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let policy = ModelEgressPolicy(isOffline: false)
        let realm = "halo-fixture"
        let server = try RedirectServer(policy: policy, challengeRealm: realm)
        defer { server.stop() }
        let host = try await server.start()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        let space = URLProtectionSpace(
            host: "127.0.0.1", port: try #require(host.port), protocol: "http", realm: realm,
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let credentials = try #require(configuration.urlCredentialStorage)
        credentials.setDefaultCredential(
            URLCredential(user: "fixture", password: "private", persistence: .forSession), for: space)
        try #require(credentials.defaultCredential(for: space)?.user == "fixture")

        let destination = root.appending(path: "staged/blob.bin")
        let source = HubModelFileSource(root: root, configuration: configuration, host: host)
        await #expect(throws: (any Error).self) {
            try await source.download(
                repo: "halo-test/stub", revision: StubRedirect.revision, path: "blob.bin", to: destination,
                progress: Progress(totalUnitCount: 8), egress: policy, permit: policy.permit())
        }

        let observed = server.state.withLock { $0 }
        let path = "/halo-test/stub/resolve/\(StubRedirect.revision)/blob.bin"
        #expect(observed.wire.first == "HEAD \(path)")
        #expect(observed.wire.dropFirst().allSatisfy { $0 == "GET \(path)" })
        #expect(observed.challengeCount > 0)
        #expect(observed.authorizationMethods.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    // The in-process stub cannot establish that Foundation's native HTTP loader rechecks protocolClasses.
    // Opt in to real HTTP over 127.0.0.1 only. No Hub or model requests leave the Mac.
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["HALO_HUB_REDIRECT_SPIKE"] == "1"), arguments: ["HEAD", "GET"])
    func nativeSourceRejectsOldRedirectAfterAdmissionReopens(method: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-native-redirect-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = HubCache(cacheDirectory: ModelStoreLocation.hubCacheDirectory(root: root))
        let repo = Repo.ID(namespace: "halo-test", name: "stub")
        let destination = root.appending(path: "staged/blob.bin")
        let partial = try cache.incompleteBlobPath(repo: repo, kind: .model, etag: StubRedirect.digest)
        try FileManager.default.createDirectory(
            at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try StubRedirect.prefix.write(to: partial)

        let policy = ModelEgressPolicy(isOffline: false)
        let server = try RedirectServer(method: method, policy: policy)
        defer { server.stop() }
        let host = try await server.start()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        let source = HubModelFileSource(root: root, configuration: configuration, host: host)

        await #expect(throws: CancellationError.self) {
            try await source.download(
                repo: "halo-test/stub", revision: StubRedirect.revision, path: "blob.bin", to: destination,
                progress: Progress(totalUnitCount: 8), egress: policy, permit: policy.permit())
        }
        let blocked = server.state.withLock { $0 }
        let original = "/halo-test/stub/resolve/\(StubRedirect.revision)/blob.bin"
        let expectedWire = method == "HEAD" ? ["HEAD \(original)"] : ["HEAD \(original)", "GET \(original)"]
        #expect(!policy.isOffline)
        #expect(blocked.redirectSent)
        #expect(blocked.wire == expectedWire)
        #expect(try Data(contentsOf: partial) == StubRedirect.prefix)
        #expect(!FileManager.default.fileExists(atPath: destination.path))

        try await source.download(
            repo: "halo-test/stub", revision: StubRedirect.revision, path: "blob.bin", to: destination,
            progress: Progress(totalUnitCount: 8), egress: policy, permit: policy.permit())
        #expect(try Data(contentsOf: destination) == StubRedirect.body)
        #expect(server.state.withLock { $0.resumedRange } == "bytes=4-")
    }

    @Test(arguments: ["HEAD", "GET"])
    func liveSourceRejectsOldRedirectAfterAdmissionReopens(method: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-source-redirect-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = HubCache(cacheDirectory: ModelStoreLocation.hubCacheDirectory(root: root))
        let repo = Repo.ID(namespace: "halo-test", name: "stub")
        let partial = try cache.incompleteBlobPath(repo: repo, kind: .model, etag: StubRedirect.digest)
        try FileManager.default.createDirectory(
            at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try StubRedirect.prefix.write(to: partial)
        let destination = root.appending(path: "staged/blob.bin")

        let policy = ModelEgressPolicy(isOffline: false)
        StubRedirect.state.withLock { $0 = .init(redirectMethod: method, policy: policy) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubRedirect.self]
        configuration.timeoutIntervalForRequest = 2
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let source = HubModelFileSource(root: root, session: session)

        await #expect(throws: CancellationError.self) {
            try await source.download(
                repo: "halo-test/stub", revision: StubRedirect.revision, path: "blob.bin", to: destination,
                progress: Progress(totalUnitCount: 8), egress: policy, permit: policy.permit())
        }
        let blocked = StubRedirect.state.withLock { $0 }
        #expect(!policy.isOffline)
        #expect(blocked.alreadyRedirected)
        #expect(blocked.requestMethods == (method == "HEAD" ? ["HEAD"] : ["HEAD", "GET"]))
        #expect(try Data(contentsOf: partial) == StubRedirect.prefix)
        #expect(!FileManager.default.fileExists(atPath: destination.path))

        try await source.download(
            repo: "halo-test/stub", revision: StubRedirect.revision, path: "blob.bin", to: destination,
            progress: Progress(totalUnitCount: 8), egress: policy, permit: policy.permit())
        #expect(try Data(contentsOf: destination) == StubRedirect.body)
        #expect(StubRedirect.state.withLock { $0.resumedRange } == "bytes=4-")
    }

    @Test(arguments: [
        "HEAD http://huggingface.co/follow-up",
        "HEAD https://huggingface.co:444/follow-up",
        "HEAD https://huggingface.co/follow-up",
        "GET https://unknown.invalid/follow-up",
        "GET https://us.aws.cdn.hf.co.unknown.invalid/follow-up",
        "GET http://us.aws.cdn.hf.co/follow-up",
        "GET https://x@us.aws.cdn.hf.co/follow-up",
        "GET https://transfer.xethub.hf.co/follow-up",
        "GET https://us.aws.cdn.hf.co/follow-up",
    ])
    func liveSourceChecksRedirectDestinations(redirect: String) async throws {
        let parts = redirect.split(separator: " ")
        let method = String(parts[0])
        let target = try #require(URL(string: String(parts[1])))
        let allowed = ["HEAD https://huggingface.co/follow-up", "GET https://us.aws.cdn.hf.co/follow-up"]
            .contains(redirect)
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-redirect-target-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let partial = try seedPartial(in: root, repo: "halo-test/stub")
        let destination = root.appending(path: "staged/blob.bin")
        let policy = ModelEgressPolicy(isOffline: false)
        StubRedirect.state.withLock { $0 = .init(redirectMethod: method, target: target) }
        let source = stubSource(root: root)

        let download = {
            try await source.download(
                repo: "halo-test/stub", revision: StubRedirect.revision, path: "blob.bin", to: destination,
                progress: Progress(totalUnitCount: 8), egress: policy, permit: policy.permit())
        }
        if allowed {
            try await download()
            #expect(StubRedirect.state.withLock { $0.continuations } == [target])
            #expect(StubRedirect.state.withLock { $0.resumedRange } == "bytes=4-")
            #expect(try Data(contentsOf: destination) == StubRedirect.body)
        } else {
            await #expect(throws: (any Error).self) { try await download() }
            #expect(StubRedirect.state.withLock { $0.continuations }.isEmpty)
            #expect(
                StubRedirect.state.withLock { $0.requestMethods } == (method == "HEAD" ? ["HEAD"] : ["HEAD", "GET"]))
            #expect((try? Data(contentsOf: partial)) == StubRedirect.prefix)
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    @Test func freshAttemptIsIndependentOfAHeldRevokedAttempt() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-redirect-isolation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let oldPartial = try seedPartial(in: root, repo: "halo-test/stub")
        _ = try seedPartial(in: root, repo: "halo-test/fresh")
        let oldDestination = root.appending(path: "staged/old.bin")
        let freshDestination = root.appending(path: "staged/fresh.bin")
        let policy = ModelEgressPolicy(isOffline: false)
        let oldPermit = policy.permit()
        let (held, arrival) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        StubRedirect.state.withLock {
            $0 = .init(
                redirectMethod: "GET",
                hold: {
                    arrival.yield(())
                    for await _ in released { break }
                })
        }
        let source = stubSource(root: root)
        async let old: Void = source.download(
            repo: "halo-test/stub", revision: StubRedirect.revision, path: "blob.bin", to: oldDestination,
            progress: Progress(totalUnitCount: 8), egress: policy, permit: oldPermit)
        defer { release.finish() }
        for await _ in held { break }
        reopenAdmission(policy)

        do {
            try await source.download(
                repo: "halo-test/fresh", revision: StubRedirect.revision, path: "blob.bin", to: freshDestination,
                progress: Progress(totalUnitCount: 8), egress: policy, permit: policy.permit())
            #expect(try Data(contentsOf: freshDestination) == StubRedirect.body)
        } catch {
            Issue.record("Fresh attempt failed while the revoked attempt drained: \(error)")
        }
        release.finish()
        do {
            try await old
            Issue.record("Revoked attempt completed")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(StubRedirect.state.withLock { $0.continuations }.isEmpty)
        #expect(try Data(contentsOf: oldPartial) == StubRedirect.prefix)
        #expect(!FileManager.default.fileExists(atPath: oldDestination.path))
    }

    private func stubSource(root: URL) -> HubModelFileSource {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubRedirect.self]
        configuration.timeoutIntervalForRequest = 2
        return HubModelFileSource(root: root, configuration: configuration)
    }

    private func seedPartial(in root: URL, repo: String) throws -> URL {
        let cache = HubCache(cacheDirectory: ModelStoreLocation.hubCacheDirectory(root: root))
        let id = try #require(Repo.ID(rawValue: repo))
        let partial = try cache.incompleteBlobPath(repo: id, kind: .model, etag: StubRedirect.digest)
        try FileManager.default.createDirectory(
            at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try StubRedirect.prefix.write(to: partial)
        return partial
    }
}

private final class RedirectServer: Sendable {
    struct State {
        var redirectSent = false
        var wire: [String] = []
        var cookieMethods: [String] = []
        var authorizationMethods: [String] = []
        var challengeCount = 0
        var resumedRange: String?
    }

    let state = Mutex(State())
    private let listener: NWListener
    private let queue = DispatchQueue(label: "halo.redirect-spike")
    private let method: String?
    private let policy: ModelEgressPolicy
    private let challengeRealm: String?

    init(method: String? = nil, policy: ModelEgressPolicy, challengeRealm: String? = nil) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.method = method
        self.policy = policy
        self.challengeRealm = challengeRealm
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [self] connection in
                connection.start(queue: queue)
                receive(connection)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.newConnectionHandler = nil
        listener.cancel()
    }

    private func receive(_ connection: NWConnection, prefix: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [self] bytes, _, done, error in
            let data = prefix + (bytes ?? Data())
            let text = String(decoding: data, as: UTF8.self)
            guard text.contains("\r\n\r\n") else {
                if !done, error == nil, data.count < 16384 {
                    receive(connection, prefix: data)
                } else {
                    connection.cancel()
                }
                return
            }
            let lines = text.components(separatedBy: "\r\n")
            let request = lines[0].split(separator: " ")
            guard request.count == 3 else {
                connection.cancel()
                return
            }
            let verb = String(request[0])
            let path = String(request[1])
            let range = lines.first { $0.lowercased().hasPrefix("range: ") }.map { String($0.dropFirst(7)) }
            if lines.contains(where: { $0.lowercased().hasPrefix("cookie:") }) {
                state.withLock { $0.cookieMethods.append(verb) }
            }
            let authorized = lines.contains { $0.lowercased().hasPrefix("authorization:") }
            if authorized {
                state.withLock { $0.authorizationMethods.append(verb) }
            }
            let response = makeResponse(verb: verb, path: path, range: range, authorized: authorized)
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func makeResponse(verb: String, path: String, range: String?, authorized: Bool) -> Data {
        let metadata =
            "X-Repo-Commit: \(StubRedirect.revision)\r\n"
            + "X-Linked-Etag: \"\(StubRedirect.digest)\"\r\nX-Linked-Size: 8\r\n"
        let response = state.withLock { state -> String in
            state.wire.append("\(verb) \(path)")
            if verb == method, !state.redirectSent {
                state.redirectSent = true
                return "302 Found\r\nLocation: /follow-up\r\nContent-Length: 0\r\n"
            }
            if verb == "HEAD" { return "200 OK\r\nContent-Length: 0\r\n" }
            if let challengeRealm, !authorized {
                state.challengeCount += 1
                return "401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"\(challengeRealm)\"\r\n"
                    + "Content-Length: 0\r\n"
            }
            state.resumedRange = range
            if range == "bytes=4-" {
                return "206 Partial Content\r\nContent-Length: 4\r\nContent-Range: bytes 4-7/8\r\n"
            }
            return "500 Unexpected Request\r\nContent-Length: 0\r\n"
        }
        if response.hasPrefix("302") { reopenAdmission(policy) }
        let head = "HTTP/1.1 \(response)\(metadata)Connection: close\r\n\r\n"
        return Data(head.utf8) + (response.hasPrefix("206") ? StubRedirect.body.suffix(4) : Data())
    }
}

private final class StubRedirect: URLProtocol, @unchecked Sendable {
    struct State {
        var redirectMethod = ""
        var policy: ModelEgressPolicy?
        var target: URL?
        var hold: (@Sendable () async -> Void)?
        var alreadyRedirected = false
        var resumedRange: String?
        var requestMethods: [String] = []
        var continuations: [URL] = []
    }

    static let state = Mutex(State())

    static let revision = "0123456789abcdef0123456789abcdef01234567"
    static let body = Data("abcdefgh".utf8)
    static let prefix = Data(body.prefix(4))
    static let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let method = request.httpMethod else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let next = URL(string: "/follow-up", relativeTo: url)!.absoluteURL
        let metadata = [
            "X-Repo-Commit": Self.revision,
            "X-Linked-Etag": "\"\(Self.digest)\"",
            "X-Linked-Size": "\(Self.body.count)",
        ]
        let action = Self.state.withLock { state -> Action in
            state.requestMethods.append(method)
            if url.path == "/follow-up" { state.continuations.append(url) }
            if method == state.redirectMethod, !state.alreadyRedirected {
                state.alreadyRedirected = true
                return .redirect(state.target ?? next, state.policy, state.hold)
            }
            if method == "HEAD" { return .metadata }
            state.resumedRange = request.value(forHTTPHeaderField: "Range")
            return state.resumedRange == "bytes=4-" ? .resume : .invalid
        }
        switch action {
        case .redirect(let next, let policy, let hold):
            var redirected = request
            redirected.url = next
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                headerFields: metadata.merging(["Location": next.absoluteString]) { old, _ in old })!
            if let policy { reopenAdmission(policy) }
            let continuation = redirected
            if let hold {
                Task { @Sendable [self] in
                    await hold()
                    client?.urlProtocol(self, wasRedirectedTo: continuation, redirectResponse: response)
                }
            } else {
                client?.urlProtocol(self, wasRedirectedTo: continuation, redirectResponse: response)
            }
        case .metadata:
            respond(url: url, status: 200, headers: metadata)
        case .resume:
            var headers = metadata
            headers["Content-Range"] = "bytes 4-7/8"
            headers["Content-Length"] = "4"
            respond(url: url, status: 206, headers: headers, body: Self.body.suffix(4))
        case .invalid:
            respond(url: url, status: 500, headers: [:])
        }
    }

    private enum Action {
        case redirect(URL, ModelEgressPolicy?, (@Sendable () async -> Void)?)
        case metadata, resume, invalid
    }

    private func respond(url: URL, status: Int, headers: [String: String], body: Data? = nil) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func reopenAdmission(_ policy: ModelEgressPolicy) {
    let toggle: @MainActor @Sendable () -> Void = {
        policy.setOffline(true)
        policy.setOffline(false)
    }
    if Thread.isMainThread {
        MainActor.assumeIsolated { toggle() }
    } else {
        DispatchQueue.main.sync { toggle() }
    }
}
