import Darwin
import Foundation
private import GRDBSQLite

/// The single participating writer or relocation reader of a pinned interim library directory.
final class ShippingLibraryLease: Sendable {
    struct Identity: Codable, Equatable {
        let device: dev_t
        let inode: ino_t
        let born: Int
        let nanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            born = info.st_birthtimespec.tv_sec
            nanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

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

    /// SQLite owns this reference until its underlying database files are closed.
    func retainThroughClose(of connection: OpaquePointer?) throws {
        guard let connection else { throw StoreError.fileSystem }
        // A function destructor runs after B-tree teardown, including when sqlite3_close_v2
        // defers that teardown until the last prepared statement is finalized.
        let result = sqlite3_create_function_v2(
            connection, "halo_retain_writer_lease", 0, SQLITE_UTF8 | SQLITE_DIRECTONLY,
            Unmanaged.passRetained(self).toOpaque(),
            { context, _, _ in sqlite3_result_null(context) }, nil, nil,
            { lease in
                if let lease { Unmanaged<ShippingLibraryLease>.fromOpaque(lease).release() }
            })
        // SQLite invokes the destructor even when function registration fails.
        guard result == SQLITE_OK else { throw StoreError.fileSystem }
    }

    /// The writer's existing root and its ancestors must remain stable for the lifetime of the store.
    static func open(at root: URL) throws -> Self {
        guard root.isFileURL, let directory = try openDirectory(root.path, in: AT_FDCWD) else {
            throw StoreError.invalidPath
        }
        let lease = try Self(directory)
        var named = stat()
        var opened = stat()
        guard fstatat(AT_FDCWD, root.path, &named, AT_SYMLINK_NOFOLLOW) == 0,
            fstat(directory.fileDescriptor, &opened) == 0,
            named.st_dev == opened.st_dev, named.st_ino == opened.st_ino
        else { throw StoreError.invalidPath }
        return lease
    }

    static func openDirectory(_ name: String, in parent: Int32) throws -> FileHandle? {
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
}

/// Inventory of the interim v1–v5 production library. Its open directory holds the
/// exclusive advisory lock even after a rename. The caller must quiesce older writers separately.
struct ShippingRelocationSource {
    static let audioFolders = ["Audio", "Staging"]
    private static let pendingFolder = "PendingDictationAudio"
    var hasDictationJournal: Bool { snapshotInputs[DictationJournalDatabase.filename] != nil }

    struct FileGeneration: Encodable, Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init?(_ info: stat) {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private struct AudioDirectory {
        let handle: FileHandle
        let entries: [String: FileGeneration]
    }

    private let lease: ShippingLibraryLease
    private let snapshotInputs: [String: FileGeneration]
    private let audioDirectories: [String: AudioDirectory]
    let files: [String]

