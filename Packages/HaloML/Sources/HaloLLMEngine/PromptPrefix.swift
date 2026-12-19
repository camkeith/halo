/// A runner's cache after some prompt tokens, kept so that a later prompt can start from there. It holds MLX state, so
/// it never leaves the actor that made it.
public protocol RunnerCheckpoint: AnyObject {}

/// The last interactive prompt's cache at its last full prefill step (reuse-prompt-prefix D1). The next step of an Ask
/// turn repeats the whole prompt before it, so it continues from there. Linear-attention layers cannot be rewound,
/// which is why the cache is copied while prefill passes the boundary. Full steps start at the same tokens in every
/// prompt, so a resumed prompt runs exactly the steps a fresh one would and gives the same tokens.
///
/// One per loaded model, so it goes when the model does. It is kept in memory only.
final class PromptPrefix {
    /// What the linear-attention layers add to a copy. Attention layers add their KV bytes.
    static let fixedBytes: Int64 = 64 << 20

    private var tokens: [Int] = []
    private var checkpoint: (any RunnerCheckpoint)?

    var isEmpty: Bool { checkpoint == nil }

    /// The kept cache when `prompt` starts with its tokens. The prompt's last token is always left to decode.
    func match(_ prompt: [Int]) -> (count: Int, checkpoint: any RunnerCheckpoint)? {
        guard let checkpoint, tokens.count < prompt.count, prompt.starts(with: tokens) else { return nil }
        return (tokens.count, checkpoint)
    }

    func keep(_ tokens: ArraySlice<Int>, _ checkpoint: any RunnerCheckpoint) {
        self.tokens = Array(tokens)
        self.checkpoint = checkpoint
    }

    func clear() {
        tokens = []
        checkpoint = nil
    }
}
