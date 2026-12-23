import Foundation

/// Which models Ask gives tools (add-agent-tools D17). Tools stay off until the first gate run lands (task 1.6c),
/// Undo keeps a line that it cannot tell from the owner's (task 1.15b) and a title that Ask wrote has a label (task
/// 1.15c); then `isEnabled` turns on and `writers` lists the model ids that passed the bars for changes.
public enum AgentOffer {
    /// Off in this build: Ask answers as it did before tools.
    public static let isEnabled = false
    /// Model ids that may change the library, by the slice whose bars they passed, so a model keeps the tools of the
    /// slices it passed. Every other model with a tool dialect keeps the read tools.
    public static let writers: [Int: Set<ModelSpec.ID>] = [:]

    /// The tools of one answer, or nil for none. `changesLibrary` is Let Ask change your library, `memory` is Memory
    /// read by this model (`MemorySwitch`), which the memory tools hang off (D10).
    public static func tools(
        for modelID: ModelSpec.ID, changesLibrary: Bool, memory: Bool = false, enabled: Bool = isEnabled,
        writers: [Int: Set<ModelSpec.ID>] = writers
    ) -> [LLMTool]? {
        guard enabled else { return nil }
        let passed = Set(writers.filter { $0.value.contains(modelID) }.keys)
        // An offered card changes nothing by itself, so it does not hang off Let Ask change your library (D10).
        let slices = changesLibrary ? passed : passed.intersection([AgentToolName.offerToRemember.slice])
        return AgentTools.offered(slices: slices, memory: memory)
    }

    /// Whether Settings › Models says "Answers only" for an installed model.
    public static func answersOnly(
        _ modelID: ModelSpec.ID, hasDialect: Bool, writers: [Int: Set<ModelSpec.ID>] = writers
    ) -> Bool {
        !hasDialect || !writers.values.contains { $0.contains(modelID) }
    }
}
