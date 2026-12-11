import Foundation

/// Where model files come from: `HubModelFileSource` in the app, a fake in tests so `make test` stays offline
/// (add-model-store design.md D5).
public protocol ModelFileSource: Sendable {
    /// Downloads `path` of `repo` at the commit `revision` to `destination`, continuing from partial data an earlier
    /// attempt kept. `progress` counts the file's bytes. Network sources must check the supplied admission
    /// before dispatch and on every continuation, including redirects.
    func download(
        repo: String, revision: String, path: String, to destination: URL, progress: Progress,
        egress: ModelEgressPolicy, permit: ModelEgressPolicy.Permit
    ) async throws

    /// Removes every partial or cached download of `repo`, so its next download starts from the first byte.
    func discardPartialData(repo: String) throws
}
