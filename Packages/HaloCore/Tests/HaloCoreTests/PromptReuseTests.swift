import Testing

@testable import HaloCore

/// What an Ask prompt may start from, and when kept state must go (speed-up-answers D3 to D6). A state here is the
/// tokens it stands for, so every test also sees that a prompt only starts from its own beginning.
@Suite struct PromptReuseTests {
    typealias Reuse = PromptReuse<[Int]>

    /// Reads `prompt` as the generator does: whole steps, a stop at the common end, and a state kept wherever the
    /// rules want one. Returns where it started and its steps. `during` runs after the first step. Every read checks
    /// that a prompt from a kept state takes exactly the steps of a fresh run after it (D3): another grouping changed
    /// Qwen4's tokens in task 2.10.
    @discardableResult
    static func read(
        _ prompt: [Int], _ reuse: Reuse, model: Int = 1, removals: Int = 0, step: Int = 512, during: () -> Void = {}
    ) -> (reused: Int, steps: [Int]) {
        let run = reuse.start(prompt, model: model, removals: removals, step: step)
        let start = run.entry?.tokens.count ?? 0
        if let entry = run.entry {
            #expect(entry.state == Array(prompt.prefix(start)))
            #expect(start < prompt.count)
        }
        var position = start
        var steps: [Int] = []
        while position < prompt.count - 1 {
            let end = position < run.commonEnd ? run.commonEnd : prompt.count - 1
            steps.append(min(step, end - position))
            position += steps.last!
            if reuse.wantsState(of: run, at: position) {
                reuse.keep(Array(prompt.prefix(position)), of: run, at: position)
            }
            if steps.count == 1 { during() }
        }
        #expect(start % step == 0)
        #expect(steps == Array(freshSteps(prompt.count, step: step).dropFirst(start / step)))
        return (start, steps)
    }

    /// The steps of a prompt read from its start with nothing kept.
    static func freshSteps(_ count: Int, step: Int) -> [Int] {
        stride(from: 0, to: count - 1, by: step).map { min(step, count - 1 - $0) }
    }

    static func text(_ count: Int, from first: Int = 1_000) -> [Int] { Array(first..<(first + count)) }

    /// A question after 1,000 tokens of system text and tools.
    static func question(_ word: Int, _ count: Int) -> [Int] { text(1_000) + Array(repeating: word, count: count) }

    @Test func theNextStepOfAReplyContinuesFromTheLastWholeStepOfTheLastPrompt() {
        let reuse = Reuse()
        #expect(Self.read(Self.question(1, 100), reuse) == (0, [512, 512, 75]))
        #expect(Self.read(Self.question(1, 800), reuse) == (1_024, [512, 263]))
        #expect(Self.read(Self.question(1, 800), reuse) == (1_536, [263]))
        // A prompt that ends on a step only decodes its last token, which gives the first new one.
        #expect(Self.read(Self.text(1_537), reuse) == (0, [512, 512, 512]))
        #expect(Self.read(Self.text(1_537), reuse) == (1_536, []))
    }

    @Test func anotherQuestionContinuesFromTheWholeStepsItShares() {
        let reuse = Reuse()
        Self.read(Self.text(600) + Array(repeating: 1, count: 700), reuse)
        // It stops once at the last whole step within the 600 shared tokens.
        #expect(Self.read(Self.text(600) + Array(repeating: 2, count: 700), reuse) == (0, [512, 512, 275]))
        #expect(Self.read(Self.text(600) + Array(repeating: 3, count: 700), reuse) == (512, [512, 275]))
    }

