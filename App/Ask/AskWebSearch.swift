import Foundation
import HaloModels
import Synchronization

/// This boundary has no network implementation. The caller supplies the transport.
nonisolated struct AskWebSearch: Sendable {
    struct Destination: Equatable, Sendable {
        let provider: String
        let endpoint: URL
    }

    struct Review: Sendable {
        fileprivate let approval: Approval
        var query: String { approval.query }
        var destination: Destination { approval.destination }

        func approve() -> Approval { approval }
    }

    final class Approval: Sendable {
        private enum State { case ready, dispatched, received, cancelled }

        fileprivate let query: String
        fileprivate let destination: Destination
        fileprivate let configurationID: UUID
        fileprivate let permit: ModelEgressPolicy.Permit
        private let state = Mutex(State.ready)

        fileprivate init(
            query: String, destination: Destination, configurationID: UUID, permit: ModelEgressPolicy.Permit
        ) {
            self.query = query
            self.destination = destination
            self.configurationID = configurationID
            self.permit = permit
        }

        func cancel() { state.withLock { $0 = .cancelled } }

        fileprivate func beginDispatch() -> Bool {
            state.withLock {
                guard $0 == .ready else { return false }
                $0 = .dispatched
                return true
            }
        }

        fileprivate func acceptResponse() -> Bool {
            state.withLock {
                guard $0 == .dispatched else { return false }
                $0 = .received
                return true
            }
        }

        fileprivate func whileReceived(_ commit: () -> Bool) -> Bool {
            state.withLock { $0 == .received && commit() }
        }
    }

    struct Request: Sendable {
        let destination: Destination
        let http: URLRequest

        fileprivate init(destination: Destination, http: URLRequest) {
            self.destination = destination
            self.http = http
        }
    }

    struct Result: Sendable {
        let title: String
        let url: String
    }

    struct Citation: Equatable, Sendable {
        let title: String
        let url: URL?
        let provider: String
    }

    enum Response: Sendable {
        case results([Result])
        case redirect(URL)
    }

    typealias Transport = @Sendable (Request) async throws -> Response

    private struct QueryBody: Encodable {
        let query: String
    }

    private let destination: Destination
    private let configurationID = UUID()
    private let maximumQueryBytes: Int
    private let transport: Transport
    let egress: ModelEgressPolicy

    init?(
        provider: String, endpoint: URL, maximumQueryBytes: Int, egress: ModelEgressPolicy,
        transport: @escaping Transport
    ) {
        guard !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            maximumQueryBytes > 0,
            let components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == "https", components.host?.isEmpty == false,
            components.user == nil, components.password == nil, components.query == nil, components.fragment == nil
        else { return nil }
        destination = Destination(provider: provider, endpoint: endpoint)
        self.maximumQueryBytes = maximumQueryBytes
        self.egress = egress
        self.transport = transport
    }

    func review(query: String) -> Review? {
        let permit = egress.permit()
        guard query.utf8.count <= maximumQueryBytes,
            !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !query.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
            }),
            (try? egress.check(permit)) != nil
        else { return nil }
        return Review(
            approval: Approval(query: query, destination: destination, configurationID: configurationID, permit: permit)
        )
    }

    private func request(for approval: Approval) -> Request? {
        guard approval.configurationID == configurationID, approval.destination == destination,
            let body = try? JSONEncoder().encode(QueryBody(query: approval.query))
        else { return nil }
        var http = URLRequest(url: destination.endpoint)
        http.httpMethod = "POST"
        http.httpShouldHandleCookies = false
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.httpBody = body
        return Request(destination: destination, http: http)
    }

    func search(_ approval: Approval) async throws -> [Citation] {
        try Task.checkCancellation()
        guard let request = request(for: approval) else { throw CancellationError() }
        let response = try await egress.request(approval.permit) {
            guard approval.beginDispatch() else { throw CancellationError() }
            try egress.check(approval.permit)
            return try await transport(request)
        }
        try Task.checkCancellation()
        guard case .results(let results) = response else { throw URLError(.httpTooManyRedirects) }
        guard approval.acceptResponse(), canPublish(approval) else { throw CancellationError() }
        return results.map {
            Citation(title: $0.title, url: Self.citationURL($0.url), provider: request.destination.provider)
        }
    }

    func canPublish(_ approval: Approval) -> Bool {
        commitIfApproved(approval) {}
    }

    func commitIfApproved(_ approval: Approval, _ commit: () -> Void) -> Bool {
        guard approval.configurationID == configurationID else { return false }
        return approval.whileReceived {
            egress.commitIfAdmitted(approval.permit, commit)
        }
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
