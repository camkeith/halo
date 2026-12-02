import Foundation
import HaloCore
import HuggingFace

/// Downloads registry files from `https://huggingface.co` with `swift-huggingface` (add-model-store design.md D5).
///
/// The host is explicit and no token is sent, so `HF_ENDPOINT`, `HF_TOKEN` and token files are never read. Partial
/// downloads live in `<root>/.hub` as `.incomplete` blobs, which the next call resumes with an HTTP range request.
public struct HubModelFileSource: ModelFileSource {
    private let client: HubClient
    private let cache: HubCache

    /// - Parameter session: tests pass a session with a `URLProtocol` stub; the default keeps nothing in a URL cache.
    public init(root: URL, session: URLSession = HubModelFileSource.uncachedSession()) {
        cache = HubCache(cacheDirectory: ModelStoreLocation.hubCacheDirectory(root: root))
        client = HubClient(
            session: session, host: URL(string: "https://huggingface.co")!, bearerToken: nil, cache: cache)
    }

    /// An ephemeral session with no `URLCache`, so no model file or Hub response lands in `URLCache.shared`.
    @usableFromInline static func uncachedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    public func download(
        repo: String, revision: String, path: String, to destination: URL, progress: Progress
    ) async throws {
        _ = try await client.downloadFile(
            at: path, from: try repoID(repo), to: destination, revision: revision, progress: progress)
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
