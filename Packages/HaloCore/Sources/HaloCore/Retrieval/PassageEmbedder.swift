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

extension PassageEmbedder {
    /// Nil when the model has no answer within `limit`, so word search never waits for it.
    public func queryVector(_ text: String, within limit: Duration) async -> [Float]? {
        let (answers, continuation) = AsyncStream.makeStream(of: [Float]?.self)
        let work = Task { continuation.yield(try? await embed([text], purpose: .query).first) }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.yield(nil)
        }
        defer {
            work.cancel()
            timer.cancel()
        }
        for await answer in answers { return answer }
        return nil
    }
}
