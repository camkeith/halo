import Testing

@testable import HaloCore

/// What an Ask prompt may start from, and when kept state must go (speed-up-answers D3 to D6). A state here is the
/// tokens it stands for, so every test also sees that a prompt only starts from its own beginning.
@Suite struct PromptReuseTests {
    typealias Reuse = PromptReuse<[Int]>

    /// Reads `prompt` as the generator does: full steps of 512 tokens, a stop at the common end, and a state kept
    /// wherever the rules want one. Returns where it started and its steps. `during` runs after the first step.
    @discardableResult
    static func read(
        _ prompt: [Int], _ reuse: Reuse, model: Int = 1, removals: Int = 0, during: () -> Void = {}
    ) -> (reused: Int, steps: [Int]) {
        let run = reuse.start(prompt, model: model, removals: removals, step: 512)
        let start = run.entry?.tokens.count ?? 0
        if let entry = run.entry {
            #expect(entry.state == Array(prompt.prefix(start)))
            #expect(start < prompt.count)
        }
        var position = start
        var steps: [Int] = []
        while position < prompt.count - 1 {
            let end = position < run.commonEnd ? run.commonEnd : prompt.count - 1
            steps.append(min(512, end - position))
            position += steps.last!
            if reuse.wantsState(of: run, at: position) {
                reuse.keep(Array(prompt.prefix(position)), of: run, at: position)
            }
            if steps.count == 1 { during() }
        }
        return (start, steps)
    }

    static func text(_ count: Int, from first: Int = 1_000) -> [Int] { Array(first..<(first + count)) }

    /// A question after 1,000 tokens of system text and tools.
    static func question(_ word: Int, _ count: Int) -> [Int] { text(1_000) + Array(repeating: word, count: count) }

    @Test func theNextStepOfAReplyContinuesFromTheWholeLastPrompt() {
        let reuse = Reuse()
        #expect(Self.read(Self.question(1, 100), reuse) == (0, [512, 512, 75]))
        #expect(Self.read(Self.question(1, 800), reuse) == (1_099, [512, 188]))
        // The last token is always read again, because it gives the first new one.
        #expect(Self.read(Self.question(1, 800), reuse) == (1_799, []))
    }

    @Test func anotherQuestionContinuesFromTheSharedPart() {
        let reuse = Reuse()
        Self.read(Self.text(400) + Array(repeating: 1, count: 100), reuse)
        // It stops once at the last multiple of 32 before token 400.
        #expect(Self.read(Self.text(400) + Array(repeating: 2, count: 100), reuse) == (0, [384, 115]))
        #expect(Self.read(Self.text(400) + Array(repeating: 3, count: 100), reuse) == (384, [115]))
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
        Self.read(Self.text(500), reuse)
        Self.read(Self.text(200) + [1, 2, 3], reuse)
        #expect(reuse.common?.tokens.count == 192)
        // Another stop must save at least 64 tokens.
        Self.read(Self.text(230) + [1, 2, 3], reuse)
        Self.read(Self.text(230) + [4, 5], reuse)
        #expect(reuse.common?.tokens.count == 192)
        Self.read(Self.text(400) + [1, 2, 3], reuse)
        Self.read(Self.text(400) + [4, 5], reuse)
        #expect(reuse.common?.tokens.count == 384)
    }

    /// Found in the saved measurements: what an unrelated prompt left behind must not stop the next turn from leaving
    /// something for the question after it (D4).
    @Test func aStaleSharedPartDoesNotBlockTheNextOne() {
        let reuse = Reuse()
        Self.read(Self.text(1_200, from: 50_000), reuse)
        #expect(reuse.common?.tokens.count == 1_024)
        Self.read(Self.text(700), reuse)
        Self.read(Self.text(900), reuse)
        #expect(Self.read(Self.text(600) + [1, 2, 3], reuse).reused == 512)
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
        #expect(reuse.last?.state == Array(changed.dropLast()))
    }

    @Test func aPromptThatEndsInsideAKeptOneStartsOver() {
        let reuse = Reuse()
        Self.read(Self.text(400), reuse)
        #expect(Self.read(Self.text(399), reuse).reused == 0)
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
        #expect(Self.read(Self.text(2_600, from: 9_000), reuse).reused == 2_599)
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
        #expect(Self.read(Self.text(1_200), reuse, removals: 1).reused == 1_199)
        // A late one neither uses nor replaces what newer prompts left.
        #expect(Self.read(Self.text(1_300), reuse, removals: 0).reused == 0)
        #expect(reuse.last?.tokens.count == 1_199)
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