    /// `applicationSupport` is the trusted system location. A missing production library returns nil.
    static func open(in applicationSupport: URL) throws -> Self? {
        guard applicationSupport.isFileURL else { throw StoreError.invalidPath }
        guard let support = try ShippingLibraryLease.openDirectory(applicationSupport.path, in: AT_FDCWD),
            let app = try ShippingLibraryLease.openDirectory("io.github.camkeith.halo", in: support.fileDescriptor),
            let library = try ShippingLibraryLease.openDirectory("HaloData.noindex", in: app.fileDescriptor)
        else { return nil }

        let lease = try ShippingLibraryLease(library)
        let directory = library.fileDescriptor
        // A closing pool can still truncate the WAL or finish a rollback journal after close returns.
        // Snapshot the files only once that settles. A change after this returns is still a refusal.
        try waitForStableFiles(in: directory)
        var files: [String] = []
        var snapshotInputs: [String: FileGeneration] = [:]
        var audioDirectories: [String: AudioDirectory] = [:]
        for name in try names(in: directory) {
            switch name {
            case "halo.db", "halo.db-wal", "halo.db-shm", "recovery.bin":
                guard let generation = try fileGeneration(of: name, in: directory) else { throw StoreError.fileSystem }
                if name != "halo.db-shm" {
                    files.append(name)
                    snapshotInputs[name] = generation
                }
            case DictationJournalDatabase.filename:
                guard let generation = try journalGeneration(in: library) else { throw StoreError.invalidPath }
                // Included in the source seal, never in the relocated payload.
                snapshotInputs[name] = generation
            case "Audio", "Staging", pendingFolder:
                guard let child = try ShippingLibraryLease.openDirectory(name, in: directory) else {
                    throw StoreError.fileSystem
                }
                var entries: [String: FileGeneration] = [:]
                let children = try names(in: child.fileDescriptor)
                if name == pendingFolder {
                    try checkPendingFolder(child, in: library)
                    guard children.isEmpty else { throw StoreError.invalidPath }
                }
                for audio in children {
                    guard isAudioFile(audio) else {
                        throw StoreError.invalidPath
                    }
                    guard let generation = try fileGeneration(of: audio, in: child.fileDescriptor) else {
                        throw StoreError.fileSystem
                    }
                    entries[audio] = generation
                    files.append("\(name)/\(audio)")
                }
                audioDirectories[name] = AudioDirectory(handle: child, entries: entries)
            case "Exports.tmp":
                // Excluded from relocation. Verify the directory entry without reading its contents.
                var info = stat()
                guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw StoreError.fileSystem }
                guard info.st_mode & S_IFMT == S_IFDIR else { throw StoreError.invalidPath }
            case "halo.db-journal":
                // WAL mode does not relocate a rollback journal. A commit can leave one behind for a
                // moment, still carrying its header. A journal that stays hot is a write still open.
                guard try journalSettles(name, in: directory) else { throw StoreError.invalidPath }
            default:
                guard try nameDisappears(name, in: directory) else { throw StoreError.invalidPath }
            }
        }
        guard files.contains("halo.db") else { throw StoreError.invalidPath }
        return Self(
            lease: lease, snapshotInputs: snapshotInputs, audioDirectories: audioDirectories, files: files.sorted())
    }

    static func isAudioFile(_ name: String) -> Bool {
        let suffix = ".haloaudio"
        let id = String(name.dropLast(suffix.count))
        return name.hasSuffix(suffix) && UUID(uuidString: id)?.uuidString.lowercased() == id
    }

    func snapshotGeneration() throws -> some Encodable {
        struct Manifest: Encodable {
            let files: [String: FileGeneration]
            let audio: [String: [String: FileGeneration]]
            let folders: [String: ShippingLibraryLease.Identity]
        }
        let root = lease.library.fileDescriptor
        let transient = Set(["Exports.tmp", "halo.db-shm", "halo.db-journal"])
        let included = Set(snapshotInputs.keys).union(audioDirectories.keys)
        guard Set(try Self.names(in: root)).subtracting(transient) == included else { throw StoreError.invalidPath }
        // The name is transient only while it is a retired journal. A hot journal, a link, or a second
        // name for the database means the directory changed after the inventory.
        try refuseHotJournal()
        _ = try Self.fileGeneration(of: "halo.db-shm", in: root)
        var exports = stat()
        if fstatat(root, "Exports.tmp", &exports, AT_SYMLINK_NOFOLLOW) == 0 {
            guard exports.st_mode & S_IFMT == S_IFDIR else { throw StoreError.invalidPath }
        } else if errno != ENOENT {
            throw StoreError.fileSystem
        }
        let folders = try audioDirectories.mapValues { directory in
            var info = stat()
            guard fstat(directory.handle.fileDescriptor, &info) == 0 else { throw StoreError.fileSystem }
            return ShippingLibraryLease.Identity(info)
        }
        return Manifest(files: snapshotInputs, audio: audioDirectories.mapValues(\.entries), folders: folders)
    }

    var libraryDirectory: FileHandle { lease.library }

    func openRootFile(_ name: String) throws -> FileHandle {
        guard let expected = snapshotInputs[name] else { throw StoreError.invalidPath }
        return try Self.openFile(name, in: lease.library.fileDescriptor, expected: expected)
    }