    /// The bench's turn on Qwen4 (task 2.10): a 1,016-token question, its next steps, then a new question that shares
    /// 992 tokens with them. Before whole steps it read 480 and 22 tokens from 512 where a fresh run reads 502.
    @Test func theQuestionAfterATurnIsReadInTheStepsOfAFreshRun() {
        let reuse = Reuse()
        let opening = Self.text(992)
        Self.read(opening + Array(repeating: 1, count: 24), reuse)
        Self.read(opening + Array(repeating: 1, count: 98), reuse)
        Self.read(opening + Array(repeating: 1, count: 216), reuse)
        #expect(Self.read(opening + Array(repeating: 2, count: 23), reuse) == (512, [502]))
        #expect(Self.read(opening + Array(repeating: 3, count: 21), reuse) == (512, [500]))
    }

    /// The question after the first turn has only that turn's first prompt to share with.
    @Test func theFirstPromptKeepsItsLastFullStep() {
        // 1,024 tokens, which reach into the first question, so the second one cannot use them.
        let reuse = Reuse()
        Self.read(Self.question(1, 200), reuse)
        Self.read(Self.question(1, 500), reuse)
        #expect(Self.read(Self.question(2, 100), reuse).reused == 0)
        let long = Reuse()
        Self.read(Self.text(1_200), long)
        Self.read(Self.text(1_500), long)
        #expect(Self.read(Self.text(1_050) + [1, 2, 3], long).reused == 1_024)
    }

    /// A long chat: each prompt repeats one more turn of it.
    @Test func theSharedPartGrowsWithAChat() {
        let reuse = Reuse()
        Self.read(Self.text(500), reuse, step: 64)
        Self.read(Self.text(200) + [1, 2, 3], reuse, step: 64)
        #expect(reuse.common?.tokens.count == 192)
        // Another stop must save a whole step.
        Self.read(Self.text(230) + [1, 2, 3], reuse, step: 64)
        Self.read(Self.text(230) + [4, 5], reuse, step: 64)
        #expect(reuse.common?.tokens.count == 192)
        // A last state that ends inside the shared part serves the next prompt itself.
        Self.read(Self.text(400) + [1, 2, 3], reuse, step: 64)
        #expect(Self.read(Self.text(400) + [4, 5], reuse, step: 64).reused == 384)
        #expect(reuse.common?.tokens.count == 192)
        // One that reaches into the question does not, so the shared part grows.
        Self.read(Self.text(400) + Array(repeating: 1, count: 100), reuse, step: 64)
        Self.read(Self.text(400) + Array(repeating: 2, count: 100), reuse, step: 64)
        #expect(reuse.common?.tokens.count == 384)
        #expect(Self.read(Self.text(400) + Array(repeating: 3, count: 100), reuse, step: 64).reused == 384)
    }

    /// Found in the saved measurements: what an unrelated prompt left behind must not stop the next turn from leaving
    /// something for the question after it (D4). The question's last whole step stands in for the shared part, because
    /// the next step of its reply replaces the last state (audit run-1: the old guard passed the earlier version).
    @Test func aStaleSharedPartDoesNotBlockTheNextOne() {
        let reuse = Reuse()
        Self.read(Self.text(1_200, from: 50_000), reuse)
        #expect(reuse.common?.tokens.count == 1_024)
        let question = Self.text(1_100) + Array(repeating: 1, count: 15)
        Self.read(question, reuse)
        #expect(reuse.common?.tokens.count == 1_024)
        #expect(reuse.common?.tokens.first == 1_000)
        Self.read(question + Array(repeating: 1, count: 700), reuse)
        #expect(reuse.last?.tokens.count == 1_536)
        #expect(Self.read(Self.text(1_100) + Array(repeating: 2, count: 15), reuse).reused == 1_024)
    }

