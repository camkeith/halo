import Foundation
import HaloCore
import HaloModels
import Synchronization

/// Carries Halo's messages to one server over HTTPS (add-agent-tools D12). Every request passes `ModelEgressPolicy`, so
/// Offline refuses it or ends it, and nothing follows a redirect, keeps a cookie or fills a cache. One transport is one
/// session: closing it, or turning Offline on, ends it for good.
nonisolated final class MCPHTTPTransport: MCPTransport {
    private let address: URL
    /// Goes to `address` and nowhere else.
    private let token: String?
    private let egress: ModelEgressPolicy
    private let permit: ModelEgressPolicy.Permit
    private let configuration: @Sendable () -> URLSessionConfiguration
    private let closed = Mutex(false)

    var isOver: Bool { closed.withLock { $0 } }

    init(
        address: URL, token: String?, egress: ModelEgressPolicy,
        configuration: @escaping @Sendable () -> URLSessionConfiguration = { MCPHTTPTransport.configuration() }
    ) {
        self.address = address
        self.token = token
        self.egress = egress
        self.permit = egress.permit()
        self.configuration = configuration
    }

    static func configuration(seconds: TimeInterval = MCPProtocol.callSeconds) -> URLSessionConfiguration {
        let configuration = AskWebHTTPTransport.configuration()
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        return configuration
    }

    func exchange<Value: Sendable>(
        _ message: MCPOutgoing, headers: [String: String],
        read: @escaping @Sendable (MCPAnswer) async throws -> Value
    ) async throws -> Value {
        guard !isOver else { throw MCPFailure.notReached }
        return try await perform(request("POST", body: message.body, headers: headers), read)
    }

    func respond(_ body: Data, headers: [String: String]) async {
        guard !isOver else { return }
        try? await perform(request("POST", body: body, headers: headers)) { _ in }
    }

    func close(headers: [String: String]) async {
        closed.withLock { $0 = true }
        // Without a session id there is nothing to end.
        guard headers["Mcp-Session-Id"] != nil else { return }
        try? await perform(request("DELETE", body: nil, headers: headers)) { _ in }
    }

    private func request(_ method: String, body: Data?, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: address)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func perform<Value: Sendable>(
        _ request: URLRequest, _ read: @escaping @Sendable (MCPAnswer) async throws -> Value
    ) async throws -> Value {
        try await Self.send(
            request, configuration: configuration(), maximumBytes: MCPProtocol.toolListBytes, egress: egress,
            permit: permit
        ) { answer in
            var headers: [String: String] = [:]
            for (name, value) in answer.response.allHeaderFields {
                if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
            }
            return try await read(MCPAnswer(status: answer.status, headers: headers, body: answer.body))
        }
    }

    /// One request inside the egress policy. It throws an `MCPFailure`, and one that says that nothing left only when
    /// the request was never started or no connection was made.
    static func send<Value: Sendable>(
        _ request: URLRequest, configuration: URLSessionConfiguration, maximumBytes: Int, egress: ModelEgressPolicy,
        permit: ModelEgressPolicy.Permit,
        read: @escaping @Sendable (AskWebHTTPTransport.Answer) async throws -> Value
    ) async throws -> Value {
        let started = Mutex(false)
        do {
            return try await egress.request(permit) {
                try await AskWebHTTPTransport.answer(
                    to: request, configuration: configuration, maximumBytes: maximumBytes,
                    start: { resume in
                        egress.commitIfAdmitted(permit) {
                            started.withLock { $0 = true }
                            resume()
                        }
                    }, read: read)
            }
        } catch {
            guard started.withLock({ $0 }) else { throw egress.isOffline ? MCPFailure.offline : .notReached }
            throw failure(error)
        }
    }

    private static func failure(_ error: any Error) -> MCPFailure {
        switch error {
        case AskWebHTTPTransport.Failure.responseTooLarge: return .tooLarge
        case AskWebHTTPTransport.Failure.invalidResponse: return .malformed
        case let error as URLError:
            switch error.code {
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet,
                .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
                .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection, .dataNotAllowed,
                .internationalRoamingOff, .callIsActive:
                return .notReached
            case .timedOut: return .timedOut
            case .cancelled: return .cancelled
            default: return .dropped
            }
        default: return MCPFailure(error)
        }
    }
}