    func audioFiles(in folder: String) -> [String] {
        audioDirectories[folder]?.entries.keys.sorted() ?? []
    }

    func openAudioFile(_ name: String, in folder: String) throws -> FileHandle {
        guard let directory = audioDirectories[folder], let expected = directory.entries[name] else {
            throw StoreError.invalidPath
        }
        return try Self.openFile(name, in: directory.handle.fileDescriptor, expected: expected)
    }

    private static func openFile(_ name: String, in directory: Int32, expected: FileGeneration) throws -> FileHandle {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw StoreError.fileSystem }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw StoreError.fileSystem }
        guard FileGeneration(info) == expected else { throw StoreError.invalidPath }
        return file
    }

    /// Includes optional inputs that were absent at inventory. Legacy writer quiescence remains required.
    func validateSnapshotInputs() throws {
        try refuseHotJournal()
        let journal = DictationJournalDatabase.filename
        guard try Self.journalGeneration(in: lease.library) == snapshotInputs[journal],
            try !Self.names(in: lease.library.fileDescriptor).contains(where: { $0.hasPrefix(journal + "-") })
        else { throw StoreError.invalidPath }
        for name in ["halo.db", "halo.db-wal", "recovery.bin"] {
            let current = try Self.fileGeneration(of: name, in: lease.library.fileDescriptor)
            guard current == snapshotInputs[name] else { throw StoreError.invalidPath }
        }
        for folder in Self.audioFolders + [Self.pendingFolder] {
            let named = try ShippingLibraryLease.openDirectory(folder, in: lease.library.fileDescriptor)
            guard let directory = audioDirectories[folder] else {
                guard named == nil else { throw StoreError.invalidPath }
                continue
            }
            guard let named else { throw StoreError.invalidPath }
            if folder == Self.pendingFolder { try Self.checkPendingFolder(named, in: lease.library) }
            let descriptor = directory.handle.fileDescriptor
            var expected = stat()
            var actual = stat()
            guard fstat(descriptor, &expected) == 0, fstat(named.fileDescriptor, &actual) == 0 else {
                throw StoreError.fileSystem
            }
            guard expected.st_dev == actual.st_dev, expected.st_ino == actual.st_ino,
                try Set(Self.names(in: descriptor)) == Set(directory.entries.keys)
            else { throw StoreError.invalidPath }
            for (name, generation) in directory.entries {
                guard try Self.fileGeneration(of: name, in: descriptor) == generation else {
                    throw StoreError.invalidPath
                }
            }
        }
    }

    private static func journalGeneration(in root: FileHandle) throws -> FileGeneration? {
        guard let info = try ShippingStagingWorkspace.named(DictationJournalDatabase.filename, in: root) else {
            return nil
        }
        try ShippingStagingWorkspace.checkPrivate(
            info, directory: false, device: ShippingStagingWorkspace.status(root).st_dev)
        return FileGeneration(info)
    }

    private static func checkPendingFolder(_ folder: FileHandle, in root: FileHandle) throws {
        try ShippingStagingWorkspace.checkPrivate(
            ShippingStagingWorkspace.status(folder), directory: true,
            device: ShippingStagingWorkspace.status(root).st_dev)
    }

