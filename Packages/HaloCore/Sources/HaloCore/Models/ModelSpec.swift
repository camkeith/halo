/// One file of a model, at its repository-relative path, with the size and SHA-256 it must have.
public struct ModelFile: Sendable, Hashable {
    public let path: String
    public let size: Int64
    /// Lowercase hex SHA-256 of the file's bytes.
    public let sha256: String

    public init(path: String, size: Int64, sha256: String) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }
}

/// A model pinned to one Hugging Face commit, with every file Halo needs from it.
public struct ModelSpec: Identifiable, Sendable, Hashable {
    public let id: String
    /// The Hugging Face repository id, `org/name`.
    public let repo: String
    /// A full 40-character lowercase hex commit, never a branch or tag name.
    public let revision: String
    public let files: [ModelFile]
    public let license: String
    public let attribution: String

    public init(
        id: String, repo: String, revision: String, files: [ModelFile], license: String, attribution: String
    ) {
        self.id = id
        self.repo = repo
        self.revision = revision
        self.files = files
        self.license = license
        self.attribution = attribution
    }

    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// The part of `repo` before the slash.
    public var org: String { String(repo.prefix { $0 != "/" }) }

    /// The part of `repo` after the slash.
    public var name: String {
        guard let slash = repo.firstIndex(of: "/") else { return repo }
        return String(repo[repo.index(after: slash)...])
    }
}
