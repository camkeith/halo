import Foundation

/// Proof that every file of a model was fully hashed (add-llm-service D11): each file's size, inode and modification
/// time at that moment. A matching stamp stands in for the full SHA-256 at launch and before a service load; a
/// missing or mismatched stamp means hash again. Stamps live at `ModelStoreLocation.stampFile(for:root:)`, outside
/// every install directory, and only the app writes them.
public struct VerifiedStamp: Codable, Sendable, Equatable {
    public struct FileStamp: Codable, Sendable, Equatable {
        public let size: Int64
        public let inode: UInt64
        public let modificationNanoseconds: Int64

        public init(size: Int64, inode: UInt64, modificationNanoseconds: Int64) {
            self.size = size
            self.inode = inode
            self.modificationNanoseconds = modificationNanoseconds
        }
    }

    /// Keyed by repository-relative path.
    public let files: [String: FileStamp]
    public let hashedAt: Date

    public init(files: [String: FileStamp], hashedAt: Date) {
        self.files = files
        self.hashedAt = hashedAt
    }

    /// Records the current size, inode and modification time of every manifest file of `spec` in `directory`.
    /// Call it right after a full verification passed.
    public static func capture(
        spec: ModelSpec, directory: URL, hashedAt: Date = Date()
    ) throws(ModelIntegrityError) -> VerifiedStamp {
        var files: [String: FileStamp] = [:]
        for file in spec.files {
            files[file.path] = try stat(directory.appending(path: file.path, directoryHint: .notDirectory), file.path)
        }
        return VerifiedStamp(files: files, hashedAt: hashedAt)
    }

    /// True when the stamp lists exactly the manifest files of `spec`, each with the manifest size, and every file in
    /// `directory` still has the recorded size, inode and modification time.
    public func matches(spec: ModelSpec, directory: URL) -> Bool {
        guard Set(files.keys) == Set(spec.files.map(\.path)) else { return false }
        return spec.files.allSatisfy { file in
            guard let recorded = files[file.path], recorded.size == file.size else { return false }
            let current = try? Self.stat(directory.appending(path: file.path, directoryHint: .notDirectory), file.path)
            return current == recorded
        }
    }

    /// Reads a stamp file; nil when it is missing or undecodable.
    public static func read(from url: URL) -> VerifiedStamp? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(VerifiedStamp.self, from: data)
    }

    /// Writes the stamp atomically, creating its folder.
    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    private static func stat(_ url: URL, _ path: String) throws(ModelIntegrityError) -> FileStamp {
        var info = Darwin.stat()
        guard lstat(url.path, &info) == 0 else {
            throw [ENOENT, ENOTDIR].contains(errno) ? .missingFile(path: path) : .unreadable(path: path)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw .notRegularFile(path: path) }
        let modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        return FileStamp(size: Int64(info.st_size), inode: UInt64(info.st_ino), modificationNanoseconds: modified)
    }
}
