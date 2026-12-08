import Foundation
import HaloCore

/// Checks a model's files before every load in `HaloLLM.xpc` (add-llm-service D6 step 7, D11). The install
/// directory and stamp file come from the `ModelSpec` and the store root; no path crosses XPC. A stamp that still
/// matches every file stands in for the hash; otherwise every file is hashed at QoS utility, pausing while the
/// dictation guard is held. The service reads stamps and never writes them.
public struct ServiceVerifier: Sendable {
    /// The full SHA-256 check; tests count calls through it.
    public typealias Hash = @Sendable (ModelSpec, URL, _ shouldPause: () -> Bool) throws(ModelIntegrityError) -> Void

    public var root: URL
    public var shouldPause: @Sendable () -> Bool
    public var hash: Hash

    public init(
        root: URL = ModelStoreLocation.defaultRoot(), shouldPause: @escaping @Sendable () -> Bool = { false },
        hash: @escaping Hash = { spec, directory, shouldPause throws(ModelIntegrityError) in
            try ModelVerifier.verify(spec, in: directory, shouldPause: shouldPause)
        }
    ) {
        self.root = root
        self.shouldPause = shouldPause
        self.hash = hash
    }

    /// The verified install directory of `spec`, or `integrity(<path>)` for a file that is missing, changed or
    /// does not match its SHA-256.
    public func verifiedDirectory(for spec: ModelSpec) async throws -> URL {
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        let stampFile = ModelStoreLocation.stampFile(for: spec, root: root)
        if let stamp = VerifiedStamp.read(from: stampFile), stamp.matches(spec: spec, directory: directory) {
            return directory
        }
        let signposter = HaloLog.signposter
        let interval = signposter.beginInterval("verify", id: signposter.makeSignpostID())
        defer { signposter.endInterval("verify", interval) }
        let hash = hash
        let shouldPause = shouldPause
        let result = await Task.detached(priority: .utility) { () -> ModelIntegrityError? in
            do throws(ModelIntegrityError) {
                try hash(spec, directory, shouldPause)
                return nil
            } catch {
                return error
            }
        }.value
        if let result {
            HaloLog.llm.notice("llm verify failed model=\(spec.id, privacy: .public)")
            throw LLMServiceError.integrity(result.path)
        }
        return directory
    }
}

extension ModelIntegrityError {
    /// The repository-relative path the failure names.
    public var path: String {
        switch self {
        case .missingFile(let path), .notRegularFile(let path), .unreadable(let path), .checksumMismatch(let path):
            path
        case .sizeMismatch(let path, _, _): path
        }
    }
}
