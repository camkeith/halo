import Foundation
import HaloModels
import Synchronization

/// This boundary has no network implementation. The caller supplies the transport.
nonisolated struct AskWebSearch: Sendable {
    struct Destination: Equatable, Sendable {
        let provider: String
        let endpoint: URL
    }

    struct Review: Sendable, Equatable {
        fileprivate let approval: Approval
        var query: String { approval.query }
        var destination: Destination { approval.destination }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.approval === rhs.approval }
        func approve() -> Approval { approval }
    }

    final class Approval: Sendable {
        private enum State { case ready, dispatched, started, received, cancelled }

        fileprivate let query: String
        fileprivate let destination: Destination
        fileprivate let egress: ModelEgressPolicy
        fileprivate let permit: ModelEgressPolicy.Permit
        fileprivate let configurationID: UUID
        private let providerPermit: AskWebProviderRevision.Permit?
        private let state = Mutex(State.ready)

        fileprivate init(
            query: String, destination: Destination, egress: ModelEgressPolicy, permit: ModelEgressPolicy.Permit,
            configurationID: UUID, providerPermit: AskWebProviderRevision.Permit?
        ) {
            self.query = query
            self.destination = destination
            self.egress = egress
            self.permit = permit
            self.configurationID = configurationID
            self.providerPermit = providerPermit
        }

        func cancel() { state.withLock { $0 = .cancelled } }

        fileprivate func beginDispatch() -> Bool {
            state.withLock {
                guard $0 == .ready else { return false }
                $0 = .dispatched
                return true
            }
        }

        fileprivate func startTransport(_ resume: @Sendable () -> Void) -> Bool {
            whileProviderCurrent {
                state.withLock { state in
                    guard state == .dispatched else { return false }
                    return egress.commitIfAdmitted(permit) {
                        state = .started
                        resume()
                    }
                }
            }
        }

        fileprivate func acceptResponse(recording: Bool) -> Bool {
            state.withLock {
                guard $0 == .started || (recording && $0 == .dispatched) else { return false }
                $0 = .received
                return true
            }
        }

        fileprivate func commitIfApproved(_ commit: () throws -> Void) rethrows -> Bool {
            try whileProviderCurrent {
                // Offline releases its policy lock before notifying owners or cancelling requests.
                try state.withLock { state in
                    guard state == .received else { return false }
                    return try egress.commitIfAdmitted(permit, commit)
                }
            }
        }

        private func whileProviderCurrent(_ operation: () throws -> Bool) rethrows -> Bool {
            guard let providerPermit else { return try operation() }
            return try providerPermit.withCurrent(operation) ?? false
        }
    }

    struct Request: Sendable {
        let destination: Destination
        let http: URLRequest
        private let approval: Approval

        fileprivate init(destination: Destination, http: URLRequest, approval: Approval) {
            self.destination = destination
            self.http = http
            self.approval = approval
        }

        func start(_ resume: @Sendable () -> Void) -> Bool { approval.startTransport(resume) }
    }

    struct Result: Sendable {
        let title: String
        let url: String
        var excerpt: String? = nil
    }

    struct Citation: Equatable, Sendable {
        let title: String
        let url: URL?
        let provider: String
        var excerpt: String? = nil
    }

    enum Response: Sendable {
        case results([Result])
        case body(Data)
        case redirect(URL)
    }

    typealias Transport = @Sendable (Request) async throws -> Response

    private struct QueryBody: Encodable {
        let query: String
    }

    enum PublicationScope: Sendable, Equatable { case recording, sessionOnly }
    var publicationScope: PublicationScope { adapter == nil ? .recording : .sessionOnly }

    private let configurationID = UUID()
    private let adapter: Provider?
    private let destination: Destination
    private let maximumQueryBytes: Int
    private let transport: Transport
    private let providerPermit: AskWebProviderRevision.Permit?
    let egress: ModelEgressPolicy

    init?(
        provider: String, endpoint: URL, maximumQueryBytes: Int, egress: ModelEgressPolicy,
        transport: @escaping Transport
    ) {
        self.init(
            destination: Destination(provider: provider, endpoint: endpoint), adapter: nil,
            maximumQueryBytes: maximumQueryBytes, egress: egress, providerPermit: nil, transport: transport)
    }

    init?(
        provider: Provider, maximumQueryBytes: Int, egress: ModelEgressPolicy,
        providerPermit: AskWebProviderRevision.Permit? = nil, transport: @escaping Transport
    ) {
        guard let destination = provider.destination else { return nil }
        self.init(
            destination: destination, adapter: provider, maximumQueryBytes: maximumQueryBytes, egress: egress,
            providerPermit: providerPermit, transport: transport)
    }

    private init?(
        destination: Destination, adapter: Provider?, maximumQueryBytes: Int, egress: ModelEgressPolicy,
        providerPermit: AskWebProviderRevision.Permit?, transport: @escaping Transport
    ) {
        guard !destination.provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            maximumQueryBytes > 0,
            let components = URLComponents(url: destination.endpoint, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == "https", components.host?.isEmpty == false,
            components.user == nil, components.password == nil, components.query == nil, components.fragment == nil
        else { return nil }
        self.destination = destination
        self.adapter = adapter
        self.maximumQueryBytes = maximumQueryBytes
        self.egress = egress
        self.providerPermit = providerPermit
        self.transport = transport
    }

    private func validQuery(_ query: String) -> Bool {
        let unsupported = CharacterSet.controlCharacters.union(.newlines)
        return query.utf8.count <= maximumQueryBytes
            && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !query.unicodeScalars.contains(where: unsupported.contains)
    }

    func review(query: String) -> Review? {
        guard validQuery(query) else { return nil }
        if let providerPermit, providerPermit.withCurrent({ true }) == nil { return nil }
        let permit = egress.permit()
        guard (try? egress.check(permit)) != nil else { return nil }
        return Review(
            approval: Approval(
                query: query, destination: destination, egress: egress, permit: permit,
                configurationID: configurationID, providerPermit: providerPermit))
    }

    private func request(for approval: Approval) throws -> Request {
        var http = URLRequest(url: destination.endpoint)
        http.httpMethod = "POST"
        http.httpShouldHandleCookies = false
        if let adapter {
            try adapter.prepare(&http, query: approval.query)
        } else {
            http.setValue("application/json", forHTTPHeaderField: "Content-Type")
            http.httpBody = try JSONEncoder().encode(QueryBody(query: approval.query))
        }
        return Request(destination: destination, http: http, approval: approval)
    }

    func search(_ approval: Approval) async throws -> [Citation] {
        try Task.checkCancellation()
        guard approval.configurationID == configurationID else { throw CancellationError() }
        let response = try await egress.request(approval.permit) {
            guard approval.beginDispatch() else { throw CancellationError() }
            try egress.check(approval.permit)
            let request = try self.request(for: approval)
            try egress.check(approval.permit)
            return try await transport(request)
        }
        try Task.checkCancellation()
        let results: [Result]
        switch (adapter, response) {
        case (_, .redirect): throw URLError(.httpTooManyRedirects)
        case (nil, .results(let recorded)): results = recorded
        case (let provider?, .body(let data)): results = try provider.decode(data)
        default: throw URLError(.cannotParseResponse)
        }
        guard approval.acceptResponse(recording: adapter == nil), canPublish(approval) else {
            throw CancellationError()
        }
        return results.map {
            Citation(
                title: $0.title, url: Self.citationURL($0.url), provider: destination.provider,
                excerpt: $0.excerpt)
        }
    }

    func canPublish(_ approval: Approval) -> Bool {
        commitIfApproved(approval) {}
    }

    func commitIfApproved(_ approval: Approval, _ commit: () throws -> Void) rethrows -> Bool {
        guard approval.configurationID == configurationID else { return false }
        return try approval.commitIfApproved(commit)
    }

    private static func citationURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw, encodingInvalidCharacters: false),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
            components.host?.isEmpty == false, components.user == nil, components.password == nil
        else { return nil }
        return url
    }
}

