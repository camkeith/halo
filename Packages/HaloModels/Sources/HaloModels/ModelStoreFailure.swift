import HaloCore

/// Why an install or a readiness check failed (add-model-store design.md D9).
public enum ModelStoreFailure: Error, Sendable, Equatable {
    /// A file failed its size or SHA-256 check; the path is repository-relative.
    case integrity(ModelIntegrityError)
    /// The bytes still needed plus a 1 GiB margin exceed the volume's space for important use.
    case insufficientSpace(requiredBytes: Int64, availableBytes: Int64)
    /// Halo's shared Offline setting refused the transfer.
    case offline
    /// The file source failed; the description carries no token or user text.
    case download(description: String)
    case fileSystem(description: String)
}
