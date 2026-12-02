import Foundation
import HaloCore

/// What `ModelStore.verifyInstalled(_:)` found for one model.
public enum InstalledState: Sendable, Equatable {
    case notInstalled
    case verified(URL)
    /// The install directory failed verification and was moved back to its staging path.
    case corrupt(ModelIntegrityError)
}

/// Installs registry models under one root: download into staging, verify every file, then rename the staging
/// directory onto the install path in one step (add-model-store design.md D3, D6 to D8). An install directory is
/// never written again. Calls for one spec must not overlap, because both methods may move its directories;
/// `ResourceCoordinator` runs at most one per spec.
public struct ModelStore: Sendable {
    public let root: URL
    private let source: any ModelFileSource
    private let availableCapacity: @Sendable (URL) throws -> Int64

    private static let spaceMargin: Int64 = 1 << 30

    public init(
        root: URL, source: any ModelFileSource,
        availableCapacity: @escaping @Sendable (URL) throws -> Int64 = ModelStore.availableCapacityForImportantUsage
    ) {
        self.root = root
        self.source = source
        self.availableCapacity = availableCapacity
    }

    /// The store at `ModelStoreLocation.defaultRoot()`, downloading from the Hub.
    public static func live() -> ModelStore {
        let root = ModelStoreLocation.defaultRoot()
        return ModelStore(root: root, source: HubModelFileSource(root: root))
    }

    /// The volume's space for important use at `url`, or at its nearest existing parent.
    @usableFromInline static func availableCapacityForImportantUsage(_ url: URL) throws -> Int64 {
        var url = url
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            url = url.deletingLastPathComponent()
        }
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let capacity = values.volumeAvailableCapacityForImportantUsage else {
            throw CocoaError(.fileReadUnknown)
        }
        return capacity
    }

    /// Installs `spec` and returns its verified install directory.
    ///
    /// Throws `ModelStoreFailure` or `CancellationError`. Verified staged files are kept and never requested again;
    /// cancellation leaves staging in place for the next call. `onProgress` receives `(completed, spec.totalBytes)`.
    @concurrent public func install(
        _ spec: ModelSpec, onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        let manager = FileManager.default
        let installDirectory = ModelStoreLocation.installDirectory(for: spec, root: root)
        let staging = ModelStoreLocation.stagingDirectory(for: spec, root: root)

        // 1. Already installed and verified.
        if case .verified(let directory) = checkInstalled(spec) { return directory }

        // 2. Space for the files not yet verified in staging, plus the margin, before any request.
        let verifiedStaged = Set(
            spec.files.filter { (try? ModelVerifier.verifyFile($0, at: Self.url(of: $0, in: staging))) != nil }
                .map(\.path))
        let needed = spec.files.filter { !verifiedStaged.contains($0.path) }.reduce(0) { $0 + $1.size }
        let required = needed + Self.spaceMargin
        let available = try fileSystem { try availableCapacity(root) }
        guard available >= required else {
            throw ModelStoreFailure.insufficientSpace(requiredBytes: required, availableBytes: available)
        }

        // 3. The root, excluded from backup, and the staging directory.
        try fileSystem {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var rootURL = root
            try rootURL.setResourceValues(values)
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        }

        // 4. Download and verify each missing file.
        let total = spec.totalBytes
        var completed = spec.files.filter { verifiedStaged.contains($0.path) }.reduce(0) { $0 + $1.size }
        onProgress(completed, total)
        for file in spec.files where !verifiedStaged.contains(file.path) {
            try Task.checkCancellation()
            let destination = Self.url(of: file, in: staging)
            try fileSystem {
                if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
                try manager.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try await download(file, of: spec, to: destination, completedBefore: completed, onProgress: onProgress)
            do {
                try ModelVerifier.verifyFile(file, at: destination)
            } catch {
                try? manager.removeItem(at: destination)
                try? source.discardPartialData(repo: spec.repo)
                throw ModelStoreFailure.integrity(error)
            }
            completed += file.size
            onProgress(completed, total)
        }

        // 5. One rename makes the install visible. If another process installed it first, use that one.
        do {
            try manager.createDirectory(
                at: installDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.moveItem(at: staging, to: installDirectory)
        } catch {
            guard (try? ModelVerifier.verify(spec, in: installDirectory)) != nil else {
                throw ModelStoreFailure.fileSystem(description: String(describing: error))
            }
        }

        // 6. Drop the Hub cache for this repository and an empty staging parent.
        try? source.discardPartialData(repo: spec.repo)
        let stagingParent = staging.deletingLastPathComponent()
        if (try? manager.contentsOfDirectory(atPath: stagingParent.path))?.isEmpty == true {
            try? manager.removeItem(at: stagingParent)
        }

        // 7.
        return installDirectory
    }

    /// Verifies the install directory of `spec` without creating anything. A corrupt install is moved back to its
    /// staging path (replacing older staging), so the next `install` downloads only the files that fail.
    @concurrent public func verifyInstalled(_ spec: ModelSpec) async -> InstalledState {
        checkInstalled(spec)
    }

    private func checkInstalled(_ spec: ModelSpec) -> InstalledState {
        let manager = FileManager.default
        let installDirectory = ModelStoreLocation.installDirectory(for: spec, root: root)
        guard manager.fileExists(atPath: installDirectory.path) else { return .notInstalled }
        do {
            try ModelVerifier.verify(spec, in: installDirectory)
            return .verified(installDirectory)
        } catch {
            let staging = ModelStoreLocation.stagingDirectory(for: spec, root: root)
            do {
                if manager.fileExists(atPath: staging.path) { try manager.removeItem(at: staging) }
                try manager.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.moveItem(at: installDirectory, to: staging)
            } catch {
                HaloLog.models.error("could not move the corrupt install of \(spec.id, privacy: .public) to staging")
            }
            return .corrupt(error)
        }
    }

    /// Runs one source download, sampling its `Progress` every 250 ms into `onProgress`.
    private func download(
        _ file: ModelFile, of spec: ModelSpec, to destination: URL, completedBefore: Int64,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        let progress = Progress(totalUnitCount: file.size)
        let total = spec.totalBytes
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    while true {
                        try await Task.sleep(for: .milliseconds(250))
                        onProgress(completedBefore + min(max(progress.completedUnitCount, 0), file.size), total)
                    }
                }
                defer { group.cancelAll() }
                try await source.download(
                    repo: spec.repo, revision: spec.revision, path: file.path, to: destination, progress: progress)
            }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let failure = error as? ModelStoreFailure { throw failure }
            throw ModelStoreFailure.download(description: String(describing: error))
        }
    }

    private func fileSystem<T>(_ body: () throws -> T) throws(ModelStoreFailure) -> T {
        do {
            return try body()
        } catch {
            throw .fileSystem(description: String(describing: error))
        }
    }

    private static func url(of file: ModelFile, in directory: URL) -> URL {
        directory.appending(path: file.path, directoryHint: .notDirectory)
    }
}
