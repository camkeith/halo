import HaloCore
import Testing

/// Auditor's invariant tests for `ConversationCutter` (add-always-on D6, task 1.3) over seeded random speech.
@Suite struct ConversationCutterAttackTests {
    struct Generator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
    }

    /// Runs `speech` through a cutter and checks every D6 rule on what it journals.
    static func check(_ speech: [Bool]) {
        var cutter = ConversationCutter()
        var journaled = Set<Int>()
        var lastJournaled = -1
        var pieceOpen = false
        var conversationOpen = false
        var conversationStart = 0
        var conversationLast = 0
        for (second, hasSpeech) in speech.enumerated() {
            for answer in cutter.feed(second: second, hasSpeech: hasSpeech) {
                switch answer {
                case .beginPiece(let at):
                    #expect(!pieceOpen)
                    #expect(at > lastJournaled)
                    #expect(at >= second - ConversationCutter.lead)
                    if !conversationOpen {
                        conversationOpen = true
                        conversationStart = at
                    }
                    pieceOpen = true
                    lastJournaled = at - 1
                case .journal(let through):
                    #expect(pieceOpen)
                    #expect(through > lastJournaled)
                    #expect(through <= second)
                    for index in (lastJournaled + 1)...through {
                        #expect(journaled.insert(index).inserted, "second \(index) answered twice")
                    }
                    lastJournaled = through
                    conversationLast = through
                    #expect(conversationLast - conversationStart < ConversationCutter.hardLimit)
                case .endPiece(let at):
                    #expect(pieceOpen)
                    #expect(at == lastJournaled + 1)
                    pieceOpen = false
                case .endConversation:
                    #expect(conversationOpen)
                    #expect(!pieceOpen)
                    conversationOpen = false
                }
            }
        }
        // Every speech second is journaled.
        for (second, hasSpeech) in speech.enumerated() where hasSpeech {
            #expect(journaled.contains(second), "speech second \(second) lost")
        }
        // A journaled silent second is within `lead` before speech, within `tail` after it, or inside a pause shorter
        // than `pieceGap` that speech ended.
        let speechSeconds = speech.indices.filter { speech[$0] }
        for second in journaled where !speech[second] {
            let before = speechSeconds.last { $0 < second }
            let after = speechSeconds.first { $0 > second }
            let inLead = after.map { $0 - second <= ConversationCutter.lead } ?? false
            let inTail = before.map { second - $0 <= ConversationCutter.tail } ?? false
            let inPause = before.flatMap { b in after.map { a in a - b - 1 < ConversationCutter.pieceGap } } ?? false
            #expect(inLead || inTail || inPause, "silent second \(second) written")
        }
    }

    @Test(arguments: 1...40)
    func randomSpeechKeepsEveryRule(seed: Int) {
        var generator = Generator(state: UInt64(seed))
        var speech: [Bool] = []
        while speech.count < 4_000 {
            let run = Int(generator.next() % 400) + 1
            let talking = generator.next() % 3 == 0
            let short = Int(generator.next() % 40)
            speech += Array(repeating: talking, count: talking ? run : (generator.next() % 2 == 0 ? short : run))
        }
        Self.check(speech)
    }

    /// Exactly at each edge: a pause of 30 silent seconds is dropped after its first 2 s; 29 is kept whole.
    @Test func pauseEdges() {
        for gap in [28, 29, 30, 31] {
            var speech = Array(repeating: false, count: 5) + [true]
            speech += Array(repeating: false, count: gap) + [true] + Array(repeating: false, count: 40)
            Self.check(speech)
        }
    }
}
