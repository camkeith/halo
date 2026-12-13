import CryptoKit
import Darwin
import Foundation
import HaloCore

/// Copies a compiled model pin between explicitly selected roots while their writers are idle.
enum ShippingModelRelocation {
    enum Checkpoint { case copiedFile, verified, published }

    private static let scratchPrefix = ".relocation-"
    private static let claimAttribute = "io.github.camkeith.halo.model-relocation-v1"
    private static let payloadName = "payload"

    private struct Identity: Codable, Equatable {
        let device: dev_t
        let inode: ino_t
        let birthSeconds: Int
        let birthNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            birthSeconds = info.st_birthtimespec.tv_sec
            birthNanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

    private struct Claim: Codable, Equatable {
        let version: Int
        let name: String
        let model: Data
        let publisher: Identity
        let wrapper: Identity
        let payload: Identity
    }

    private struct Entry {
        let parent: FileHandle
        let name: String
        let identity: Identity
        let isDirectory: Bool

        func validate() throws {
            guard let info = try ShippingModelRelocation.named(name, in: parent),
                Identity(info) == identity,
                info.st_mode & S_IFMT == (isDirectory ? S_IFDIR : S_IFREG),
                info.st_uid == geteuid(), info.st_mode & 0o7777 == (isDirectory ? 0o700 : 0o600),
                isDirectory || info.st_nlink == 1
            else { throw POSIXError(.EINVAL) }
        }

        func remove() throws {
            try validate()
            if unlinkat(parent.fileDescriptor, name, isDirectory ? AT_REMOVEDIR : 0) != 0 {
                throw ShippingModelRelocation.failure()
            }
        }
    }

    /// Nil means the model has no completed legacy install. The destination and its ancestors must be trusted.
    static func copyInstalled(
        _ spec: ModelSpec, from legacyRoot: URL, to destinationRoot: URL,
        checkpoint: (Checkpoint) throws -> Void = { _ in }
    ) throws -> URL? {
        try requireSeparateRoots(legacyRoot, destinationRoot)
        let destination = ModelStoreLocation.installDirectory(for: spec, root: destinationRoot)
        guard let target = try directory(destinationRoot.path) else { throw POSIXError(.ENOENT) }
        let publisher = destination.deletingLastPathComponent()
        let name = destination.lastPathComponent
        let model = try fingerprint(spec)

        let existingPublisher = try directory(spec.org, in: target.fileDescriptor)
        if let existingPublisher {
            try retireAbandoned(spec, model: model, publisher: existingPublisher)
            if try directory(name, in: existingPublisher.fileDescriptor) != nil {
                try verifyInstall(spec, in: destination)
                try writeStamp(spec, install: destination, root: destinationRoot, rootHandle: target)
                return destination
            }
        }

        guard let source = try directory(legacyRoot.path),
            let sourcePublisher = try directory(spec.org, in: source.fileDescriptor),
            let install = try directory(name, in: sourcePublisher.fileDescriptor)
        else { return nil }

        let targetPublisher = try existingPublisher ?? ensureDirectory(spec.org, in: target)
        let publisherID = Identity(try status(targetPublisher))
        let scratchName = scratchPrefix + UUID().uuidString.lowercased()
        let wrapper = try createDirectory(scratchName, in: targetPublisher)
        let wrapperEntry = Entry(
            parent: targetPublisher, name: scratchName, identity: Identity(try status(wrapper)), isDirectory: true)
        guard flock(wrapper.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw failure() }
        var claimed = false
        var unclaimedPayload: Entry?
        defer {
            if claimed {
                try? retireStage(spec, model: model, name: scratchName, publisher: targetPublisher, wrapper: wrapper)
            } else {
                try? unclaimedPayload?.remove()
                try? wrapperEntry.remove()
            }
            withExtendedLifetime(wrapper) {}
        }
        let payload = try createDirectory(payloadName, in: wrapper)
        let payloadID = Identity(try status(payload))
        unclaimedPayload = Entry(parent: wrapper, name: payloadName, identity: payloadID, isDirectory: true)
        let claim = Claim(
            version: 1, name: scratchName, model: model, publisher: publisherID, wrapper: wrapperEntry.identity,
            payload: payloadID)
        try writeClaim(claim, in: wrapper)
        claimed = true
        guard fsync(wrapper.fileDescriptor) == 0, fsync(targetPublisher.fileDescriptor) == 0 else { throw failure() }
        try checkBinding(claim, name: scratchName, model: model, publisher: targetPublisher, wrapper: wrapper)
        guard try named(payloadName, in: wrapper).map(Identity.init) == payloadID else { throw POSIXError(.EINVAL) }
        let scratch = publisher.appending(path: scratchName + "/" + payloadName, directoryHint: .isDirectory)
        try excludeFromBackup(scratch)
        for file in spec.files {
            try copy(file, from: install, to: scratch.appending(path: file.path))
            try checkpoint(.copiedFile)
        }
        try verifyInstall(spec, in: scratch)
        try checkpoint(.verified)

        try checkBinding(claim, name: scratchName, model: model, publisher: targetPublisher, wrapper: wrapper)
        guard try named(payloadName, in: wrapper).map(Identity.init) == payloadID else { throw POSIXError(.EINVAL) }
        try excludeFromBackup(destinationRoot)
        if renameatx_np(
            wrapper.fileDescriptor, payloadName, targetPublisher.fileDescriptor, name,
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

    private static func fingerprint(_ spec: ModelSpec) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(spec)))
    }

