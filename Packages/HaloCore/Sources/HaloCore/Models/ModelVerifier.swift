import CryptoKit
import Foundation

/// Why a model file failed verification. Every path is repository-relative.
public enum ModelIntegrityError: Error, Sendable, Equatable {
    case missingFile(path: String)
    case notRegularFile(path: String)
    /// An I/O error after the file was found, for example `EACCES` or `EIO`; never reported as a checksum failure.
    case unreadable(path: String)
    case sizeMismatch(path: String, expected: Int64, actual: Int64)
    case checksumMismatch(path: String)
}

/// Size and SHA-256 checks of model files against their manifest (add-model-store design.md D6).
/// Any Halo process may call it before loading a model.
public enum ModelVerifier {
    private static let readSize = 4 * 1024 * 1024

    /// Checks, in order: the file exists (`ENOENT` or `ENOTDIR` is `missingFile`; any other error, for example
    /// `EACCES` on a parent folder, is `unreadable`), no folder of its repository-relative path is a symbolic link,
    /// it is a regular file and not a symbolic link, has the manifest size, and has the manifest SHA-256.
    public static func verifyFile(_ file: ModelFile, at url: URL) throws(ModelIntegrityError) {
        try verifyFile(file, at: url, shouldPause: { false })
    }

    /// `verifyFile(_:at:)` that yields to dictation (add-llm-service D11): before each 4 MiB read it asks
    /// `shouldPause` and sleeps 50 ms at a time while it returns true.
    public static func verifyFile(
        _ file: ModelFile, at url: URL, shouldPause: () -> Bool
    ) throws(ModelIntegrityError) {
        try verifyFile(file, at: url, shouldPause: shouldPause, onRead: { _ in })
    }

    /// The seam behind the public calls; `onRead` sees the byte count of every read (tests count them).
    static func verifyFile(
        _ file: ModelFile, at url: URL, shouldPause: () -> Bool, onRead: (Int) -> Void
    ) throws(ModelIntegrityError) {
        let manager = FileManager.default
        do {
            _ = try manager.attributesOfItem(atPath: url.path)
        } catch let error as NSError where [ENOENT, ENOTDIR].contains(posixCode(of: error)) {
            throw .missingFile(path: file.path)
        } catch {
            throw .unreadable(path: file.path)
        }
        var folder = url.deletingLastPathComponent()
        for _ in file.path.split(separator: "/").dropLast() {
            let type = try? manager.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType
            if type == .typeSymbolicLink { throw .notRegularFile(path: file.path) }
            folder = folder.deletingLastPathComponent()
        }

        var url = url
        url.removeAllCachedResourceValues()
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        } catch {
            throw .unreadable(path: file.path)
        }
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw .notRegularFile(path: file.path)
        }
        guard let fileSize = values.fileSize else { throw .unreadable(path: file.path) }
        guard Int64(fileSize) == file.size else {
            throw .sizeMismatch(path: file.path, expected: file.size, actual: Int64(fileSize))
        }

        let digest: SHA256.Digest
        do {
            digest = try sha256(of: url, shouldPause: shouldPause, onRead: onRead)
        } catch {
            throw .unreadable(path: file.path)
        }
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        guard hex == file.sha256 else { throw .checksumMismatch(path: file.path) }
    }

    /// Verifies every manifest file of `spec` inside `directory` and throws the first failure.
    /// Files in `directory` that the manifest does not list are ignored.
    public static func verify(_ spec: ModelSpec, in directory: URL) throws(ModelIntegrityError) {
        try verify(spec, in: directory, shouldPause: { false })
    }

    /// `verify(_:in:)` with the pause condition of `verifyFile(_:at:shouldPause:)`.
    public static func verify(
        _ spec: ModelSpec, in directory: URL, shouldPause: () -> Bool
    ) throws(ModelIntegrityError) {
        for file in spec.files {
            try verifyFile(
                file, at: directory.appending(path: file.path, directoryHint: .notDirectory), shouldPause: shouldPause)
        }
    }

    private static func posixCode(of error: NSError) -> Int32 {
        Int32(truncatingIfNeeded: (error.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? 0)
    }

    private static let pauseInterval: TimeInterval = 0.05

    private static func sha256(
        of url: URL, shouldPause: () -> Bool, onRead: (Int) -> Void
    ) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            while shouldPause() { Thread.sleep(forTimeInterval: pauseInterval) }
            let chunk = try autoreleasepool { try handle.read(upToCount: readSize) }
            guard let chunk, !chunk.isEmpty else { break }
            onRead(chunk.count)
            hasher.update(data: chunk)
        }
        return hasher.finalize()
    }
}
