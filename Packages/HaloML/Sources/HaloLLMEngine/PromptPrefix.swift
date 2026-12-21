/// A runner's cache after some prompt tokens, kept so that a later prompt can start from there. It holds MLX state, so
/// it never leaves the actor that made it.
public protocol RunnerCheckpoint: AnyObject {}

/// The caches later Ask prompts can start from (reuse-prompt-prefix D1, D2): the whole last prompt, which the next step
/// of its turn repeats, and the part two prompts in a row had in common, such as the system prompt and the tools, which
/// the next question repeats. Linear-attention layers cannot be rewound, which is why the cache is copied while prefill
/// passes these points.
///
/// One per loaded model, so it goes when the model does. It is kept in memory only.
final class PromptPrefix {
    struct Entry {
        var tokens: [Int]
        var checkpoint: any RunnerCheckpoint
    }

    /// What the linear-attention layers add to a copy. Attention layers add their KV bytes.
    static let fixedBytes: Int64 = 64 << 20
    /// A common part must save this many tokens more than the one kept now.
    static let minimumGain = 64
    /// Common parts end at a multiple of this, so that two questions which happen to start with the same word mostly
    /// keep only what every question shares.
    static let alignment = 32

    private(set) var last: Entry?
    private(set) var common: Entry?

    var isEmpty: Bool { last == nil && common == nil }

    /// Where a prompt starts, and where its prefill stops on the way to keep the part it shares with the last prompt
    /// (0 for nowhere). The prompt's last token is always left to decode. A last prompt this one does not repeat is
    /// dropped now, so its memory is free while this one runs. The first prompt has nothing to compare with, so its
    /// last full `step` stands in for the common part: the question after its turn often repeats that much.
    func start(_ prompt: [Int], step: Int?) -> (entry: Entry?, commonEnd: Int) {
        func starts(_ entry: Entry) -> Bool {
            entry.tokens.count < prompt.count && prompt.starts(with: entry.tokens)
        }
        let shared = last.map { zip($0.tokens, prompt.dropLast()).prefix { $0 == $1 }.count } ?? 0
        if let last, !starts(last) { self.last = nil }
        let entry = [last, common].compactMap(\.self).filter(starts).max { $0.tokens.count < $1.tokens.count }
        let end = shared / Self.alignment * Self.alignment
        if end >= (entry?.tokens.count ?? 0) + Self.minimumGain { return (entry, end) }
        guard entry == nil, common == nil, let step else { return (entry, 0) }
        return (nil, (prompt.count - 1) / step * step)
    }

    func keepLast(_ tokens: ArraySlice<Int>, _ checkpoint: any RunnerCheckpoint) {
        last = Entry(tokens: Array(tokens), checkpoint: checkpoint)
    }

    func keepCommon(_ tokens: ArraySlice<Int>, _ checkpoint: any RunnerCheckpoint) {
        common = Entry(tokens: Array(tokens), checkpoint: checkpoint)
    }

    func clear() {
        last = nil
        common = nil
    }
}