    private static func fileGeneration(of name: String, in directory: Int32) throws -> FileGeneration? {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw StoreError.fileSystem
        }
        guard let generation = FileGeneration(info) else { throw StoreError.invalidPath }
        return generation
    }

    /// A missing or zeroed journal is not part of the copy. A journal that is still hot after the
    /// settle window, or a link, is refused. The header can appear for a moment after the inventory.
    private func refuseHotJournal() throws {
        guard try Self.journalSettles("halo.db-journal", in: lease.library.fileDescriptor) else {
            throw StoreError.invalidPath
        }
    }

    /// Two matching reads, 10 ms apart, with no hot journal. The inventory then freezes that picture.
    /// A checkpoint can keep the files moving longer than the first quiet gap, so the window is 1 s.
    /// A file that is still changing when the window ends is inventoried as it is; a later change is still refused.
    private static func waitForStableFiles(in directory: Int32) throws {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(1000))
        var previous = try relocationFingerprint(in: directory)
        while ContinuousClock.now < deadline {
            usleep(10_000)
            if try journalIsHot("halo.db-journal", in: directory) {
                previous = try relocationFingerprint(in: directory)
                continue
            }
            let current = try relocationFingerprint(in: directory)
            if current == previous { return }
            previous = current
        }
    }

    private static func relocationFingerprint(in directory: Int32) throws -> [String] {
        var parts: [String] = []
        for name in try names(in: directory).sorted() {
            switch name {
            case "halo.db-shm":
                break
            case "halo.db", "halo.db-wal", "recovery.bin", "Exports.tmp", "halo.db-journal",
                DictationJournalDatabase.filename:
                parts.append(name + "\t" + (try fileToken(name, in: directory)))
            case "Audio", "Staging", pendingFolder:
                guard let child = try ShippingLibraryLease.openDirectory(name, in: directory) else {
                    parts.append(name + "\tmissing")
                    continue
                }
                var nested: [String] = []
                for audio in try names(in: child.fileDescriptor).sorted() {
                    nested.append(audio + "\t" + (try fileToken(audio, in: child.fileDescriptor)))
                }
                parts.append(name + "\t" + nested.joined(separator: "\n"))
            default:
                parts.append("extra\t" + name)
            }
        }
        return parts
    }

    private static func fileToken(_ name: String, in directory: Int32) throws -> String {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return "gone" }
            throw StoreError.fileSystem
        }
        let modified = info.st_mtimespec
        let changed = info.st_ctimespec
        return
            "\(info.st_mode) \(info.st_nlink) \(info.st_ino) \(info.st_size) \(modified.tv_sec).\(modified.tv_nsec) \(changed.tv_sec).\(changed.tv_nsec)"
    }

    /// SQLite's rollback-journal magic. A header of zeros is a journal secure-delete has already retired.
    private static let journalMagic: [UInt8] = [0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7]

    /// True when the journal is gone or its header is no longer the hot-journal magic.
    /// A hot journal whose bytes keep changing is a checkpoint or a secure-delete still in progress, and may
    /// run for up to 1 s. A hot journal that does not change for 200 ms is a write still open, and is refused.
    private static func journalSettles(_ name: String, in directory: Int32) throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(1000))
        var lastToken: String?
        var unchangedSince: ContinuousClock.Instant?
        while true {
            if try !journalIsHot(name, in: directory) { return true }
            let token = try fileToken(name, in: directory)
            let now = ContinuousClock.now
            if token != lastToken {
                lastToken = token
                unchangedSince = now
            } else if let unchangedSince, now >= unchangedSince.advanced(by: .milliseconds(200)) {
                return false
            }
            if now >= deadline { return try !journalIsHot(name, in: directory) }
            usleep(5_000)
        }
    }

    private static func journalIsHot(_ name: String, in directory: Int32) throws -> Bool {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw StoreError.fileSystem
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw StoreError.invalidPath }
        guard info.st_size >= 8 else { return false }
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return false }
            throw StoreError.fileSystem
        }
        defer { _ = close(descriptor) }
        var magic = [UInt8](repeating: 0, count: 8)
        let count = magic.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, 8, 0) }
        guard count == 8 else { throw StoreError.fileSystem }
        return magic == journalMagic
    }

    /// An atomic replace can show a temporary name for a moment. A name that is still there is not the library.
    private static func nameDisappears(_ name: String, in directory: Int32) throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(200))
        while ContinuousClock.now < deadline {
            var info = stat()
            if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                guard errno == ENOENT else { throw StoreError.fileSystem }
                return true
            }
            usleep(5_000)
        }
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw StoreError.fileSystem }
            return true
        }
        return false
    }

    static func names(in directory: Int32) throws -> [String] {
        guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name) else { throw StoreError.fileSystem }
        // A new file description starts at the first entry on each enumeration.
        let copy = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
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