    /// A prompt read without whole steps (step 0) neither starts from a state nor keeps one, and leaves what is kept.
    @Test func aPromptWithoutAStepSizeKeepsAndUsesNothing() {
        let reuse = Reuse()
        Self.read(Self.text(1_200), reuse)
        let run = reuse.start(Self.text(1_200), model: 1, removals: 0, step: 0)
        #expect(run.entry == nil)
        #expect(run.commonEnd == 0 && run.lastEnd == 0)
        for position in [0, 512, 1_024, 1_199] { #expect(!reuse.wantsState(of: run, at: position)) }
        #expect(reuse.last?.tokens.count == 1_024)
    }

    /// A last state the new prompt does not repeat goes when the prompt starts, so its memory is free while it runs.
    @Test func aLastStateThePromptDoesNotRepeatGoesAtTheStart() {
        let reuse = Reuse()
        Self.read(Self.text(1_200), reuse)
        #expect(reuse.last != nil)
        let run = reuse.start(Self.text(1_200, from: 9_000), model: 1, removals: 0, step: 512)
        #expect(run.entry == nil)
        #expect(reuse.last == nil)
        #expect(reuse.common?.tokens.count == 1_024)
    }

    /// An edited passage, changed tools or another chat change the tokens, and nothing is used from the first changed
    /// token on.
    @Test(arguments: [0, 40, 700, 1_298])
    func changedTextIsNeverReused(at index: Int) {
        let reuse = Reuse()
        Self.read(Self.text(1_300), reuse)
        Self.read(Self.text(1_400), reuse)
        var changed = Self.text(1_300)
        changed[index] = 7
        #expect(Self.read(changed, reuse).reused <= index)
        // Nor does the old text stay as the last prompt.
        #expect(reuse.last?.state == Array(changed.prefix(1_024)))
    }

    /// A state read in other steps does not end on this prompt's steps.
    @Test func aStateOfAnotherStepIsNotUsed() {
        let reuse = Reuse()
        Self.read(Self.text(1_300), reuse, step: 64)
        #expect(reuse.last?.tokens.count == 1_280)
        #expect(Self.read(Self.text(1_400), reuse).reused == 0)
        #expect(Self.read(Self.text(1_400), reuse).reused == 1_024)
    }

    @Test func aPromptThatEndsInsideAKeptOneStartsOver() {
        let reuse = Reuse()
        Self.read(Self.text(1_100), reuse)
        #expect(Self.read(Self.text(1_024), reuse).reused == 0)
    }

    /// The same tokens mean something else to another model, and to the same model loaded again.
    @Test func anotherModelStartsOver() {
        let reuse = Reuse()
        Self.read(Self.text(1_200), reuse, model: 1)
        #expect(Self.read(Self.text(1_200), reuse, model: 2).reused == 0)
        #expect(reuse.last?.model == 2 && reuse.common?.model == 2)
        #expect(Self.read(Self.text(1_200), reuse, model: 1).reused == 0)
        // A short prompt keeps no shared part of its own, and the other model's goes all the same.
        Self.read([1, 2, 3], reuse, model: 2)
        #expect(reuse.common == nil)
    }

    /// Memory pressure, five idle minutes and an unload all clear. A prompt that is being read puts nothing back.
    @Test func clearingAlsoHoldsForAPromptThatIsBeingRead() {
        let reuse = Reuse()
        Self.read(Self.text(1_200), reuse)
        Self.read(Self.text(2_600, from: 9_000), reuse, during: { reuse.clear() })
        #expect(reuse.isEmpty)
        #expect(Self.read(Self.text(2_600, from: 9_000), reuse).reused == 0)
        #expect(Self.read(Self.text(2_600, from: 9_000), reuse).reused == 2_560)
    }

    @Test func removedTextGoesAtOnce() {
        let reuse = Reuse()
        Self.read(Self.text(1_200), reuse)
        reuse.removed(1)
        #expect(reuse.isEmpty)
        // Read before the removal, sent or still queued: it runs whole and leaves nothing.
        #expect(Self.read(Self.text(1_200), reuse, removals: 0) == (0, [512, 512, 175]))
        #expect(reuse.isEmpty)
        Self.read(Self.text(1_200), reuse, removals: 1)
        #expect(Self.read(Self.text(1_200), reuse, removals: 1).reused == 1_024)
        // A late one neither uses nor replaces what newer prompts left.
        #expect(Self.read(Self.text(1_300), reuse, removals: 0).reused == 0)
        #expect(reuse.last?.tokens.count == 1_024)
    }

    @Test func textRemovedWhileItIsReadIsNotKept() {
        let reuse = Reuse()
        Self.read(Self.text(2_600), reuse, during: { reuse.removed(1) })
        #expect(reuse.isEmpty)
    }

    /// The prompt itself says that something was removed, in case it arrives before the message or the message is lost.
    @Test func aPromptFromAfterARemovalDropsWhatCameBefore() {
        let reuse = Reuse()
        Self.read(Self.text(1_200), reuse, removals: 1)
        #expect(Self.read(Self.text(1_200), reuse, removals: 2).reused == 0)
        #expect(Self.read(Self.text(1_200), reuse, removals: 1).reused == 0)
        reuse.removed(1)
        #expect(Self.read(Self.text(1_200), reuse, removals: 1).reused == 0)
        #expect(reuse.isEmpty)
    }

    /// Random chats on two models, with prompts of both running in turns, clears and removals. Nothing kept is ever of
    /// another model, from before a removal or not the exact beginning of the prompt that uses it.
    @Test func randomPromptsNeverStartFromTheWrongState() {
        struct State: Equatable {
            var tokens: [Int]
            var model: Int
            var removals: Int
        }
        struct Reading {
            let prompt: [Int]
            let model: Int
            let removals: Int
            let run: PromptReuse<State>.Run
            var position: Int
        }
        var random = SplitMix(state: 7)
        let reuse = PromptReuse<State>()
        var removals = 0
        var readings: [Reading] = []
        var reused = 0
        for _ in 0..<20_000 {
            switch Int.random(in: 0..<100, using: &random) {
            case 0: reuse.clear()
            case 1:
                removals += 1
                // Half of the messages are lost; the next prompt then tells.
                if Bool.random(using: &random) { reuse.removed(removals) }
            case 2..<30 where readings.count < 3:
                // The next step of an earlier reply, or a new question.
                var prompt = Self.text(Int.random(in: 1...9, using: &random) * 40)
                if let earlier = readings.randomElement(using: &random), Bool.random(using: &random) {
                    prompt = earlier.prompt
                }
                for _ in 0..<Int.random(in: 1...300, using: &random) {
                    prompt.append(Int.random(in: 0...1, using: &random))
                }
                let model = Int.random(in: 0...9, using: &random) == 0 ? 2 : 1
                let read = max(0, removals - (Int.random(in: 0...9, using: &random) == 0 ? 1 : 0))
                let run = reuse.start(prompt, model: model, removals: read, step: 64)
                if let entry = run.entry {
                    reused += 1
                    #expect(entry.tokens.count % 64 == 0)
                    #expect(
                        entry.state
                            == State(
                                tokens: Array(prompt.prefix(entry.tokens.count)), model: model, removals: read))
                }
                readings.append(
                    Reading(
                        prompt: prompt, model: model, removals: read, run: run,
                        position: run.entry?.tokens.count ?? 0))
            default:
                guard let index = readings.indices.randomElement(using: &random) else { continue }
                var reading = readings[index]
                let end = reading.position < reading.run.commonEnd ? reading.run.commonEnd : reading.prompt.count - 1
                guard reading.position < end else {
                    readings.remove(at: index)
                    continue
                }
                reading.position += min(64, end - reading.position)
                readings[index] = reading
                if reuse.wantsState(of: reading.run, at: reading.position) {
                    #expect(reading.position % 64 == 0)
                    reuse.keep(
                        State(
                            tokens: Array(reading.prompt.prefix(reading.position)), model: reading.model,
                            removals: reading.removals),
                        of: reading.run, at: reading.position)
                }
            }
        }
        #expect(reused > 200)
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
