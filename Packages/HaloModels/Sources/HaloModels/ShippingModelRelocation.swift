import Darwin
import Foundation
import HaloCore

/// Copies a compiled model pin between explicitly selected roots while their writers are idle.
enum ShippingModelRelocation {
    enum Checkpoint { case verified, published }

    /// Nil means the model has no completed legacy install. The destination and its ancestors must be trusted.
    static func copyInstalled(
        _ spec: ModelSpec, from legacyRoot: URL, to destinationRoot: URL,
        checkpoint: (Checkpoint) throws -> Void = { _ in }
    ) throws -> URL? {
        try requireSeparateRoots(legacyRoot, destinationRoot)
        let manager = FileManager.default
        let destination = ModelStoreLocation.installDirectory(for: spec, root: destinationRoot)
        guard let target = try directory(destinationRoot.path) else { throw POSIXError(.ENOENT) }
        let publisher = destination.deletingLastPathComponent()
        let name = destination.lastPathComponent

        if let existingPublisher = try directory(spec.org, in: target.fileDescriptor),
            try directory(name, in: existingPublisher.fileDescriptor) != nil
        {
            try verifyInstall(spec, in: destination)
            try writeStamp(spec, install: destination, root: destinationRoot, rootHandle: target)
            return destination
        }

        guard let source = try directory(legacyRoot.path),
            let sourcePublisher = try directory(spec.org, in: source.fileDescriptor),
            let install = try directory(name, in: sourcePublisher.fileDescriptor)
        else { return nil }

        let targetPublisher = try ensureDirectory(spec.org, in: target)
        let scratchName = ".relocation-" + UUID().uuidString.lowercased()
        let scratch = publisher.appending(path: scratchName, directoryHint: .isDirectory)
        guard mkdirat(targetPublisher.fileDescriptor, scratchName, 0o700) == 0 else { throw failure() }
        defer { try? manager.removeItem(at: scratch) }
        try excludeFromBackup(scratch)
        for file in spec.files {
            try copy(file, from: install, to: scratch.appending(path: file.path))
        }
        try verifyInstall(spec, in: scratch)
        try checkpoint(.verified)

        try excludeFromBackup(destinationRoot)
        if renameatx_np(
            targetPublisher.fileDescriptor, scratchName, targetPublisher.fileDescriptor, name,
            UInt32(RENAME_EXCL)) != 0
        {
            guard errno == EEXIST, try directory(name, in: targetPublisher.fileDescriptor) != nil else {
                throw failure()
            }
        } else {
            try checkpoint(.published)
        }
        // A retry or a competing publisher gets the same full check. No legacy stamp participates.
        try verifyInstall(spec, in: destination)
        try writeStamp(spec, install: destination, root: destinationRoot, rootHandle: target)
        return destination
    }

    private static func requireSeparateRoots(_ source: URL, _ destination: URL) throws {
        let paths = [source, destination].map { $0.resolvingSymlinksInPath().standardizedFileURL.pathComponents }
        guard source.isFileURL, destination.isFileURL,
            !paths[0].starts(with: paths[1]), !paths[1].starts(with: paths[0])
        else { throw POSIXError(.EINVAL) }
    }

    private static func directory(_ name: String, in parent: Int32 = AT_FDCWD) throws -> FileHandle? {
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if descriptor >= 0 { return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true) }
        if errno == ENOENT { return nil }
        throw failure()
    }

    private static func ensureDirectory(_ name: String, in parent: FileHandle) throws -> FileHandle {
        let descriptor = parent.fileDescriptor
        guard mkdirat(descriptor, name, 0o700) == 0 || errno == EEXIST else { throw failure() }
        guard let result = try directory(name, in: descriptor) else { throw POSIXError(.ENOENT) }
        return result
    }

    private static func copy(_ file: ModelFile, from install: FileHandle, to destination: URL) throws {
        let components = file.path.components(separatedBy: "/")
        var parent = install
        for component in components.dropLast() {
            guard let child = try directory(component, in: parent.fileDescriptor) else {
                throw ModelIntegrityError.missingFile(path: file.path)
            }
            parent = child
        }
        let leaf = components[components.count - 1]
        let descriptor = openat(parent.fileDescriptor, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { throw ModelIntegrityError.missingFile(path: file.path) }
            if errno == ELOOP { throw ModelIntegrityError.notRegularFile(path: file.path) }
            throw failure()
        }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw failure() }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw ModelIntegrityError.notRegularFile(path: file.path)
        }
        guard info.st_size == file.size else {
            throw ModelIntegrityError.sizeMismatch(path: file.path, expected: file.size, actual: info.st_size)
        }
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let outputFD = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard outputFD >= 0 else { throw failure() }
        let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true)
        var remaining = file.size
        while remaining > 0, let bytes = try input.read(upToCount: Int(min(remaining, 1_048_576))), !bytes.isEmpty {
            try output.write(contentsOf: bytes)
            remaining -= Int64(bytes.count)
        }
        try output.synchronize()
        try output.close()
    }

    private static func verifyInstall(_ spec: ModelSpec, in install: URL) throws {
        try ModelVerifier.verify(spec, in: install)
        var expected = Set<String>()
        for file in spec.files {
            var info = stat()
            guard lstat(install.appending(path: file.path).path, &info) == 0 else {
                throw ModelIntegrityError.unreadable(path: file.path)
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw ModelIntegrityError.notRegularFile(path: file.path)
            }
            var path = file.path
            while !path.isEmpty, expected.insert(path).inserted { path = (path as NSString).deletingLastPathComponent }
        }
        guard let entries = FileManager.default.enumerator(atPath: install.path),
            Set(entries.compactMap { $0 as? String }) == expected
        else { throw POSIXError(.EINVAL) }
    }

    private static func writeStamp(
        _ spec: ModelSpec, install: URL, root: URL, rootHandle: FileHandle
    ) throws {
        try excludeFromBackup(root)
        let stamps = try ensureDirectory(".stamps", in: rootHandle)
        let publisher = try ensureDirectory(spec.org, in: stamps)
        let target = ModelStoreLocation.stampFile(for: spec, root: root)
        var info = stat()
        if fstatat(publisher.fileDescriptor, target.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw POSIXError(.EINVAL) }
        } else if errno != ENOENT {
            throw failure()
        }
        try VerifiedStamp.capture(spec: spec, directory: install).write(to: target)
    }

    private static func excludeFromBackup(_ path: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var path = path
        try path.setResourceValues(values)
    }

    private static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
