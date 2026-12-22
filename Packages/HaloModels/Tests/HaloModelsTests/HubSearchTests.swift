import Foundation
import Synchronization
import Testing

@testable import HaloModels

@Suite struct HubSearchTests {
    @Test func explicitSearchDeduplicatesPagesAndStopsOnRepeatedCursor() async throws {
        let first = try #require(URL(string: "https://huggingface.co/api/models?filter=mlx&limit=30&search=a%26b"))
        let next = try #require(URL(string: first.absoluteString + "&cursor=opaque%2B1"))
        let spy = SearchSpy([
            .init(status: 200, body: Data(#"[{"id":"org/One","downloads":48200}]"#.utf8), next: next.absoluteString),
            .init(
                status: 200, body: Data(#"[{"id":"Org/one","downloads":5},{"id":"org/Two","downloads":7}]"#.utf8),
                next: next.absoluteString),
        ])
        let search = HubSearch(egress: ModelEgressPolicy(isOffline: false)) {
            try await spy.fetch($0, maximumBytes: $1)
        }
        #expect(await spy.requests.isEmpty)
        let page = try await search.start(.search("a&b"))
        #expect(page.rows == [HubSearch.Row(id: "org/One", downloads: 48_200)])
        #expect(page.hasMore)
        #expect(await spy.requests == [first])
        let combined = try await search.more(page)
        #expect(combined.rows.map(\.id) == ["org/One", "org/Two"])
        #expect(!combined.hasMore)
        #expect(await spy.requests == [first, next])
    }

    /// Hugging Face writes its next link with form encoding: a space comes back as a plus and a literal plus as `%2B`.
    /// The first three were read from its live answers on 2026-12-22.
    @Test(arguments: [
        ("qwen coder", "qwen%20coder", "qwen+coder"), ("llama 3.2", "llama%203.2", "llama+3.2"),
        ("mistral 7b instruct", "mistral%207b%20instruct", "mistral+7b+instruct"),
        ("a+b c", "a%2Bb%20c", "a%2Bb+c"),
    ])
    func searchesForMoreThanOneWord(words: String, sent: String, returned: String) async throws {
        let base = "https://huggingface.co/api/models?filter=mlx&limit=30&search="
        let spy = SearchSpy([
            .init(
                status: 200, body: Data(#"[{"id":"org/One","downloads":3}]"#.utf8),
                next: "\(base)\(returned)&cursor=opaque"),
            .init(status: 200, body: Data(#"[{"id":"org/Two","downloads":2}]"#.utf8), next: nil),
        ])
        let search = HubSearch(egress: ModelEgressPolicy(isOffline: false)) {
            try await spy.fetch($0, maximumBytes: $1)
        }
        let page = try await search.start(.search(words))
        #expect(page.rows.map(\.id) == ["org/One"])
        try #require(page.hasMore)
        #expect(try await search.more(page).rows.map(\.id) == ["org/One", "org/Two"])
        #expect(await spy.requests.map(\.absoluteString) == ["\(base)\(sent)", "\(base)\(sent)&cursor=opaque"])
    }

    /// A row without a download count is still a model; it reads as none rather than failing the page.
    @Test func readsAMissingOrNegativeDownloadCountAsNone() async throws {
        let spy = SearchSpy([
            .init(
                status: 200, body: Data(#"[{"id":"org/One"},{"id":"org/Two","downloads":-3}]"#.utf8), next: nil)
        ])
        let search = HubSearch(egress: ModelEgressPolicy(isOffline: false)) {
            try await spy.fetch($0, maximumBytes: $1)
        }
        let page = try await search.start(.search("q"))
        #expect(page.rows == [.init(id: "org/One", downloads: 0), .init(id: "org/Two", downloads: 0)])
    }

    @Test func refusesANameTheHubWouldNotAccept() async throws {
        let body = Data(#"[{"id":"org/One","downloads":1},{"id":"org/../etc","downloads":2}]"#.utf8)
        let spy = SearchSpy([.init(status: 200, body: body, next: nil)])
        let search = HubSearch(egress: ModelEgressPolicy(isOffline: false)) {
            try await spy.fetch($0, maximumBytes: $1)
        }
        #expect(try await search.start(.search("q")).rows.map(\.id) == ["org/One"])
    }

    @Test func stopsAfterTenPagesEvenWithAnotherCursor() async throws {
        let base = "https://huggingface.co/api/models?filter=mlx&limit=30&search=q"
        let replies: [HubMetadataResponse] = (1...11).map { page in
            .init(status: 200, body: Data("[]".utf8), next: "\(base)&cursor=page\(page + 1)")
        }
        let spy = SearchSpy(replies)
        let search = HubSearch(egress: ModelEgressPolicy(isOffline: false)) {
            try await spy.fetch($0, maximumBytes: $1)
        }
        var page = try await search.start(.search("q"))
        for _ in 2...10 {
            try #require(page.hasMore)
            page = try await search.more(page)
        }
        #expect(!page.hasMore)
        _ = try await search.more(page)
        #expect(await spy.requests.count == 10)
    }

    @Test(arguments: [256 * 1_024, 256 * 1_024 + 1])
    func enforcesResponseByteLimit(byteCount: Int) async throws {
        // Both payloads are valid JSON, so decoding alone cannot reject the oversized one.
        var body = Data("[]".utf8)
        body.append(Data(repeating: 0x20, count: byteCount - body.count))
        let spy = SearchSpy([.init(status: 200, body: body, next: nil)])
        let search = HubSearch(egress: ModelEgressPolicy(isOffline: false)) {
            try await spy.fetch($0, maximumBytes: $1)
        }
        if byteCount == 256 * 1_024 {
            #expect(try await search.start(.search("q")).rows.isEmpty)
        } else {
            await #expect(throws: HubSearchError.invalidResponse) { try await search.start(.search("q")) }
        }
        #expect(await spy.requests.count == 1)
    }

    @Test(arguments: [30, 31])
    func enforcesResponseRowLimit(rowCount: Int) async throws {
        let ids = (1...rowCount).map { "org/model\($0)" }
        let body = try JSONEncoder().encode(ids.map { ["id": $0] })
        let spy = SearchSpy([.init(status: 200, body: body, next: nil)])
        let search = HubSearch(egress: ModelEgressPolicy(isOffline: false)) {
            try await spy.fetch($0, maximumBytes: $1)
        }
        if rowCount == 30 {
            #expect(try await search.start(.search("q")).rows.map(\.id) == ids)
        } else {
            await #expect(throws: HubSearchError.invalidResponse) { try await search.start(.search("q")) }
        }
        #expect(await spy.requests.count == 1)
    }

    @Test(arguments: [
        "https://elsewhere.invalid/api/models?filter=mlx&limit=30&search=q&cursor=x",
        "http://huggingface.co/api/models?filter=mlx&limit=30&search=q&cursor=x",
        "https://user@huggingface.co/api/models?filter=mlx&limit=30&search=q&cursor=x",
        "https://huggingface.co:8443/api/models?filter=mlx&limit=30&search=q&cursor=x",
        "https://huggingface.co/api/other?filter=mlx&limit=30&search=q&cursor=x",
        "https://huggingface.co/api/models?filter=mlx&limit=30&search=other&cursor=x",
        "https://huggingface.co/api/models?filter=mlx&limit=30&search=q&cursor=x&cursor=y",
        "https://huggingface.co/api/models?filter=mlx&limit=30&search=q&cursor=x#x",
    ]) func refusesCursorBeforeItCanDispatch(cursor: String) async throws {
        try await Self.expectInvalidNextLink(cursor)
    }

    enum InvalidCursorSize: CaseIterable {
        case empty
        case oversizedDecodedCursor
        case oversizedEncodedLink
    }

    @Test(arguments: InvalidCursorSize.allCases)
    func refusesEmptyOrOversizedCursor(size: InvalidCursorSize) async throws {
        let value: String
        switch size {
        case .empty: value = ""
        case .oversizedDecodedCursor: value = String(repeating: "x", count: 2_049)
        // The percent encoding takes the link over 4096 bytes, but the decoded cursor still fits.
        case .oversizedEncodedLink: value = String(repeating: "%78", count: 1_400)
        }
        let prefix = "https://huggingface.co/api/models?filter=mlx&limit=30&search=q&cursor="
        try await Self.expectInvalidNextLink(prefix + value)
    }

    private static func expectInvalidNextLink(_ link: String) async throws {
        let spy = SearchSpy([.init(status: 200, body: Data("[]".utf8), next: link)])
        let search = HubSearch(egress: ModelEgressPolicy(isOffline: false)) {
            try await spy.fetch($0, maximumBytes: $1)
        }
        await #expect(throws: HubSearchError.invalidCursor) { try await search.start(.search("q")) }
        #expect(await spy.requests.count == 1)
    }

    @Test func popularIsExplicitAndRateLimitDoesNotRetry() async throws {
        let spy = SearchSpy([.init(status: 429, body: Data(), next: nil)])
        let search = HubSearch(egress: ModelEgressPolicy(isOffline: false)) {
            try await spy.fetch($0, maximumBytes: $1)
        }
        await #expect(throws: HubSearchError.rateLimited) { try await search.start(.popular) }
        let url = try #require(await spy.requests.first)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.contains(URLQueryItem(name: "filter", value: "mlx")) == true)
        #expect(items?.contains(URLQueryItem(name: "sort", value: "downloads")) == true)
        #expect(items?.contains(URLQueryItem(name: "direction", value: "-1")) == true)
        #expect(items?.contains(where: { $0.name == "search" }) == false)
        #expect(await spy.requests.count == 1)
    }

    @Test @MainActor func onlyDispatchesExplicitOnlineActions() async throws {
        let policy = ModelEgressPolicy(isOffline: false)
        let search = HubSearch(egress: policy, protocolClasses: [SearchHTTPStub.self])
        SearchHTTPStub.requests.withLock { $0.removeAll() }

        let first = try await search.start(.search("fixture,term"))
        #expect(first.rows == [HubSearch.Row(id: "fixture/One", downloads: 48_200)])
        try #require(first.hasMore)
        #expect(SearchHTTPStub.requests.withLock { $0.count } == 1)
        let merged = try await search.more(first)
        #expect(merged.rows.map(\.id) == ["fixture/One", "fixture/Two"])
        #expect(!merged.hasMore)
        #expect(SearchHTTPStub.requests.withLock { $0.count } == 2)

        policy.setOffline(true)
        await #expect(throws: HubSearchError.offline) { try await search.start(.popular) }
        policy.setOffline(false)
        #expect(SearchHTTPStub.requests.withLock { $0.count } == 2)
        await #expect(throws: HubSearchError.rateLimited) { try await search.start(.popular) }
        await #expect(throws: HubSearchError.invalidResponse) { try await search.start(.search("oversized")) }

        let requests = SearchHTTPStub.requests.withLock { $0 }
        #expect(requests.count == 4)
        for request in requests {
            #expect(request.url?.host == "huggingface.co")
            #expect(request.url?.scheme == "https")
            #expect(request.url?.path == "/api/models")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.httpShouldHandleCookies == false)
            #expect(
                URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?
                    .queryItems?.contains(.init(name: "filter", value: "mlx")) == true)
        }
    }

    @Test @MainActor func reopeningOfflineDoesNotReviveAPageCursor() async throws {
        let policy = ModelEgressPolicy(isOffline: false)
        let spy = SearchSpy([
            .init(
                status: 200, body: Data(#"[{"id":"org/One","downloads":1}]"#.utf8),
                next: "https://huggingface.co/api/models?filter=mlx&limit=30&search=q&cursor=next"),
            .init(status: 200, body: Data("[]".utf8), next: nil),
        ])
        let search = HubSearch(egress: policy) { try await spy.fetch($0, maximumBytes: $1) }
        let page = try await search.start(.search("q"))
        try #require(page.hasMore)
        policy.setOffline(true)
        policy.setOffline(false)

        await #expect(throws: CancellationError.self) { try await search.more(page) }
        #expect(await spy.requests.count == 1)
        _ = try await search.start(.search("q"))
        #expect(await spy.requests.count == 2)
    }

    @Test func blankSearchDoesNotDispatch() async throws {
        let spy = SearchSpy([])
        let search = HubSearch(egress: ModelEgressPolicy(isOffline: false)) {
            try await spy.fetch($0, maximumBytes: $1)
        }
        await #expect(throws: HubSearchError.invalidQuery) { try await search.start(.search("  ")) }
        await #expect(throws: HubSearchError.invalidQuery) {
            try await search.start(.search(String(repeating: "q", count: 257)))
        }
        await #expect(throws: HubSearchError.invalidQuery) { try await search.start(.search("a\u{0}b")) }
        #expect(await spy.requests.isEmpty)
    }
}

private final class SearchHTTPStub: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[URLRequest]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let search = query.first { $0.name == "search" }?.value
        var headers: [String: String] = [:]
        let status: Int
        let body: Data
        switch search {
        case "fixture,term" where !query.contains(where: { $0.name == "cursor" }):
            headers["Link"] = "<\(url.absoluteString)&cursor=opaque,token>; rel=\"next\""
            status = 200
            body = Data(#"[{"id":"fixture/One","downloads":48200}]"#.utf8)
        case "fixture,term":
            status = 200
            body = Data(#"[{"id":"fixture/Two","downloads":12}]"#.utf8)
        case "oversized":
            status = 200
            body = Data(repeating: 0x20, count: 256 * 1_024 + 1)
        default:
            status = 429
            body = Data()
        }
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers
            )
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

actor SearchSpy {
    private var replies: [HubMetadataResponse]
    private(set) var requests: [URL] = []

    init(_ replies: [HubMetadataResponse]) { self.replies = replies }

    func fetch(_ url: URL, maximumBytes: Int) throws -> HubMetadataResponse {
        requests.append(url)
        return try #require(replies.isEmpty ? nil : replies.removeFirst())
    }
}
