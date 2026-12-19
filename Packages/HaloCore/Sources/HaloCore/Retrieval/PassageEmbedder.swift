import Foundation

/// Everything that makes two vectors comparable. A change to any part rebuilds the index.
public struct EmbeddingSpace: Codable, Hashable, Sendable {
    public let modelID: String
    public let revision: String
    public let dimensions: Int
    /// The text template, pooling and quantization, raised when any of them changes.
    public let scheme: Int
    /// Passages that score below this are not close enough to show. Measured per model.
    public let floor: Float

    public init(modelID: String, revision: String, dimensions: Int, scheme: Int, floor: Float) {
        self.modelID = modelID
        self.revision = revision
        self.dimensions = dimensions
        self.scheme = scheme
        self.floor = floor
    }

    /// The floor is applied when reading, so changing it does not rebuild anything.
    public var identity: String { "\(modelID)@\(revision)/\(dimensions)/\(scheme)" }
}

public enum EmbeddingPurpose: String, Codable, Sendable {
    case query
    case passage
}

/// Turns text into vectors on this Mac. Vectors come back in the order of `texts`, each `space.dimensions` long.
public protocol PassageEmbedder: Sendable {
    var space: EmbeddingSpace { get }
    func embed(_ texts: [String], purpose: EmbeddingPurpose) async throws -> [[Float]]
}
