#if DEBUG
    import Darwin
    import Foundation

    /// The private benchmark file, pinned by the recipe before opening it in TextEdit.
    public struct DebugScratchDocument: Sendable {
        private let path: String
        private let identity: String
        private let directoryIdentity: String

        public init?(path: String, identity: String, directoryIdentity: String) {
            self.path = path
            self.identity = identity
            self.directoryIdentity = directoryIdentity
            guard isOwned() else { return nil }
        }

        func matches(_ document: String?) -> Bool {
            guard let document, let url = URL(string: document), url.isFileURL,
                [nil, "", "localhost"].contains(url.host), url.query == nil, url.fragment == nil,
                url.path(percentEncoded: false) == path
            else { return false }
            return isOwned()
        }

        func writeIfFocused(
            document: () -> String?, readBack: () -> TextState?, stillFocused: () -> Bool, write: () -> Bool
        ) -> DebugScratchWrite {
            guard matches(document()) else { return .wrongTarget }
            guard let before = readBack() else { return .failed }
            // This is the last observable focus before the AX setter. The setter addresses the same raw token.
            guard matches(document()), stillFocused() else { return .wrongTarget }
            return write() ? .wrote(before: before) : .failed
        }

        private func isOwned() -> Bool {
            var info = stat()
            return ownsScratchDirectory(for: path, identity: directoryIdentity) && lstat(path, &info) == 0
                && ownsScratchFile(info, identity: identity)
        }
    }

    /// An empty file reserved exclusively by the recipe for a scratch admission refusal.
    public struct DebugScratchRefusal {
        private let path: String
        private let identity: String
        private let directoryIdentity: String

        public init?(path: String, identity: String, scratchPath: String, directoryIdentity: String) {
            let url = URL(filePath: path)
            guard url.lastPathComponent.hasPrefix("refusal."),
                url.deletingLastPathComponent() == URL(filePath: scratchPath).deletingLastPathComponent(),
                ownsScratchDirectory(for: path, identity: directoryIdentity)
            else { return nil }
            var info = stat()
            guard lstat(path, &info) == 0, ownsScratchFile(info, identity: identity), info.st_size == 0 else {
                return nil
            }
            self.path = path
            self.identity = identity
            self.directoryIdentity = directoryIdentity
        }

        public func report() throws -> Bool {
            guard ownsScratchDirectory(for: path, identity: directoryIdentity) else { return false }
            let descriptor = open(path, O_WRONLY | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else { return false }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var info = stat()
            guard fstat(descriptor, &info) == 0, ownsScratchFile(info, identity: identity), info.st_size == 0 else {
                return false
            }
            try handle.write(contentsOf: Data("wrongTarget\n".utf8))
            return true
        }
    }

    private func ownsScratchDirectory(for path: String, identity: String) -> Bool {
        let url = URL(filePath: path)
        guard path.hasPrefix("/"), url.resolvingSymlinksInPath().path(percentEncoded: false) == path else {
            return false
        }
        let parent = url.deletingLastPathComponent().path(percentEncoded: false)
        var info = stat()
        return lstat(parent, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && info.st_uid == getuid() && info.st_mode & 0o077 == 0 && "\(info.st_dev):\(info.st_ino)" == identity
    }

    private func ownsScratchFile(_ info: stat, identity: String) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == getuid() && info.st_nlink == 1
            && "\(info.st_dev):\(info.st_ino)" == identity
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
