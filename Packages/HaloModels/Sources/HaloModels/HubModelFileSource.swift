import Foundation
import HaloCore
import HuggingFace
import Synchronization

/// Downloads registry files from `https://huggingface.co` with `swift-huggingface` (add-model-store design.md D5).
///
/// The host is explicit and no token is sent, so `HF_ENDPOINT`, `HF_TOKEN` and token files are never read. Partial
/// downloads live in `<root>/.hub` as `.incomplete` blobs, which the next call resumes with an HTTP range request.
public struct HubModelFileSource: ModelFileSource {
    private let configuration: URLSessionConfiguration
    private let host: URL
    private let cache: HubCache

    /// - Parameter session: tests can supply a configuration with a `URLProtocol` stub via a session.
    public init(root: URL, session: URLSession? = nil) {
        self.init(root: root, configuration: session?.configuration ?? Self.uncachedConfiguration())
    }

    init(root: URL, configuration: URLSessionConfiguration, host: URL = URL(string: "https://huggingface.co")!) {
        self.host = host
        cache = HubCache(cacheDirectory: ModelStoreLocation.hubCacheDirectory(root: root))
        // The Hub uses this configuration for metadata and copies it into the streaming GET session.
        let configuration = configuration.copy() as! URLSessionConfiguration
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.protocolClasses = [HubDownloadAdmission.self] + (configuration.protocolClasses ?? [])
        self.configuration = configuration
    }

    /// An ephemeral session with no `URLCache`, so no model file or Hub response lands in `URLCache.shared`.
    /// `Accept-Language` is fixed to `en`, so a request does not carry the user's preferred languages and region
    /// (CFNetwork would otherwise send them; the Privacy Policy's model download wording relies on this).
    static func uncachedConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = ["Accept-Language": "en"]
        return configuration
    }

    public func download(
        repo: String, revision: String, path: String, to destination: URL, progress: Progress,
        egress: ModelEgressPolicy, permit: ModelEgressPolicy.Permit
    ) async throws {
        try Task.checkCancellation()
        try egress.check(permit)
        let admission = HubDownloadAdmission.Attempt(host: host, egress: egress, permit: permit)
        let attemptHost = HubDownloadAdmission.begin(admission)
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            HubDownloadAdmission.end(attemptHost)
        }
        let client = HubClient(session: session, host: attemptHost, bearerToken: nil, cache: cache)
        // Translate a stale attempt even if the Hub wraps the protocol's refusal or retries its HEAD as a GET.
        do {
            _ = try await client.downloadFile(
                at: path, from: try repoID(repo), to: destination, revision: revision, progress: progress)
        } catch {
            try egress.check(permit)
            throw error
        }
        try egress.check(permit)
    }

    /// Removes `<root>/.hub/models--<org>--<name>` and its lock folder, so a bad blob is never served again.
    public func discardPartialData(repo: String) throws {
        let repoDirectory = cache.repoDirectory(repo: try repoID(repo), kind: .model)
        let manager = FileManager.default
        for url in [repoDirectory, cache.lockPath(for: repoDirectory)] where manager.fileExists(atPath: url.path) {
            try manager.removeItem(at: url)
        }
    }

    private func repoID(_ repo: String) throws -> Repo.ID {
        guard let id = Repo.ID(rawValue: repo) else {
            throw ModelStoreFailure.download(description: "invalid repository id \(repo)")
        }
        return id
    }
}

/// A refusal-only protocol. Allowed requests still use Foundation's HTTP loader and the Hub's streaming delegate.
/// Hub copies the session configuration into its streaming session, so both HEAD and GET recheck on redirects.
/// The original request's fragment identifies the attempt across redirects. HTTP never sends fragments.
private final class HubDownloadAdmission: URLProtocol, @unchecked Sendable {
    // Exact HTTPS file-delivery hosts documented by Hugging Face. No wildcard, Xet API or upload endpoints.
    private static let downloadHosts: Set<String> = [
        "us.aws.cdn.hf.co", "us.gcp.cdn.hf.co", "cdn-lfs-us-1.hf.co", "cdn-lfs-eu-1.hf.co",
        "cdn-lfs.hf.co", "cas-bridge.xethub.hf.co",
    ]

    final class Attempt: Sendable {
        fileprivate let host: URL
        private let egress: ModelEgressPolicy
        private let permit: ModelEgressPolicy.Permit
        private let refused = Mutex(false)

        init(host: URL, egress: ModelEgressPolicy, permit: ModelEgressPolicy.Permit) {
            self.host = host
            self.egress = egress
            self.permit = permit
        }

        func admits(_ request: URLRequest) -> Bool {
            refused.withLock { refused in
                guard !refused, egress.admits(permit), permitsDestination(request) else {
                    refused = true
                    return false
                }
                return true
            }
        }

        private func permitsDestination(_ request: URLRequest) -> Bool {
            guard let url = request.url, let destinationHost = url.host?.lowercased(),
                url.user == nil, url.password == nil
            else { return false }
            let defaultPort = url.scheme == "https" ? 443 : 80
            if url.scheme == host.scheme, destinationHost == host.host,
                (url.port ?? defaultPort) == (host.port ?? defaultPort)
            {
                return true
            }
            // The SDK's HEAD intentionally stops at the Hub to keep the pinned metadata.
            return request.httpMethod == "GET" && url.scheme == "https" && (url.port ?? 443) == 443
                && downloadHosts.contains(destinationHost)
        }
    }

    private static let attempts = Mutex<[String: Attempt]>([:])

    static func begin(_ attempt: Attempt) -> URL {
        let id = UUID().uuidString
        attempts.withLock { $0[id] = attempt }
        var components = URLComponents(url: attempt.host, resolvingAgainstBaseURL: true)!
        components.fragment = id
        return components.url!
    }

    static func end(_ host: URL) {
        guard let id = host.fragment else { return }
        attempts.withLock { _ = $0.removeValue(forKey: id) }
    }

    // A request without its originating task cannot establish admission. In particular, do not use a
    // fragment from the redirect target as authority to select another attempt.
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canInit(with task: URLSessionTask) -> Bool {
        guard let request = task.currentRequest, let id = task.originalRequest?.url?.fragment,
            let attempt = attempts.withLock({ $0[id] })
        else { return true }
        return !attempt.admits(request)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }
}
