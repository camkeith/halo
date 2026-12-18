import Darwin
import Foundation
import HaloCore
import os

nonisolated final class VaultRoot: Sendable {
    private let directory: Descriptor
    private let identity: Identity
    private let boundary: Identity
    private let protectedDirectories: [Descriptor]
    private let excluded: Set<Identity>
    private let created = OSAllocatedUnfairLock(initialState: [String: String]())
    private let staging: Bool
    private let flags: @Sendable (stat) -> UInt32

    // The caller supplies the app's protected library, container and internal roots.
    // Keep those directories open too, so their identities cannot be recycled mid-operation.
    convenience init(
        picked: URL, protecting protectedURLs: [URL],
        inspectFlags: @escaping @Sendable (stat) -> UInt32 = { $0.st_flags }
    ) throws {
        let name = picked.lastPathComponent
        guard name == "/" || (VaultPathPolicy.isInputComponent(name) && !VaultPathPolicy.isPackage(name)) else {
            throw VaultPathError.invalidPath
        }
        let (directory, protectedDirectories) = try Self.withoutMaterializing {
            (try Self.openDirectory(picked), try protectedURLs.map(Self.openDirectory))
        }
        try self.init(
            directory, boundary: nil, protecting: protectedDirectories, staging: false, inspectFlags: inspectFlags)
    }

    private init(
        _ directory: Descriptor, boundary: Identity?, protecting protectedDirectories: [Descriptor],
        staging: Bool, inspectFlags: @escaping @Sendable (stat) -> UInt32
    ) throws {
        let info = try Self.status(directory)
        self.directory = directory
        identity = Identity(info)
        self.boundary = boundary ?? identity
        self.protectedDirectories = protectedDirectories
        excluded = try Set(protectedDirectories.map { Identity(try Self.status($0)) })
        self.staging = staging
        flags = inspectFlags
        try Self.withoutMaterializing {
            try checkFilesystem(directory)
            try validateAncestry(of: directory)
        }
    }

    struct Inventory: Equatable, Sendable {
        fileprivate(set) var files: [String] = []
        fileprivate(set) var directories: [String] = []
        fileprivate(set) var skipped: [String] = []
    }

    struct Staging: Sendable {
        let name: String
        let root: VaultRoot

        fileprivate init(name: String, root: VaultRoot) {
            self.name = name
            self.root = root
        }
    }

    enum ScanError: Error { case limitExceeded }

    private final class DirectoryStream {
        private let stream: UnsafeMutablePointer<DIR>

        init(in parent: Descriptor) throws {
            // dup would share the borrowed descriptor's directory offset across scans.
            let fd = openat(parent.fd, ".", VaultRoot.directoryFlags)
            guard fd >= 0 else { throw VaultPathError.io }
            guard let stream = fdopendir(fd) else {
                close(fd)
                throw VaultPathError.io
            }
            self.stream = stream
        }

        deinit { closedir(stream) }

        func next() throws -> String? {
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { throw VaultPathError.io }
                    return nil
                }
                let length = Int(entry.pointee.d_namlen)
                let decoded = withUnsafeBytes(of: entry.pointee.d_name) {
                    String(validating: $0.prefix(length), as: UTF8.self)
                }
                guard let name = decoded else { throw VaultPathError.invalidPath }
                if name != ".", name != ".." { return name }
            }
        }
    }

    struct PossibleRemnants: Error {}

    /// Names only. Never open or remove a possible leftover without a matching receipt.
    func checkForStageRemnants() throws {
        try Self.withoutMaterializing {
            try validateAncestry(of: directory)
            let stream = try DirectoryStream(in: directory)
            while let name = try stream.next() {
                if name.hasPrefix(".halo-vault-stage-"), Self.validChild(name) {
                    throw PossibleRemnants()
                }
            }
        }
    }

    /// Metadata only. Reopen payloads through withReadableFile after planning.
    func scan(
        maxDepth: Int = 64, maxEntries: Int = 100_000, waitForWork: @Sendable () async throws -> Void = {}
    ) async throws -> Inventory {
        var inventory = Inventory()
        var remaining = min(maxEntries, 100_000)
        var bytes = 32 * 1024 * 1024

        func visit(_ parent: Descriptor, prefix: String, depth: Int) async throws {
            var names: [(name: String, key: String)] = []
            var ambiguous = Set<String>()
            do {
                try await waitForWork()
                try Task.checkCancellation()
                let stream = try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) {
                    try Self.withoutMaterializing {
                        try validateAncestry(of: parent)
                        return try DirectoryStream(in: parent)
                    }
                }
                var seen = Set<String>()
                var atEnd = false
                while !atEnd {
                    try await waitForWork()
                    try Task.checkCancellation()
                    // VFS materialization policy is thread-local. Each synchronous batch owns its policy.
                    try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) {
                        try Self.withoutMaterializing {
                            try validateAncestry(of: parent)
                            for _ in 0..<32 {
                                guard let name = try stream.next() else {
                                    atEnd = true
                                    break
                                }
                                remaining -= 1
                                bytes -= prefix.utf8.count + name.utf8.count
                                guard remaining >= 0, bytes >= 0 else { throw ScanError.limitExceeded }
                                let key = VaultPathPolicy.key(name)
                                names.append((name, key))
                                if !seen.insert(key).inserted { ambiguous.insert(key) }
                            }
                        }
                    }
                }
            }

            var index = names.startIndex
            while index < names.endIndex {
                try await waitForWork()
                try Task.checkCancellation()
                let nextDirectory: (descriptor: Descriptor, path: String)? = try await VaultWorkTrace.exportUnit(
                    waitForWork: waitForWork
                ) {
                    try Self.withoutMaterializing {
                        try validateAncestry(of: parent)
                        for _ in 0..<8 where index < names.endIndex {
                            let (name, key) = names[index]
                            index += 1
                            let path = prefix + name
                            guard VaultPathPolicy.isInputComponent(name), !VaultPathPolicy.isPackage(name),
                                !ambiguous.contains(key)
                            else {
                                inventory.skipped.append(path)
                                continue
                            }
                            var info = stat()
                            guard fstatat(parent.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                                throw VaultPathError.io
                            }
                            guard !excluded.contains(Identity(info)), info.st_dev == identity.device,
                                info.st_flags & UInt32(UF_HIDDEN) == 0, (try? checkAvailability(info)) != nil
                            else {
                                inventory.skipped.append(path)
                                continue
                            }
                            if Self.isDirectory(info) {
                                guard depth < min(maxDepth, 64) else { throw ScanError.limitExceeded }
                                let child = try openChildDirectory(name, in: parent)
                                guard Identity(try Self.status(child)) == Identity(info) else {
                                    throw VaultPathError.unsupportedObject
                                }
                                inventory.directories.append(path)
                                return (child, path)
                            }
                            if (try? requireOrdinaryFile(info)) != nil {
                                inventory.files.append(path)
                            } else {
                                inventory.skipped.append(path)
                            }
                        }
                        return nil
                    }
                }
                if let nextDirectory {
                    try await visit(nextDirectory.descriptor, prefix: nextDirectory.path + "/", depth: depth + 1)
                }
            }
            try await waitForWork()
            try Task.checkCancellation()
            try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) {
                try Self.withoutMaterializing { try validateAncestry(of: parent) }
            }
        }

        try await visit(directory, prefix: "", depth: 0)
        inventory.files = try await Self.sortInventoryPaths(inventory.files, waitForWork: waitForWork)
        inventory.directories = try await Self.sortInventoryPaths(inventory.directories, waitForWork: waitForWork)
        inventory.skipped = try await Self.sortInventoryPaths(inventory.skipped, waitForWork: waitForWork)
        try Task.checkCancellation()
        return inventory
    }

    /// Keep the receipt's String order while making both sorting and merging interruptible.
    private static func sortInventoryPaths(
        _ paths: [String], waitForWork: @Sendable () async throws -> Void
    ) async throws -> [String] {
        let batchSize = 512
        var runs: [[String]] = []
        for start in stride(from: 0, to: paths.count, by: batchSize) {
            try await waitForWork()
            try Task.checkCancellation()
            let end = min(start + batchSize, paths.count)
            runs.append(try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) { paths[start..<end].sorted() })
        }

        while runs.count > 1 {
            var merged: [[String]] = []
            for index in stride(from: 0, to: runs.count - 1, by: 2) {
                let left = runs[index]
                let right = runs[index + 1]
                let count = left.count + right.count
                var run: [String] = []
                run.reserveCapacity(count)
                var lhs = 0
                var rhs = 0
                while run.count < count {
                    try await waitForWork()
                    try Task.checkCancellation()
                    try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) {
                        for _ in 0..<min(batchSize, count - run.count) {
                            if rhs == right.count || (lhs < left.count && !(right[rhs] < left[lhs])) {
                                run.append(left[lhs])
                                lhs += 1
                            } else {
                                run.append(right[rhs])
                                rhs += 1
                            }
                        }
                    }
                }
                merged.append(run)
            }
            if !runs.count.isMultiple(of: 2), let last = runs.last { merged.append(last) }
            runs = merged
        }
        return runs.first ?? []
    }

    /// Inspect metadata without opening the final object for payload access.
    @discardableResult
    func inspect(_ path: String) throws -> stat {
        try Self.withoutMaterializing {
            let (parent, name) = try parentAndName(path)
            let info = try metadata(name, in: parent)
            if Self.isDirectory(info) {
                return try Self.status(openChildDirectory(name, in: parent))
            }
            try requireOrdinaryFile(info)
            return info
        }
    }

    /// The borrowed descriptor is valid only during the synchronous callback.
    func withReadableFile<T>(_ path: String, _ body: (Int32) throws -> T) throws -> T {
        try Self.withoutMaterializing {
            let (parent, name) = try parentAndName(path)
            let before = try metadata(name, in: parent)
            try requireOrdinaryFile(before)
            let file = try Descriptor(openat(parent.fd, name, O_RDONLY | O_NONBLOCK | O_NOCTTY | Self.noLinks))
            let after = try Self.status(file)
            try checkAvailability(after)
            try requireOrdinaryFile(after)
            guard Identity(before) == Identity(after) else { throw VaultPathError.unsupportedObject }
            try validateAncestry(of: parent)
            return try withExtendedLifetime(file) { try body(file.fd) }
        }
    }

    /// Makes a completed staging directory the visible generation. The name must be absent.
    /// An existing entry is left untouched, including when this loses a race to create it.
    func publish(stage: Staging, as visible: String) throws {
        guard !staging, stage.root.boundary == boundary, VaultNameAllocator.isPortable(visible),
            visible != VaultSnapshotWriter.historyDirectory, visible != VaultGenerationManifest.fileName
        else { throw VaultPathError.invalidPath }
        try Self.withoutMaterializing {
            let stageDir = try openChildDirectory(stage.name, in: directory)
            guard Identity(try Self.status(stageDir)) == stage.root.identity else {
                throw VaultPathError.unsupportedObject
            }
            let manifest = try metadata(VaultGenerationManifest.fileName, in: stageDir)
            try requireOrdinaryFile(manifest)
            if (try? metadata(visible, in: directory)) != nil { throw VaultPathError.invalidPath }
            guard renameatx_np(directory.fd, stage.name, directory.fd, visible, UInt32(RENAME_EXCL)) == 0 else {
                throw VaultPathError.io
            }
        }
    }

    /// Create a new private directory, never adopt or overwrite an existing entry.
    func makeStaging(in parentPath: String? = nil) throws -> Staging {
        try Self.withoutMaterializing {
            let parent = try parentPath.map { try walk(VaultPathPolicy.components($0)) } ?? directory
            let name = ".halo-vault-stage-\(UUID().uuidString.lowercased())"
            let opened = try createPrivateDirectory(name, in: parent)
            return Staging(
                name: name,
                root: try VaultRoot(
                    opened, boundary: boundary, protecting: protectedDirectories, staging: true, inspectFlags: flags)
            )
        }
    }

    /// Create a new portable folder in staging. The parent must already exist.
    func makeDirectory(_ path: String) throws {
        try requirePortableStagingPath(path)
        try Self.withoutMaterializing {
            let (parent, name) = try parentAndName(path)
            let child = try createPrivateDirectory(name, in: parent)
            let stamp = try Self.stamp(Self.status(child))
            created.withLock { $0[path] = stamp }
        }
    }

    /// Removes one ordinary file from staging. A directory, link, or missing name is not a recursive delete.
    func removeRegularFile(_ path: String) throws {
        try requirePortableStagingPath(path)
        try Self.withoutMaterializing {
            let (parent, name) = try parentAndName(path)
            let info: stat
            do {
                info = try metadata(name, in: parent)
            } catch VaultPathError.io where errno == ENOENT {
                return
            }
            try requireOrdinaryFile(info)
            guard unlinkat(parent.fd, name, 0) == 0 else { throw VaultPathError.io }
            created.withLock { $0[path] = nil }
        }
    }

    /// A write capability is available only for a staging root, and only for a new portable file.
    func withNewFile<T>(_ path: String, _ body: (Int32) throws -> T) throws -> T {
        try requirePortableStagingPath(path)
        return try Self.withoutMaterializing {
            let (parent, name) = try parentAndName(path)
            try validateAncestry(of: parent)
            let file = try Descriptor(
                openat(parent.fd, name, O_WRONLY | O_CREAT | O_EXCL | Self.noLinks, mode_t(0o600)))
            let info = try Self.status(file)
            try requireOrdinaryFile(info)
            created.withLock { $0[path] = Self.stamp(info) }
            try validateAncestry(of: parent)
            return try withExtendedLifetime(file) { try body(file.fd) }
        }
    }

    private func requirePortableStagingPath(_ path: String) throws {
        guard staging, try VaultPathPolicy.components(path).allSatisfy(VaultNameAllocator.isPortable) else {
            throw VaultPathError.invalidPath
        }
    }

    private func createPrivateDirectory(_ name: String, in parent: Descriptor) throws -> Descriptor {
        try validateAncestry(of: parent)
        guard mkdirat(parent.fd, name, 0o700) == 0 else { throw VaultPathError.io }
        let opened = try openChildDirectory(name, in: parent)
        let info = try Self.status(opened)
        guard info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else {
            throw VaultPathError.unsupportedObject
        }
        return opened
    }

    private func parentAndName(_ path: String) throws -> (Descriptor, String) {
        let parts = try VaultPathPolicy.components(path)
        guard let name = parts.last else { throw VaultPathError.invalidPath }
        return (try walk(parts.dropLast()), name)
    }

    private func walk(_ parts: some Sequence<String>) throws -> Descriptor {
        try validateAncestry(of: directory)
        var current = directory
        for part in parts { current = try openChildDirectory(part, in: current) }
        return current
    }

    private func metadata(_ name: String, in parent: Descriptor) throws -> stat {
        var info = stat()
        guard fstatat(parent.fd, name, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0 else { throw VaultPathError.io }
        try checkAvailability(info)
        return info
    }

    private func openChildDirectory(_ name: String, in parent: Descriptor) throws -> Descriptor {
        guard !VaultPathPolicy.isPackage(name) else { throw VaultPathError.unsupportedObject }
        let before = try metadata(name, in: parent)
        guard !excluded.contains(Identity(before)) else { throw VaultPathError.protectedStorage }
        guard Self.isDirectory(before) else { throw VaultPathError.unsupportedObject }
        let opened = try Descriptor(openat(parent.fd, name, Self.directoryFlags))
        let after = try Self.status(opened)
        guard Identity(before) == Identity(after), after.st_dev == identity.device else {
            throw VaultPathError.unsupportedObject
        }
        try validateAncestry(of: opened)
        return opened
    }

    private func validateAncestry(of start: Descriptor) throws {
        var current = start
        var info = try Self.status(start)
        var sawRoot = false
        var sawBoundary = false
        while true {
            try checkAvailability(info)
            let id = Identity(info)
            guard !excluded.contains(id) else { throw VaultPathError.protectedStorage }
            sawRoot = sawRoot || id == identity
            sawBoundary = sawBoundary || id == boundary
            let fd = openat(current.fd, "..", Self.directoryFlags)
            // App Sandbox refuses the folder above the one the person picked (add-macos-testflight D9). The app's own
            // containers stay open to it, so a protected folder is always met before that refusal.
            if fd < 0, errno == EPERM, HaloEdition.isAppStore, sawRoot, sawBoundary { return }
            let parent = try Descriptor(fd)
            let parentInfo = try Self.status(parent)
            if Identity(parentInfo) == id { break }
            current = parent
            info = parentInfo
        }
        guard sawRoot, sawBoundary else { throw VaultPathError.unsupportedObject }
    }

    private func checkAvailability(_ info: stat) throws {
        if (info.st_flags | flags(info)) & UInt32(SF_DATALESS) != 0 { throw VaultPathError.unavailable }
    }

    private func requireOrdinaryFile(_ info: stat) throws {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_dev == identity.device else {
            throw VaultPathError.unsupportedObject
        }
    }

    private func checkFilesystem(_ directory: Descriptor) throws {
        var filesystem = statfs()
        guard fstatfs(directory.fd, &filesystem) == 0, filesystem.f_flags & UInt32(MNT_LOCAL) != 0 else {
            throw VaultPathError.unsupportedFilesystem
        }
        let field = filesystem.f_fstypename
        let name = withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard name == "apfs" || name == "hfs" else { throw VaultPathError.unsupportedFilesystem }
    }

    private static let noLinks = O_NOFOLLOW_ANY | O_CLOEXEC
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | noLinks

    private static func openDirectory(_ url: URL) throws -> Descriptor {
        guard url.isFileURL, url.host == nil || url.host == "localhost" else { throw VaultPathError.invalidPath }
        return try url.withUnsafeFileSystemRepresentation { path in
            guard let path, path[0] == 47 else { throw VaultPathError.invalidPath }
            return try Descriptor(open(path, directoryFlags))
        }
    }

    private static func status(_ descriptor: Descriptor) throws -> stat {
        var info = stat()
        guard fstat(descriptor.fd, &info) == 0 else { throw VaultPathError.io }
        return info
    }

    private static func isDirectory(_ info: stat) -> Bool { info.st_mode & S_IFMT == S_IFDIR }

    // Applies from the first path lookup through the last payload read, not just to preflight metadata.
    private static func withoutMaterializing<T>(_ body: () throws -> T) throws -> T {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(type, scope)
        guard previous >= 0, setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
            throw VaultPathError.unsupportedFilesystem
        }
        defer { _ = setiopolicy_np(type, scope, previous) }
        return try body()
    }

    private struct Identity: Hashable, Sendable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private final class Descriptor: Sendable {
        let fd: Int32

        init(_ fd: Int32) throws {
            guard fd >= 0 else { throw VaultPathError.io }
            self.fd = fd
        }

        deinit { close(fd) }
    }
}

