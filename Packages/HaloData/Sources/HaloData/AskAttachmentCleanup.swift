import Darwin
import Foundation

/// Access the library's Attachments entry relative to an open store root.
enum AskAttachmentCleanup {
    static func withDirectory<T>(
        at root: URL, _ body: (Int32) throws -> T
    ) throws -> T? {
        try withDirectory(at: root, create: false, completeProtection: false) { directory, _ in
            try body(directory)
        }
    }

    /// Flush the files' directory entries and the directory's own entry before publishing any blob rows.
    static func writeBatch(
        at root: URL, completeProtection: Bool, beforeSync: (Int32) throws -> Void, _ body: (Int32) throws -> Void
    ) throws {
        let synced: Void? = try withDirectory(
            at: root, create: true, completeProtection: completeProtection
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
        at root: URL, create: Bool, completeProtection: Bool, _ body: (Int32, Int32) throws -> T
    ) throws -> T? {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let rootFD = open(root.path, flags)
        guard rootFD >= 0 else { throw StoreError.fileSystem }
        defer { _ = close(rootFD) }
        var created = false
        if create {
            created = mkdirat(rootFD, AskStore.directoryName, 0o700) == 0
            guard created || errno == EEXIST else { throw StoreError.fileSystem }
        }
        let directory = openat(rootFD, AskStore.directoryName, flags)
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

    @discardableResult
    static func remove(_ name: String, in directory: Int32, keeping knownIDs: Set<String> = []) throws -> Bool {
        let suffix = ".haloatt"
        guard name.hasSuffix(suffix) else { return false }
        let id = String(name.dropLast(suffix.count))
        guard !knownIDs.contains(id), let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id else {
            return false
        }
        var entry = stat()
        guard fstatat(directory, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
            entry.st_mode & S_IFMT == S_IFREG, entry.st_nlink == 1
        else { return false }
        let leaf = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard leaf >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: leaf, closeOnDealloc: true)
        defer { try? handle.close() }
        var opened = stat()
        guard fstat(leaf, &opened) == 0, opened.st_dev == entry.st_dev, opened.st_ino == entry.st_ino,
            AttachmentFile.hasHeader(in: handle, fileID: uuid),
            fstatat(directory, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
            entry.st_dev == opened.st_dev, entry.st_ino == opened.st_ino, entry.st_nlink == 1
        else { return false }
        guard unlinkat(directory, name, 0) == 0 else {
            if errno == ENOENT { return false }
            throw StoreError.fileSystem
        }
        return true
    }
}
