import Foundation

/// Pings services and logs each outcome; the app's launch diagnostic (design.md D6).
public enum ServicePingCheck {
    public static func run(_ clients: [ServiceClient]) async -> [ServiceKind: Result<PingReply, ServiceClientError>] {
        await withTaskGroup(of: (ServiceKind, Result<PingReply, ServiceClientError>).self) { group in
            for client in clients {
                group.addTask { (client.kind, await ping(client)) }
            }
            var results: [ServiceKind: Result<PingReply, ServiceClientError>] = [:]
            for await (kind, result) in group {
                results[kind] = result
            }
            return results
        }
    }

    private static func ping(_ client: ServiceClient) async -> Result<PingReply, ServiceClientError> {
        let kind = client.kind
        let clock = ContinuousClock()
        let start = clock.now
        do {
            let reply = try await client.ping()
            let ms = (clock.now - start) / .milliseconds(1)
            HaloLog.xpc.notice(
                "ping ok service=\(kind.rawValue, privacy: .public) rtt_ms=\(ms, format: .fixed(precision: 2)) version=\(reply.version, privacy: .public) build=\(reply.build, privacy: .public) pid=\(reply.processID)"
            )
            return .success(reply)
        } catch {
            let failure = error as? ServiceClientError ?? .connectionFailed(description: String(describing: error))
            HaloLog.xpc.error(
                "ping failed service=\(kind.rawValue, privacy: .public) error=\(String(describing: failure), privacy: .private)"
            )
            return .failure(failure)
        }
    }
}
