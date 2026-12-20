import Darwin
import Foundation

/// Access the library's Attachments entry relative to an open store root.
enum AskAttachmentCleanup {
    // The store root survives creation or replacement of the Attachments entry. Independent opens get
    // independent BSD locks, including two LocalStore actors in the same process.
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    static func openRoot(at root: URL) throws -> FileHandle {
        let fd = open(root.path, directoryFlags)
        guard fd >= 0 else { throw StoreError.fileSystem }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func publicationLease(at root: URL) async throws -> FileHandle {
        // A sweep can suspend while checkpointing. Wait for its lock off the cooperative executor.
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                let fd = open(root.path, directoryFlags | O_SHLOCK)
                guard fd >= 0 else {
                    continuation.resume(throwing: StoreError.fileSystem)
                    return
                }
                continuation.resume(returning: FileHandle(fileDescriptor: fd, closeOnDealloc: true))
            }
        }
    }

    static func sweepLease(at root: URL) throws -> FileHandle? {
        let fd = open(root.path, directoryFlags | O_EXLOCK | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == EWOULDBLOCK { return nil }
            throw StoreError.fileSystem
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Unlocks before closing. A child process that is starting holds a copy of the descriptor until its exec, and
    /// closing only this one would leave the lock held through that copy.
    static func release(_ lease: FileHandle) {
        _ = flock(lease.fileDescriptor, LOCK_UN)
        try? lease.close()
    }

    static func withDirectory<T>(
        at root: URL, _ body: (Int32) throws -> T
    ) throws -> T? {
        try withDirectory(parent: openRoot(at: root), body)
    }

    static func withDirectory<T>(parent: FileHandle, _ body: (Int32) throws -> T) throws -> T? {
        try withDirectory(parent: parent, create: false, completeProtection: false) { directory, _ in
            try body(directory)
        }
    }

    /// Flush the files' directory entries and the directory's own entry before publishing any blob rows.
    static func writeBatch(
        parent: FileHandle, completeProtection: Bool, beforeSync: (Int32) throws -> Void, _ body: (Int32) throws -> Void
    ) throws {
        let synced: Void? = try withDirectory(
            parent: parent, create: true, completeProtection: completeProtection
        ) { dir, parent in
            try body(dir)
            // A previous attempt may have created Attachments but failed to sync its parent.
            for fd in [dir, parent] {
                try beforeSync(fd)
                guard fsync(fd) == 0, fcntl(fd, F_FULLFSYNC) == 0 else { throw StoreError.fileSystem }
            }
        }
        guard synced != nil else { throw StoreError.fileSystem }
    }

    private static func withDirectory<T>(
        parent: FileHandle, create: Bool, completeProtection: Bool, _ body: (Int32, Int32) throws -> T
    ) throws -> T? {
        defer { withExtendedLifetime(parent) {} }
        let rootFD = parent.fileDescriptor
        var created = false
        if create {
            created = mkdirat(rootFD, AskStore.directoryName, 0o700) == 0
            guard created || errno == EEXIST else { throw StoreError.fileSystem }
        }
        let directory = openat(rootFD, AskStore.directoryName, directoryFlags)
        guard directory >= 0 else {
            // No attachment directory, or the entry is not a real directory. Leave it alone.
            if errno == ENOENT || errno == ENOTDIR || errno == ELOOP { return nil }
            throw StoreError.fileSystem
        }
        defer { _ = close(directory) }
        if created {
            guard fchmod(directory, 0o700) == 0 else { throw StoreError.fileSystem }
        }
        if create && completeProtection { try AttachmentFile.setCompleteProtection(directory) }
        return try body(directory, rootFD)
    }

    static func names(in directory: Int32) throws -> [String] {
        let copy = fcntl(directory, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { throw StoreError.fileSystem }
        guard let entries = fdopendir(copy) else {
            _ = close(copy)
            throw StoreError.fileSystem
        }
        defer { _ = closedir(entries) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(entries) else {
                if errno != 0 { throw StoreError.fileSystem }
                return names
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                bytes.bindMemory(to: CChar.self).baseAddress.flatMap { String(validatingCString: $0) }
            }
            if let name { names.append(name) }
        }
    }

    struct Candidate: Equatable {
        let name: String
        let device: dev_t
        let inode: ino_t
        let generation: UInt32
        let birthSeconds: Int
        let birthNanoseconds: Int
    }

    static func candidates(in directory: Int32, keeping knownIDs: Set<String>) throws -> [Candidate] {
        try names(in: directory).compactMap { name in
            withCandidate(name, in: directory, keeping: knownIDs) { $0 }
        }
    }

    @discardableResult
    static func remove(_ name: String, in directory: Int32, matching candidate: Candidate? = nil) throws -> Bool {
        try withCandidate(name, in: directory) { current in
            guard candidate == nil || candidate == current else { return false }
            guard unlinkat(directory, name, 0) == 0 else {
                if errno == ENOENT { return false }
                throw StoreError.fileSystem
            }
            return true
        } ?? false
    }

    private static func withCandidate<T>(
        _ name: String, in directory: Int32, keeping knownIDs: Set<String> = [], _ body: (Candidate) throws -> T
    ) rethrows -> T? {
        let suffix = ".haloatt"
        guard name.hasSuffix(suffix) else { return nil }
        let id = String(name.dropLast(suffix.count))
        guard !knownIDs.contains(id), let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id else {
            return nil
        }
        var entry = stat()
        guard fstatat(directory, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
            entry.st_mode & S_IFMT == S_IFREG, entry.st_nlink == 1
        else { return nil }
        let leaf = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard leaf >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: leaf, closeOnDealloc: true)
        defer { try? handle.close() }
        var opened = stat()
        guard fstat(leaf, &opened) == 0, opened.st_dev == entry.st_dev, opened.st_ino == entry.st_ino,
            AttachmentFile.hasHeader(in: handle, fileID: uuid),
            fstatat(directory, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
            entry.st_dev == opened.st_dev, entry.st_ino == opened.st_ino, entry.st_nlink == 1
        else { return nil }
        return try body(
            Candidate(
                name: name, device: opened.st_dev, inode: opened.st_ino, generation: opened.st_gen,
                birthSeconds: opened.st_birthtimespec.tv_sec, birthNanoseconds: opened.st_birthtimespec.tv_nsec))
    }
}