nonisolated extension VaultRoot {
    // A copied tree and a reused inode must not inherit retirement authority.
    private static func stamp(_ info: stat) -> String {
        let birth = info.st_birthtimespec
        return "\(info.st_dev):\(info.st_ino):\(info.st_gen):\(birth.tv_sec):\(birth.tv_nsec)"
    }

    var creationEvidence: [String: String] { created.withLock { $0 } }

    func directoryStamp() throws -> String {
        try Self.stamp(Self.status(directory))
    }

    static func ownedStamp(_ info: stat) throws -> String {
        guard info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw VaultPathError.unsupportedObject }
        return stamp(info)
    }

    private static func validChild(_ name: String) -> Bool {
        let prefix = ".halo-vault-stage-"
        if name.hasPrefix(prefix), let id = UUID(uuidString: String(name.dropFirst(prefix.count))) {
            return name == prefix + id.uuidString.lowercased()
        }
        return VaultNameAllocator.isPortable(name)
    }

    /// Missing means ENOENT only. A link, inaccessible entry or non-directory is a conflict.
    func managedChild(_ name: String) throws -> VaultRoot? {
        guard !staging, Self.validChild(name) else { throw VaultPathError.invalidPath }
        return try Self.withoutMaterializing {
            try validateAncestry(of: directory)
            var info = stat()
            if fstatat(directory.fd, name, &info, AT_SYMLINK_NOFOLLOW_ANY) != 0 {
                guard errno == ENOENT else { throw VaultPathError.io }
                return nil
            }
            let child = try openChildDirectory(name, in: directory)
            guard try Self.ownedStamp(info) == Self.stamp(Self.status(child)) else {
                throw VaultPathError.unsupportedObject
            }
            return try VaultRoot(
                child, boundary: boundary, protecting: protectedDirectories, staging: true, inspectFlags: flags)
        }
    }

    @discardableResult
    func install(
        _ stage: Staging, as visible: String, replacing old: VaultRoot?,
        admit: () throws -> ContinuousClock.Instant = { .now }
    ) throws -> ContinuousClock.Instant {
        guard !staging, stage.root.boundary == boundary, VaultNameAllocator.isPortable(visible) else {
            throw VaultPathError.invalidPath
        }
        return try Self.withoutMaterializing {
            try validateAncestry(of: directory)
            guard try Self.ownedStamp(metadata(stage.name, in: directory)) == stage.root.directoryStamp() else {
                throw VaultPathError.unsupportedObject
            }
            if let old {
                guard try Self.ownedStamp(metadata(visible, in: directory)) == old.directoryStamp() else {
                    throw VaultPathError.unsupportedObject
                }
            }
            let operation = UInt32(old == nil ? RENAME_EXCL : RENAME_SWAP)
            let time = try admit()
            return try VaultWorkTrace.measure(startingAt: time) {
                guard renameatx_np(directory.fd, stage.name, directory.fd, visible, operation) == 0 else {
                    let failure = errno
                    if old != nil, failure == ENOTSUP || failure == EOPNOTSUPP {
                        throw VaultPathError.unsupportedReplacement
                    }
                    throw VaultPathError.io
                }
                return time
            }
        }
    }

    func syncDirectory() throws {
        guard fsync(directory.fd) == 0 else { throw VaultPathError.io }
    }

    /// Only after the whole remaining inventory matches a receipt or live creation evidence.
    func unlinkOwned(_ path: String, stamp: String, directory isFolder: Bool) throws {
        try Self.withoutMaterializing {
            let parent: Descriptor
            let name: String
            if staging {
                try requirePortableStagingPath(path)
                (parent, name) = try parentAndName(path)
            } else {
                guard isFolder, path.hasPrefix(".halo-vault-stage-"), Self.validChild(path) else {
                    throw VaultPathError.invalidPath
                }
                try validateAncestry(of: directory)
                (parent, name) = (directory, path)
            }
            let info = try metadata(name, in: parent)
            guard try Self.ownedStamp(info) == stamp, Self.isDirectory(info) == isFolder else {
                throw VaultPathError.unsupportedObject
            }
            if !isFolder { try requireOrdinaryFile(info) }
            guard unlinkat(parent.fd, name, isFolder ? AT_REMOVEDIR : 0) == 0 else { throw VaultPathError.io }
        }
    }

    func payloadHandle(_ path: String) throws -> FileHandle {
        try withReadableFile(path) { fd in
            let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
            guard copy >= 0 else { throw VaultPathError.io }
            return FileHandle(fileDescriptor: copy, closeOnDealloc: true)
        }
    }

    static func readChunk(_ handle: FileHandle) throws -> Data? {
        try withoutMaterializing { try handle.read(upToCount: 65_536) }
    }
}
