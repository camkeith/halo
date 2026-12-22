import Foundation

/// Which models Ask gives tools (add-agent-tools D17). Tools stay off until the first gate run lands with the filter
/// for invisible characters and an Undo that keeps a line it cannot tell from the owner's (tasks 1.6c, 1.15a and
/// 1.15b); then `isEnabled` turns on and `writers` lists the model ids that passed the bars for changes.
public enum AgentOffer {
    /// Off in this build: Ask answers as it did before tools.
    public static let isEnabled = false
    /// Model ids that may change the library. Every other model with a tool dialect keeps the read tools.
    public static let writers: Set<ModelSpec.ID> = []

    /// The tools of one answer, or nil for none. `changesLibrary` is Let Ask change your library.
    public static func tools(
        for modelID: ModelSpec.ID, changesLibrary: Bool, enabled: Bool = isEnabled, writers: Set<ModelSpec.ID> = writers
    ) -> [LLMTool]? {
        guard enabled else { return nil }
        return AgentTools.offered(changes: changesLibrary && writers.contains(modelID))
    }

    /// Whether Settings › Models says "Answers only" for an installed model.
    public static func answersOnly(
        _ modelID: ModelSpec.ID, hasDialect: Bool, writers: Set<ModelSpec.ID> = writers
    ) -> Bool {
        !hasDialect || !writers.contains(modelID)
    }
}
