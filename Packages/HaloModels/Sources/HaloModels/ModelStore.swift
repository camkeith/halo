import Darwin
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
    private let root: URL
    private let source: any ModelFileSource
    let egress: ModelEgressPolicy
    private let availableCapacity: @Sendable (URL) throws -> Int64

    var createInstallParent: @Sendable (URL) throws -> Void = {
        try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true)
    }

    private static let spaceMargin: Int64 = 1 << 30

    public init(
        root: URL, source: any ModelFileSource, egress: ModelEgressPolicy,
        availableCapacity: @escaping @Sendable (URL) throws -> Int64 = ModelStore.availableCapacityForImportantUsage
    ) {
        self.root = root
        self.source = source
        self.egress = egress
        self.availableCapacity = availableCapacity
    }

    /// The store at `ModelStoreLocation.defaultRoot()`, downloading from the Hub.
    public static func live(egress: ModelEgressPolicy) -> ModelStore {
        let root = ModelStoreLocation.defaultRoot()
        return ModelStore(root: root, source: HubModelFileSource(root: root), egress: egress)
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

    /// The volume's space for important use at the store root, or nil when it cannot be read.
    public func availableBytes() -> Int64? {
        try? availableCapacity(root)
    }

    /// Installs `spec` and returns its verified install directory.
    ///
    /// Throws `ModelStoreFailure` or `CancellationError`. Verified staged files are kept and never requested again;
    /// cancellation leaves staging in place for the next call. `onProgress` receives `(completed, spec.totalBytes)`.
    /// Hashing waits between 4 MiB reads while `shouldPause` returns true (add-llm-service D11). A verified install
    /// gets a fresh stamp (D11).
    @concurrent public func install(
        _ spec: ModelSpec, shouldPause: @escaping @Sendable () -> Bool = { false },
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        try await install(spec, permit: egress.permit(), shouldPause: shouldPause, onProgress: onProgress)
    }

    @concurrent func install(
        _ spec: ModelSpec, permit: ModelEgressPolicy.Permit, shouldPause: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        try checkTransfer(permit)
        let manager = FileManager.default
        let installDirectory = ModelStoreLocation.installDirectory(for: spec, root: root)
        let staging = ModelStoreLocation.stagingDirectory(for: spec, root: root)

        // 1. Already installed and verified. A corrupt install that could not be moved to staging would make the
        //    rename in step 5 fail after a full download, so fail now.
        switch checkInstalled(spec, shouldPause: shouldPause) {
        case .verified(let directory): return directory
        case .corrupt where manager.fileExists(atPath: installDirectory.path):
            throw ModelStoreFailure.fileSystem(description: "the corrupt install could not be moved to staging")
        case .corrupt, .notInstalled: break
        }

        // 2. Space for the files not yet verified in staging, plus the margin, before any request.
        let verifiedStaged = Set(
            spec.files.filter {
                (try? ModelVerifier.verifyFile($0, at: Self.url(of: $0, in: staging), shouldPause: shouldPause)) != nil
            }
            .map(\.path))
        let needed = spec.files.filter { !verifiedStaged.contains($0.path) }.reduce(0) { $0 + $1.size }
        let required = needed + Self.spaceMargin
        let available = try fileSystem { try availableCapacity(root) }
        guard available >= required else {
            throw ModelStoreFailure.insufficientSpace(requiredBytes: required, availableBytes: available)
        }

        // 3. The root, excluded from backup, and the staging directory.
        try checkTransfer(permit)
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
            try checkTransfer(permit)
            let destination = Self.url(of: file, in: staging)
            try fileSystem {
                if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
                try manager.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try await download(
                file, of: spec, to: destination, permit: permit, completedBefore: completed, onProgress: onProgress)
            do {
                try ModelVerifier.verifyFile(file, at: destination, shouldPause: shouldPause)
            } catch {
                try? manager.removeItem(at: destination)
                try? source.discardPartialData(repo: spec.repo)
                throw ModelStoreFailure.integrity(error)
            }
            completed += file.size
            onProgress(completed, total)
        }

        // 5. Drop staged items the manifest does not list (a repaired install may carry some), then one rename
        //    makes the install visible. If another process installed it first, use that one.
        try checkTransfer(permit)
        var listed: Set<String> = [""]
        for file in spec.files {
            var path = file.path
            while !path.isEmpty, listed.insert(path).inserted { path = (path as NSString).deletingLastPathComponent }
        }
        let entries = manager.enumerator(atPath: staging.path)?.allObjects as? [String] ?? []
        try fileSystem {
            for entry in entries
            where !listed.contains(entry) && listed.contains((entry as NSString).deletingLastPathComponent) {
                try manager.removeItem(at: staging.appending(path: entry))
            }
        }
        try checkTransfer(permit)
        do {
            try createInstallParent(installDirectory.deletingLastPathComponent())
            // Both paths are on the store volume. Never copy across volumes or replace another install.
            try egress.commitPromotion(permit) {
                guard renamex_np(staging.path, installDirectory.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch ModelEgressPolicy.Refusal.offline {
            throw ModelStoreFailure.offline
        } catch {
            guard (try? ModelVerifier.verify(spec, in: installDirectory, shouldPause: shouldPause)) != nil else {
                throw ModelStoreFailure.fileSystem(description: String(describing: error))
            }
        }
        writeStamp(spec)

        // 6. Drop the Hub cache for this repository, then each bookkeeping folder that is now empty (`rmdir`
        //    removes only an empty folder, so another model's install in progress keeps its files).
        try? source.discardPartialData(repo: spec.repo)
        let hub = ModelStoreLocation.hubCacheDirectory(root: root)
        for directory in [
            staging.deletingLastPathComponent(), staging.deletingLastPathComponent().deletingLastPathComponent(),
            hub.appending(path: ".locks", directoryHint: .isDirectory), hub,
        ] {
            _ = rmdir(directory.path)
        }

        // 7. Return the install directory.
        return installDirectory
    }

    /// Verifies the install directory of `spec` without creating anything but its stamp. A corrupt install is moved
    /// back to its staging path (replacing older staging), so the next `install` downloads only the files that fail.
    /// Hashing waits while `shouldPause` returns true; a verified install gets a fresh stamp (add-llm-service D11).
    @concurrent public func verifyInstalled(
        _ spec: ModelSpec, shouldPause: @escaping @Sendable () -> Bool = { false }
    ) async -> InstalledState {
        checkInstalled(spec, shouldPause: shouldPause)
    }

    /// `.verified` when the install directory of `spec` still matches the stamp of its last full verification, so
    /// no hashing is needed; nil when there is no stamp or it does not match (add-llm-service D11). Only `stat` runs.
    public func checkStamp(_ spec: ModelSpec) -> InstalledState? {
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        guard let stamp = VerifiedStamp.read(from: ModelStoreLocation.stampFile(for: spec, root: root)),
            stamp.matches(spec: spec, directory: directory)
        else { return nil }
        return .verified(directory)
    }

    /// Deletes the install directory, the staging directory and the stamp of `spec`, and drops that repository's Hub
    /// cache. Other models are left in place. An install directory is removed, never edited.
    @concurrent public func remove(_ spec: ModelSpec) async throws {
        try await remove(spec, forRedownload: nil)
    }

    @concurrent func remove(_ spec: ModelSpec, forRedownload permit: ModelEgressPolicy.Permit?) async throws {
        if let permit { try egress.check(permit) }
        let manager = FileManager.default
        let rootPath = root.standardizedFileURL.path
        let directories = [
            ModelStoreLocation.installDirectory(for: spec, root: root),
            ModelStoreLocation.stagingDirectory(for: spec, root: root),
            ModelStoreLocation.stampFile(for: spec, root: root),
        ]
        try fileSystem {
            for directory in directories {
                let path = directory.standardizedFileURL.path
                guard path != rootPath, path.hasPrefix(rootPath + "/") else {
                    throw ModelStoreFailure.fileSystem(description: "the model directory is outside the store")
                }
                if manager.fileExists(atPath: path) { try manager.removeItem(at: directory) }
            }
        }
        try source.discardPartialData(repo: spec.repo)
    }

    /// Bytes of regular files already in staging for `spec`, or 0 when staging does not exist.
    public func stagedByteCount(_ spec: ModelSpec) -> Int64 {
        let staging = ModelStoreLocation.stagingDirectory(for: spec, root: root)
        guard
            let enumerator = FileManager.default.enumerator(
                at: staging, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles])
        else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true, let size = values?.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    private func checkInstalled(_ spec: ModelSpec, shouldPause: () -> Bool) -> InstalledState {
        let manager = FileManager.default
        let installDirectory = ModelStoreLocation.installDirectory(for: spec, root: root)
        guard manager.fileExists(atPath: installDirectory.path) else { return .notInstalled }
        do {
            try ModelVerifier.verify(spec, in: installDirectory, shouldPause: shouldPause)
            writeStamp(spec)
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

    /// Records the stamp of a fully verified install. A stamp that cannot be written only costs a full hash later.
    private func writeStamp(_ spec: ModelSpec) {
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        do {
            try VerifiedStamp.capture(spec: spec, directory: directory)
                .write(to: ModelStoreLocation.stampFile(for: spec, root: root))
        } catch {
            HaloLog.models.error("could not write the stamp of \(spec.id, privacy: .public)")
        }
    }

    /// Runs one source download, sampling its `Progress` every 250 ms into `onProgress`.
    private func download(
        _ file: ModelFile, of spec: ModelSpec, to destination: URL, permit: ModelEgressPolicy.Permit,
        completedBefore: Int64,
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
                try await egress.request(permit) {
                    try await source.download(
                        repo: spec.repo, revision: spec.revision, path: file.path, to: destination,
                        progress: progress, egress: egress, permit: permit)
                }
            }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if error as? ModelEgressPolicy.Refusal == .offline { throw ModelStoreFailure.offline }
            if let failure = error as? ModelStoreFailure { throw failure }
            // The disk filled up during the download (add-llm-service D12): the rest of this file still needs room.
            if Self.isOutOfSpace(error as NSError) {
                let remaining = file.size - min(max(progress.completedUnitCount, 0), file.size)
                throw ModelStoreFailure.insufficientSpace(
                    requiredBytes: remaining, availableBytes: (try? availableCapacity(root)) ?? 0)
            }
            throw ModelStoreFailure.download(description: String(describing: error))
        }
    }

    private func checkTransfer(_ permit: ModelEgressPolicy.Permit) throws {
        try Task.checkCancellation()
        do {
            try egress.checkAdmission(permit)
        } catch ModelEgressPolicy.Refusal.offline {
            throw ModelStoreFailure.offline
        }
    }

    /// `ENOSPC` or Cocoa's out-of-space write error, here or in an underlying error.
    private static func isOutOfSpace(_ error: NSError) -> Bool {
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return isOutOfSpace(underlying)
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