    private static func createDirectory(_ name: String, in parent: FileHandle) throws -> FileHandle {
        guard mkdirat(parent.fileDescriptor, name, 0o700) == 0 else { throw failure() }
        guard let child = try directory(name, in: parent.fileDescriptor) else { throw POSIXError(.ENOENT) }
        guard fchmod(child.fileDescriptor, 0o700) == 0 else { throw failure() }
        return child
    }

    private static func status(_ handle: FileHandle) throws -> stat {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw failure() }
        return info
    }

    private static func named(_ name: String, in parent: FileHandle) throws -> stat? {
        var info = stat()
        if fstatat(parent.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
        if errno == ENOENT { return nil }
        throw failure()
    }

    // Use an independent file description so a second validation enumerates from the beginning.
    private static func names(in parent: FileHandle) throws -> [String] {
        guard let offset = MemoryLayout<dirent>.offset(of: \.d_name) else { throw POSIXError(.EINVAL) }
        let fd = openat(parent.fileDescriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw failure() }
        guard let listing = fdopendir(fd) else {
            let error = failure()
            _ = close(fd)
            throw error
        }
        defer { _ = closedir(listing) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(listing) else {
                if errno != 0 { throw failure() }
                return names
            }
            let length = Int(entry.pointee.d_namlen)
            guard length > 0, length < Int(entry.pointee.d_reclen) - offset else { throw POSIXError(.EINVAL) }
            let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(entry).advanced(by: offset), count: length)
            guard let name = String(bytes: bytes, encoding: .utf8) else { throw POSIXError(.EINVAL) }
            if name != "." && name != ".." { names.append(name) }
        }
    }

    private static func writeClaim(_ claim: Claim, in wrapper: FileHandle) throws {
        let bytes = try JSONEncoder().encode(claim)
        let result = bytes.withUnsafeBytes {
            fsetxattr(wrapper.fileDescriptor, claimAttribute, $0.baseAddress, $0.count, 0, XATTR_CREATE)
        }
        guard result == 0 else { throw failure() }
    }

    private static func readClaim(_ wrapper: FileHandle) throws -> Claim {
        let fd = wrapper.fileDescriptor
        let length = fgetxattr(fd, claimAttribute, nil, 0, 0, 0)
        guard (1...4096).contains(length) else { throw POSIXError(.EINVAL) }
        var bytes = Data(count: length)
        let count = bytes.withUnsafeMutableBytes {
            fgetxattr(fd, claimAttribute, $0.baseAddress, length, 0, 0)
        }
        guard count == length else { throw POSIXError(.EINVAL) }
        return try JSONDecoder().decode(Claim.self, from: bytes)
    }

    private static func checkBinding(
        _ claim: Claim, name: String, model: Data, publisher: FileHandle, wrapper: FileHandle
    ) throws {
        let info = try status(wrapper)
        guard claim.version == 1, claim.name == name, claim.model == model,
            claim.publisher == Identity(try status(publisher)),
            claim.wrapper == Identity(info), claim.payload.device == claim.publisher.device,
            claim.wrapper.device == claim.publisher.device, info.st_uid == geteuid(),
            info.st_mode & 0o7777 == 0o700, try named(name, in: publisher).map(Identity.init) == claim.wrapper,
            try readClaim(wrapper) == claim
        else { throw POSIXError(.EINVAL) }
    }

    private static func retireAbandoned(_ spec: ModelSpec, model: Data, publisher: FileHandle) throws {
        for name in try names(in: publisher) where name.hasPrefix(scratchPrefix) {
            let suffix = String(name.dropFirst(scratchPrefix.count))
            guard UUID(uuidString: suffix)?.uuidString.lowercased() == suffix,
                let wrapper = try? directory(name, in: publisher.fileDescriptor),
                flock(wrapper.fileDescriptor, LOCK_EX | LOCK_NB) == 0
            else { continue }
            defer { withExtendedLifetime(wrapper) {} }
            try retireStage(spec, model: model, name: name, publisher: publisher, wrapper: wrapper)
        }
    }

    private static func retireStage(
        _ spec: ModelSpec, model: Data, name: String, publisher: FileHandle, wrapper: FileHandle
    ) throws {
        // A malformed, replaced, or foreign claim is outside our cleanup domain.
        guard let claim = try? readClaim(wrapper),
            (try? checkBinding(claim, name: name, model: model, publisher: publisher, wrapper: wrapper)) != nil,
            let entries = try? removalPlan(spec, claim: claim, publisher: publisher, wrapper: wrapper)
        else { return }
        try checkBinding(claim, name: name, model: model, publisher: publisher, wrapper: wrapper)
        // Refuse a changed payload before removing any sibling, then recheck each exact unlink.
        for entry in entries { try entry.validate() }
        for entry in entries { try entry.remove() }
    }

    private static func removalPlan(
        _ spec: ModelSpec, claim: Claim, publisher: FileHandle, wrapper: FileHandle
    ) throws -> [Entry] {
        let names = try Self.names(in: wrapper)
        guard names == [] || names == [payloadName] else { throw POSIXError(.EINVAL) }
        var entries: [Entry] = []
        if let payload = try directory(payloadName, in: wrapper.fileDescriptor) {
            let info = try status(payload)
            guard Identity(info) == claim.payload, info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700 else {
                throw POSIXError(.EINVAL)
            }
            var files: [String: Int64] = [:]
            var folders: Set<String> = []
            for file in spec.files {
                files[file.path] = file.size
                var path = (file.path as NSString).deletingLastPathComponent
                while !path.isEmpty, folders.insert(path).inserted {
                    path = (path as NSString).deletingLastPathComponent
                }
            }
            try collectEntries(
                payload, prefix: "", files: files, folders: folders, device: claim.payload.device,
                entries: &entries)
            entries.append(Entry(parent: wrapper, name: payloadName, identity: claim.payload, isDirectory: true))
        }
        entries.append(Entry(parent: publisher, name: claim.name, identity: claim.wrapper, isDirectory: true))
        return entries
    }

    private static func collectEntries(
        _ root: FileHandle, prefix: String, files: [String: Int64], folders: Set<String>,
        device: dev_t, entries: inout [Entry]
    ) throws {
        for name in try names(in: root) {
            let relative = prefix + name
            guard let info = try named(name, in: root), info.st_dev == device, info.st_uid == geteuid() else {
                throw POSIXError(.EINVAL)
            }
            let identity = Identity(info)
            if folders.contains(relative) {
                guard info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o7777 == 0o700,
                    let child = try directory(name, in: root.fileDescriptor),
                    Identity(try status(child)) == identity
                else { throw POSIXError(.EINVAL) }
                try collectEntries(
                    child, prefix: relative + "/", files: files, folders: folders, device: device,
                    entries: &entries)
                entries.append(Entry(parent: root, name: name, identity: identity, isDirectory: true))
            } else {
                guard let limit = files[relative], info.st_mode & S_IFMT == S_IFREG,
                    info.st_mode & 0o7777 == 0o600, info.st_nlink == 1, info.st_size <= limit
                else { throw POSIXError(.EINVAL) }
                entries.append(Entry(parent: root, name: name, identity: identity, isDirectory: false))
            }
        }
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