extension AskWebSearch {
    nonisolated enum Provider: Sendable {
        case searxng(instance: URL)
        case exa(apiKey: String)

        // A future byte-stream transport must enforce this limit as it reads, before buffering.
        static let maximumResponseBytes = 256 * 1024
        private static let maximumResults = 5

        fileprivate var destination: Destination? {
            switch self {
            case .searxng(let instance):
                guard var parts = URLComponents(url: instance, resolvingAgainstBaseURL: false),
                    parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false,
                    parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
                else { return nil }
                var path = parts.percentEncodedPath
                while path.last == "/" { path.removeLast() }
                if let slash = path.lastIndex(of: "/"),
                    path[path.index(after: slash)...].removingPercentEncoding == "search"
                {
                    path.removeSubrange(slash...)
                }
                path += "/search"
                parts.percentEncodedPath = path
                guard let endpoint = parts.url else { return nil }
                return Destination(provider: "SearXNG", endpoint: endpoint)
            case .exa(let key):
                guard !key.isEmpty, key.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
                return Destination(provider: "Exa", endpoint: URL(string: "https://api.exa.ai/search")!)
            }
        }

        private struct ExaQuery: Encodable {
            let query: String
            let numResults: Int
            let contents = ["highlights": ["maxCharacters": 2_048]]
        }

        fileprivate func prepare(_ http: inout URLRequest, query: String) throws {
            switch self {
            case .searxng:
                let allowed = CharacterSet(
                    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*-._")
                guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else {
                    throw URLError(.badURL)
                }
                http.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                let value = encoded.replacingOccurrences(of: "%20", with: "+")
                http.httpBody = Data("q=\(value)&format=json".utf8)
            case .exa(let key):
                guard http.url == destination?.endpoint else { throw URLError(.badURL) }
                http.setValue("application/json", forHTTPHeaderField: "Content-Type")
                http.setValue(key, forHTTPHeaderField: "x-api-key")
                http.httpBody = try JSONEncoder().encode(ExaQuery(query: query, numResults: Self.maximumResults))
            }
        }

        private struct Payload: Decodable {
            struct Row: Decodable {
                let title: String
                let url: String
                let content: String?
                let highlights: [String]?
            }
            private enum CodingKeys: CodingKey { case results }
            let results: [Row]

            init(from decoder: Decoder) throws {
                let envelope = try decoder.container(keyedBy: CodingKeys.self)
                var entries = try envelope.nestedUnkeyedContainer(forKey: .results)
                var rows: [Row] = []
                while !entries.isAtEnd && entries.currentIndex < Provider.maximumResults {
                    let entry = try entries.superDecoder()
                    if let row = try? Row(from: entry) { rows.append(row) }
                }
                results = rows
            }
        }

        fileprivate func decode(_ data: Data) throws -> [Result] {
            guard data.count <= Self.maximumResponseBytes else { throw URLError(.dataLengthExceedsMaximum) }
            let payload = try JSONDecoder().decode(Payload.self, from: data)
            return payload.results.map { row in
                let excerpt: String?
                switch self {
                case .searxng: excerpt = row.content
                case .exa: excerpt = row.highlights?.prefix(2).joined(separator: " ")
                }
                return Result(
                    title: Self.prefix(row.title, bytes: 256), url: row.url.utf8.count <= 2_048 ? row.url : "",
                    excerpt: excerpt.map { Self.prefix($0, bytes: 2_048) })
            }
        }

        private static func prefix(_ value: String, bytes: Int) -> String {
            var remaining = bytes
            let scalars = value.unicodeScalars.prefix { scalar in
                remaining -= scalar.utf8.count
                return remaining >= 0
            }
            return String(scalars)
        }
    }
}
