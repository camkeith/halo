import Darwin
import Foundation

/// Inventory of the interim v1–v5 production library. Its open directory holds the
/// exclusive advisory lock even after a rename. The caller must quiesce older writers separately.
struct ShippingRelocationSource {
    private final class Lease {
        let library: FileHandle

        init(_ library: FileHandle) throws {
            guard flock(library.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
                if errno == EWOULDBLOCK { throw POSIXError(.EWOULDBLOCK) }
                throw StoreError.fileSystem
            }
            self.library = library
        }

        deinit {
            // Closing one descriptor can leave the lock held by another reference to the open file description.
            _ = flock(library.fileDescriptor, LOCK_UN)
        }
    }

    private let lease: Lease
    let files: [String]

    /// `applicationSupport` is the trusted system location. A missing production library returns nil.
    static func open(in applicationSupport: URL) throws -> Self? {
        guard applicationSupport.isFileURL else { throw StoreError.invalidPath }
        guard let support = try openDirectory(applicationSupport.path, in: AT_FDCWD),
            let app = try openDirectory("io.github.camkeith.halo", in: support.fileDescriptor),
            let library = try openDirectory("HaloData.noindex", in: app.fileDescriptor)
        else { return nil }

        let lease = try Lease(library)
        let directory = library.fileDescriptor
        var files: [String] = []
        for name in try names(in: directory) {
            switch name {
            case "halo.db", "halo.db-wal", "halo.db-shm", "recovery.bin":
                try checkFile(name, in: directory)
                if name != "halo.db-shm" { files.append(name) }
            case "Audio", "Staging":
                guard let child = try openDirectory(name, in: directory) else { throw StoreError.fileSystem }
                for audio in try names(in: child.fileDescriptor) {
                    let suffix = ".haloaudio"
                    let id = String(audio.dropLast(suffix.count))
                    guard audio.hasSuffix(suffix), UUID(uuidString: id)?.uuidString.lowercased() == id else {
                        throw StoreError.invalidPath
                    }
                    try checkFile(audio, in: child.fileDescriptor)
                    files.append("\(name)/\(audio)")
                }
            case "Exports.tmp":
                // Excluded from relocation. Verify the directory entry without reading its contents.
                var info = stat()
                guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw StoreError.fileSystem }
                guard info.st_mode & S_IFMT == S_IFDIR else { throw StoreError.invalidPath }
            default:
                throw StoreError.invalidPath
            }
        }
        guard files.contains("halo.db") else { throw StoreError.invalidPath }
        return Self(lease: lease, files: files.sorted())
    }

    func openRootFile(_ name: String) throws -> FileHandle {
        guard ["halo.db", "halo.db-wal", "recovery.bin"].contains(name), files.contains(name) else {
            throw StoreError.invalidPath
        }
        let descriptor = openat(lease.library.fileDescriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw StoreError.fileSystem }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw StoreError.fileSystem }
        guard Self.isSingleLinkFile(info) else { throw StoreError.invalidPath }
        return file
    }

    private static func openDirectory(_ name: String, in parent: Int32) throws -> FileHandle? {
        var expected = stat()
        if fstatat(parent, name, &expected, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw StoreError.fileSystem
        }
        guard expected.st_mode & S_IFMT == S_IFDIR else { throw StoreError.invalidPath }
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw StoreError.fileSystem }
        let directory = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var actual = stat()
        guard fstat(descriptor, &actual) == 0 else { throw StoreError.fileSystem }
        guard expected.st_dev == actual.st_dev, expected.st_ino == actual.st_ino else {
            throw StoreError.invalidPath
        }
        return directory
    }

    private static func checkFile(_ name: String, in directory: Int32) throws {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw StoreError.fileSystem }
        guard isSingleLinkFile(info) else { throw StoreError.invalidPath }
    }

    private static func isSingleLinkFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1
    }

    private static func names(in directory: Int32) throws -> [String] {
        guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name) else { throw StoreError.fileSystem }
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
            // readdir can return shorter records than the SDK's fixed-size dirent value.
            let length = Int(entry.pointee.d_namlen)
            guard length > 0, length < Int(entry.pointee.d_reclen) - nameOffset else {
                throw StoreError.invalidPath
            }
            let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(entry).advanced(by: nameOffset), count: length)
            guard let name = String(bytes: bytes, encoding: .utf8) else { throw StoreError.invalidPath }
            if name != "." && name != ".." { names.append(name) }
        }
    }
}
