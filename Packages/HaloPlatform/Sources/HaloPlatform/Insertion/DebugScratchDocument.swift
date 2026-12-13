#if DEBUG
    import Darwin
    import Foundation

    /// The private benchmark file, pinned by the recipe before opening it in TextEdit.
    public struct DebugScratchDocument: Sendable {
        private let path: String
        private let identity: String

        public init?(path: String, identity: String) {
            guard path.hasPrefix("/"), Self.hasIdentity(path: path, identity: identity) else { return nil }
            self.path = path
            self.identity = identity
        }

        /// The recipe observes this sidecar without treating admission failure as a transcript.
        public static func reportRefusal(forInputPath path: String) throws {
            try Data("wrongTarget\n".utf8).write(to: URL(filePath: path + ".refused"), options: .atomic)
        }

        func matches(_ document: String?) -> Bool {
            guard let document, let url = URL(string: document), url.isFileURL,
                [nil, "", "localhost"].contains(url.host), url.query == nil, url.fragment == nil,
                url.path(percentEncoded: false) == path
            else { return false }
            return Self.hasIdentity(path: path, identity: identity)
        }

        func writeIfFocused(
            document: () -> String?, readBack: () -> TextState?, write: () -> Bool
        ) -> DebugScratchWrite {
            guard matches(document()) else { return .wrongTarget }
            guard let before = readBack() else { return .failed }
            guard matches(document()) else { return .wrongTarget }
            return write() ? .wrote(before: before) : .failed
        }

        private static func hasIdentity(path: String, identity: String) -> Bool {
            let url = URL(filePath: path)
            guard url.resolvingSymlinksInPath().path(percentEncoded: false) == path else { return false }
            let parent = url.deletingLastPathComponent().path(percentEncoded: false)
            var directory = stat()
            var file = stat()
            return lstat(parent, &directory) == 0 && directory.st_mode & S_IFMT == S_IFDIR
                && directory.st_uid == getuid() && directory.st_mode & 0o077 == 0
                && lstat(path, &file) == 0 && file.st_mode & S_IFMT == S_IFREG
                && file.st_uid == getuid() && file.st_nlink == 1
                && "\(file.st_dev):\(file.st_ino)" == identity
        }
    }

    public enum DebugScratchWrite: Sendable {
        case wrongTarget
        case failed
        case wrote(before: TextState)
    }

    public enum DebugScratchInsertion: Sendable {
        case wrongTarget
        case failed
        case completed(InsertionResult)
    }
#endif
