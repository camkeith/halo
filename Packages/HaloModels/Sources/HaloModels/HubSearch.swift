import Foundation
import HaloCore

public enum HubSearchError: Error, Equatable {
    case offline
    case invalidQuery
    case invalidCursor
    case rateLimited
    case invalidResponse
    /// Hugging Face could not be reached.
    case unreachable

    /// The reason in a log line.
    public var code: String { String(describing: self) }
}

/// Searching Hugging Face for MLX models (add-model-browser, slice 2). Creating one never starts a request: only
/// Search, Show Popular and More do, each under the page's own `ModelEgressPolicy` permit, so Offline cancels a
/// search and can never revive its cursor.
///
/// Rows carry the repository name and its monthly downloads, nothing else: no description, picture or model card is
/// ever loaded, and the words someone searched for are never logged.
public struct HubSearch: Sendable {
    public enum Selection: Sendable, Equatable {
        case search(String)
        case popular
    }

    /// One result: the repository name and how often it was downloaded in the last month.
    public struct Row: Sendable, Equatable, Identifiable {
        public let id: String
        public let downloads: Int

        public init(id: String, downloads: Int) {
            self.id = id
            self.downloads = downloads
        }
    }

    public struct Page: Sendable {
        fileprivate let query: [URLQueryItem]
        fileprivate let permit: ModelEgressPolicy.Permit
        fileprivate var visited: Set<String> = []
        fileprivate var cursor: String?
        public fileprivate(set) var rows: [Row] = []
        public var hasMore: Bool { cursor != nil }
    }

    private struct Entry: Decodable {
        let id: String
        let downloads: Int?
    }

    static let pageSize = 30
    static let maximumPages = 10
    static let maximumBytes = 256 * 1_024
    private static let path = "/api/models"

    private let egress: ModelEgressPolicy
    private let fetch: @Sendable (URL, Int) async throws -> HubMetadataResponse

    public init(egress: ModelEgressPolicy) {
        self.init(egress: egress, protocolClasses: nil)
    }

    init(egress: ModelEgressPolicy, protocolClasses: [AnyClass]?) {
        let transport = HubMetadataHTTP(protocolClasses: protocolClasses)
        self.init(egress: egress) { try await transport.fetch($0, maximumBytes: $1) }
    }

    init(egress: ModelEgressPolicy, fetch: @escaping @Sendable (URL, Int) async throws -> HubMetadataResponse) {
        self.egress = egress
        self.fetch = fetch
    }

    public func start(_ selection: Selection) async throws -> Page {
        var query = [
            URLQueryItem(name: "filter", value: "mlx"), URLQueryItem(name: "limit", value: "\(Self.pageSize)"),
        ]
        switch selection {
        case .search(let input):
            guard input.utf8.count <= 256, input.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw HubSearchError.invalidQuery
            }
            let value = input.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { throw HubSearchError.invalidQuery }
            query.append(URLQueryItem(name: "search", value: value))
        case .popular:
            query += [URLQueryItem(name: "sort", value: "downloads"), URLQueryItem(name: "direction", value: "-1")]
        }
        return try await load(Page(query: query, permit: egress.permit()))
    }

    public func more(_ page: Page) async throws -> Page {
        guard page.hasMore else { return page }
        return try await load(page)
    }

    private func load(_ previous: Page) async throws -> Page {
        try Task.checkCancellation()
        var page = previous
        var query = page.query
        if let cursor = page.cursor {
            page.visited.insert(cursor)
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = HubHost.name
        components.path = Self.path
        components.queryItems = query
        // Preserve a literal plus under the Hub's form-style query decoding.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw HubSearchError.invalidQuery }
        let response: HubMetadataResponse
        do {
            response = try await egress.request(page.permit) { try await fetch(url, Self.maximumBytes) }
        } catch ModelEgressPolicy.Refusal.offline {
            throw HubSearchError.offline
        } catch is HubMetadataError {
            throw HubSearchError.invalidResponse
        } catch {
            // Offline revokes the permit, which ends the request like any other cancellation.
            if !Task.isCancelled, egress.isOffline { throw HubSearchError.offline }
            if let failure = error as? URLError, failure.code != .cancelled { throw HubSearchError.unreachable }
            throw error is URLError ? CancellationError() : error
        }
        try Task.checkCancellation()
        if response.status == 429 { throw HubSearchError.rateLimited }
        guard response.status == 200, response.body.count <= Self.maximumBytes,
            let rows = try? JSONDecoder().decode([Entry].self, from: response.body), rows.count <= Self.pageSize
        else { throw HubSearchError.invalidResponse }
        var seen = Set(page.rows.map { $0.id.lowercased() })
        for row in rows
        where HubRepository.isValid(row.id) && seen.insert(row.id.lowercased()).inserted {
            page.rows.append(Row(id: row.id, downloads: max(row.downloads ?? 0, 0)))
        }
        page.cursor = nil
        if let link = response.next, page.visited.count + 1 < Self.maximumPages {
            let cursor = try Self.validatedCursor(link, query: page.query)
            if !page.visited.contains(cursor) { page.cursor = cursor }
        }
        return page
    }

    private static func validatedCursor(_ link: String, query: [URLQueryItem]) throws -> String {
        // The Hub writes its link with form encoding: a space comes back as a plus, a literal plus as %2B.
        let encoded = link.replacingOccurrences(of: "+", with: "%20")
        guard link.utf8.count <= 4_096, let url = URL(string: encoded, encodingInvalidCharacters: false),
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme == "https", parts.percentEncodedHost == HubHost.name,
            parts.port == nil || parts.port == 443,
            parts.percentEncodedPath == path, parts.user == nil, parts.password == nil, parts.fragment == nil,
            let items = parts.queryItems,
            let cursor = items.first(where: { $0.name == "cursor" })?.value,
            !cursor.isEmpty, cursor.utf8.count <= 2_048, cursor.rangeOfCharacter(from: .controlCharacters) == nil,
            items.count == query.count + 1, Set(items).isSuperset(of: query)
        else { throw HubSearchError.invalidCursor }
        return cursor
    }
}
