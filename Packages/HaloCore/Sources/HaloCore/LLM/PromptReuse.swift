/// What the next Ask prompt can start from (speed-up-answers D3 to D6): the state after the last prompt, which the next
/// step of its reply repeats, and the state after the part two prompts in a row had in common, such as the system text
/// and the tools, which the next question repeats. `State` is the model's cache after exactly those tokens; it cannot be
/// rewound, so it is kept while a prompt is read.
///
/// Every state ends on a whole step from the prompt's start, and reading stops only there, so a prompt that starts from
/// one is read in the same steps as without it. The model then computes the same numbers in the same order and its
/// tokens cannot differ: grouping the steps otherwise changed Qwen4's answer (task 2.10).
///
/// The rules only: the engine owns one of these, for all its models, and holds it on its own actor. A state is used only
/// by a prompt that starts with exactly its tokens, on the same loaded model, with nothing removed in between. Both hold
/// the owner's text as numbers, so nothing here may be logged or written to disk.
public final class PromptReuse<State> {
    public struct Entry {
        public let tokens: [Int]
        public let state: State
        let model: Int
        /// The step it was read in; another step would not end on it.
        let step: Int
    }

    /// One prompt on its way through the model.
    public struct Run {
        /// Where the prompt starts; nil reads it whole. Set it to nil once used, so a clear can free its memory.
        public var entry: Entry?
        /// Where reading stops once, to keep the part it shares with the last prompt. 0 for nowhere. Always on a step.
        public let commonEnd: Int
        /// The last whole step of the prompt, whose state is kept as the last one. 0 for none.
        let lastEnd: Int
        fileprivate let prompt: [Int]
        fileprivate let model: Int
        fileprivate let step: Int
        /// Nil for a prompt that may leave nothing.
        fileprivate let ticket: Int?
    }

    private(set) var last: Entry?
    private(set) var common: Entry?
    /// Changes with every clear, so a prompt that was already being read puts nothing back.
    public private(set) var clears = 0
    /// The highest count of removals seen. It never goes down: a lower count uses and keeps nothing. So an app whose
    /// count starts lower than this mark relies on the end of the previous connection having dropped what it left
    /// (`ModelManager.dropKept`).
    public private(set) var removals = 0

    public init() {}

    public var isEmpty: Bool { last == nil && common == nil }

    /// `model` is the loaded model's number, new with each load. `removals` is how many times the app had removed
    /// text from what Ask may read when it began to read the library for this prompt. `step` is the size of every
    /// prefill step but the last. The prompt's last token is always left to decode. A last prompt this one does not
    /// repeat is dropped now, so its memory is free while this one runs.
    public func start(_ prompt: [Int], model: Int, removals: Int, step: Int) -> Run {
        if removals > self.removals { removed(removals) }
        guard removals == self.removals, step > 0 else {
            return Run(entry: nil, commonEnd: 0, lastEnd: 0, prompt: prompt, model: model, step: step, ticket: nil)
        }
        func starts(_ entry: Entry) -> Bool {
            entry.step == step && entry.tokens.count < prompt.count && prompt.starts(with: entry.tokens)
        }
        if last?.model != model { last = nil }
        if common?.model != model { common = nil }
        let shared = last.map { zip($0.tokens, prompt.dropLast()).prefix { $0 == $1 }.count } ?? 0
        if let last, !starts(last) { self.last = nil }
        let entry = [last, common].compactMap(\.self).filter(starts).max { $0.tokens.count < $1.tokens.count }
        let lastEnd = (prompt.count - 1) / step * step
        var end = shared / step * step
        if end <= entry?.tokens.count ?? 0 {
            // With nothing to start from, the last whole step stands in for the common part: the question after this
            // turn often repeats that much.
            end = entry == nil ? lastEnd : 0
        }
        return Run(
            entry: entry, commonEnd: end, lastEnd: lastEnd, prompt: prompt, model: model, step: step, ticket: clears)
    }

    /// Whether the state after `position` tokens of the prompt is worth a copy.
    public func wantsState(of run: Run, at position: Int) -> Bool {
        run.ticket == clears && position > 0 && (position == run.commonEnd || position == run.lastEnd)
    }

    /// Keeps the state after `position` tokens, unless everything was cleared since the prompt started.
    public func keep(_ state: State, of run: Run, at position: Int) {
        guard wantsState(of: run, at: position) else { return }
        let entry = Entry(tokens: Array(run.prompt.prefix(position)), state: state, model: run.model, step: run.step)
        if position == run.commonEnd { common = entry }
        if position == run.lastEnd { last = entry }
    }

    /// The app deleted, trashed or hid text for the `count`th time. Which text does not matter: whatever was read before
    /// goes, and prompts made before it leave nothing.
    public func removed(_ count: Int) {
        removals = max(removals, count)
        clear()
    }

    /// For memory pressure, idle time, and before a model loads or unloads.
    public func clear() {
        last = nil
        common = nil
        clears += 1
    }
}
