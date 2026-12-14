import Foundation
import HaloModels
import Synchronization

/// An offline `ModelFileSource` that serves known bytes per repository-relative path and records every call.
/// Its state sits behind a `Mutex`, so tests and the store may call it from any task.
final class FakeModelFileSource: ModelFileSource {
    struct Request: Equatable, Sendable {
        let repo: String
        let revision: String
        let path: String
    }

    enum FailurePoint: Sendable {
        case beforeWriting
        case afterWritingHalf
        /// Writes half the bytes, then fails as a full disk does.
        case outOfSpace
    }

    private struct State {
        var requests: [Request] = []
        var admissions: [(ModelEgressPolicy, ModelEgressPolicy.Permit)] = []
        var discardedRepos: [String] = []
        var failOnce: [String: FailurePoint] = [:]
        var wrongBytes: Set<String> = []
        var held: Set<String> = []
        var suspended: Set<String> = []
    }

    private let files: [String: Data]
    private let state = Mutex(State())
    private let holdDiscard: @Sendable () throws -> Void
    private let pauseCancellation: @Sendable () async -> Void

    init(
        files: [String: Data], holdDiscard: @escaping @Sendable () throws -> Void = {},
        pauseCancellation: @escaping @Sendable () async -> Void = {}
    ) {
        self.files = files
        self.holdDiscard = holdDiscard
        self.pauseCancellation = pauseCancellation
    }

    var requests: [Request] { state.withLock { $0.requests } }
    var admissions: [(ModelEgressPolicy, ModelEgressPolicy.Permit)] { state.withLock { $0.admissions } }
    var requestedPaths: [String] { requests.map(\.path) }
    var discardedRepos: [String] { state.withLock { $0.discardedRepos } }

    /// The next request for `path` fails (`URLError(.networkConnectionLost)`, or `CocoaError(.fileWriteOutOfSpace)` for
    /// `.outOfSpace`); later requests succeed.
    func failOnce(_ path: String, at point: FailurePoint) {
        state.withLock { $0.failOnce[path] = point }
    }

    /// Every request for `path` delivers bytes of the right size with the first byte changed.
    func serveWrongBytes(for path: String) {
        state.withLock { _ = $0.wrongBytes.insert(path) }
    }

    /// Requests for `path` deliver the right bytes again.
    func serveRightBytes(for path: String) {
        state.withLock { _ = $0.wrongBytes.remove(path) }
    }

    /// Requests for `path` write half the bytes, report that progress, then wait until `release(_:)`.
    func suspend(_ path: String) {
        state.withLock { _ = $0.held.insert(path) }
    }

    func release(_ path: String) {
        state.withLock { _ = $0.held.remove(path) }
    }

    /// Returns once a request for `path` waits at its suspended point.
    func waitUntilSuspended(_ path: String) async throws {
        while !state.withLock({ $0.suspended.contains(path) }) {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func download(
        repo: String, revision: String, path: String, to destination: URL, progress: Progress,
        egress: ModelEgressPolicy, permit: ModelEgressPolicy.Permit
    ) async throws {
        try egress.check(permit)
        let (failure, wrong, held) = state.withLock { state in
            state.admissions.append((egress, permit))
            state.requests.append(Request(repo: repo, revision: revision, path: path))
            return (
                state.failOnce.removeValue(forKey: path), state.wrongBytes.contains(path), state.held.contains(path)
            )
        }
        guard var data = files[path] else { throw URLError(.fileDoesNotExist) }
        if wrong, !data.isEmpty { data[data.startIndex] ^= 0xFF }
        progress.totalUnitCount = Int64(data.count)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        switch failure {
        case .beforeWriting:
            throw URLError(.networkConnectionLost)
        case .afterWritingHalf:
            try data.prefix(data.count / 2).write(to: destination)
            progress.completedUnitCount = Int64(data.count / 2)
            throw URLError(.networkConnectionLost)
        case .outOfSpace:
            try data.prefix(data.count / 2).write(to: destination)
            progress.completedUnitCount = Int64(data.count / 2)
            throw CocoaError(.fileWriteOutOfSpace)
        case nil:
            break
        }

        if held {
            try data.prefix(data.count / 2).write(to: destination)
            progress.completedUnitCount = Int64(data.count / 2)
            state.withLock { _ = $0.suspended.insert(path) }
            defer { state.withLock { _ = $0.suspended.remove(path) } }
            do {
                while state.withLock({ $0.held.contains(path) }) {
                    try await Task.sleep(for: .milliseconds(5))
                }
            } catch is CancellationError {
                await pauseCancellation()
                throw CancellationError()
            }
        }

        try Task.checkCancellation()
        try egress.check(permit)
        try data.write(to: destination)
        progress.completedUnitCount = Int64(data.count)
    }

    func discardPartialData(repo: String) throws {
        state.withLock { $0.discardedRepos.append(repo) }
        try holdDiscard()
    }
}
