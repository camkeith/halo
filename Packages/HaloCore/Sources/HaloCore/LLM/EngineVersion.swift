/// The inference stack `HaloLLM.xpc` is built with (add-llm-service D2). Speed measurements, calibration seeds and
/// catalog results are valid only for the engine they were measured on; `Scripts/catalog-lint.py` reads `current`
/// from this file and compares it with `Package.resolved`.
public struct EngineVersion: Codable, Hashable, Sendable {
    public var mlxSwift: String
    public var mlxSwiftLM: String
    public var swiftTransformers: String
    public var swiftJinja: String

    public init(mlxSwift: String, mlxSwiftLM: String, swiftTransformers: String, swiftJinja: String) {
        self.mlxSwift = mlxSwift
        self.mlxSwiftLM = mlxSwiftLM
        self.swiftTransformers = swiftTransformers
        self.swiftJinja = swiftJinja
    }

    /// The exact pins in `Packages/HaloML/Package.swift`: a release, or the commit of a revision pin.
    public static let current = EngineVersion(
        mlxSwift: "0.33.1", mlxSwiftLM: "3e0795833ee882be42b8291e979a27e868f7ab9a",
        swiftTransformers: "1.4.0", swiftJinja: "3.3.0")
}
