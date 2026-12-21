import HaloCore
import Testing

@Suite struct ConversationCutterTests {
    typealias Answer = ConversationCutter.Answer

    /// What the answers add up to: each conversation's journaled seconds, piece by piece.
    struct Ledger {
        var conversations: [[ClosedRange<Int>]] = []
        var open: [ClosedRange<Int>]?
        var pieceStart: Int?
        var journaled: Int?
        var answered: Set<Int> = []
        var problems: [String] = []

        mutating func apply(_ answers: [Answer], second: Int) {
            for answer in answers {
                switch answer {
                case .beginPiece(let at):
                    if pieceStart != nil { problems.append("piece begun twice at \(second)") }
                    if open == nil { open = [] }
                    pieceStart = at
                    journaled = at - 1
                    if at > second { problems.append("piece begins after its second at \(second)") }
                case .journal(let through):
                    guard let last = journaled else {
                        problems.append("journal without a piece at \(second)")
                        continue
                    }
                    if through > second { problems.append("journal ahead of the stream at \(second)") }
                    if through <= last { problems.append("journal went back at \(second)") }
                    for value in (last + 1)...max(last + 1, through) where value <= through {
                        if !answered.insert(value).inserted { problems.append("second \(value) answered twice") }
                    }
                    journaled = through
                case .endPiece(let at):
                    guard let start = pieceStart, let last = journaled else {
                        problems.append("end without a piece at \(second)")
                        continue
                    }
                    if at != last + 1 { problems.append("piece end \(at) is not after \(last)") }
                    if last >= start { open?.append(start...last) }
                    pieceStart = nil
                    journaled = nil
                case .endConversation:
                    if pieceStart != nil { problems.append("conversation ended with an open piece at \(second)") }
                    guard let pieces = open else {
                        problems.append("conversation ended twice at \(second)")
                        continue
                    }
                    conversations.append(pieces)
                    open = nil
                }
            }
        }
    }

    /// Feeds `speech` (one flag per second, from second 0) and then `end()`.
    static func run(_ speech: [Bool], end: Bool = true) -> (Ledger, ConversationCutter) {
        var cutter = ConversationCutter()
        var ledger = Ledger()
        for (second, flag) in speech.enumerated() {
            ledger.apply(cutter.feed(second: second, hasSpeech: flag), second: second)
        }
        if end { ledger.apply(cutter.end(), second: speech.count) }
        return (ledger, cutter)
    }

    static func stream(_ length: Int, speechAt seconds: [Int]) -> [Bool] {
        let set = Set(seconds)
        return (0..<length).map { set.contains($0) }
    }

    static func stream(_ length: Int, speechIn ranges: [Range<Int>]) -> [Bool] {
        (0..<length).map { second in ranges.contains { $0.contains(second) } }
    }

    @Test func theNumbers() {
        #expect(ConversationCutter.lead == 2)
        #expect(ConversationCutter.tail == 2)
        #expect(ConversationCutter.pieceGap == 30)
        #expect(ConversationCutter.conversationGap == 300)
        #expect(ConversationCutter.softLimit == 25 * 60)
        #expect(ConversationCutter.hardLimit == 30 * 60)
    }

    @Test func silenceAnswersNothing() {
        var cutter = ConversationCutter()
        for second in 0..<3_600 { #expect(cutter.feed(second: second, hasSpeech: false).isEmpty) }
        #expect(cutter.end().isEmpty)
    }

    @Test func aWordBeginsTwoSecondsEarlierAndKeepsTwoAfter() {
        var cutter = ConversationCutter()
        for second in 0..<10 { #expect(cutter.feed(second: second, hasSpeech: false).isEmpty) }
        #expect(cutter.feed(second: 10, hasSpeech: true) == [.beginPiece(at: 8), .journal(through: 10)])
        #expect(cutter.feed(second: 11, hasSpeech: false) == [.journal(through: 11)])
        #expect(cutter.feed(second: 12, hasSpeech: false) == [.journal(through: 12)])
        // The third second after the speech waits.
        #expect(cutter.feed(second: 13, hasSpeech: false).isEmpty)
        #expect(cutter.lastJournaled == 12)
    }

    @Test func theLeadNeverStartsBeforeTheFirstSecondFed() {
        var cutter = ConversationCutter()
        #expect(cutter.feed(second: 100, hasSpeech: false).isEmpty)
        #expect(cutter.feed(second: 101, hasSpeech: true) == [.beginPiece(at: 100), .journal(through: 101)])
        var first = ConversationCutter()
        #expect(first.feed(second: 0, hasSpeech: true) == [.beginPiece(at: 0), .journal(through: 0)])
    }

    @Test func aPauseOf29SecondsStaysInThePiece() {
        let (ledger, _) = Self.run(Self.stream(80, speechAt: [10, 40]))
        #expect(ledger.problems.isEmpty, "\(ledger.problems)")
        #expect(ledger.conversations == [[8...42]])
    }

    @Test func aPauseOf30SecondsEndsThePiece() {
        // Speech at 10, silent 11 to 40 (30 s), speech at 41: the piece ended at 40 after its tail.
        var cutter = ConversationCutter()
        var answers: [Answer] = []
        for second in 0...39 { answers += cutter.feed(second: second, hasSpeech: second == 10) }
        #expect(cutter.pieceOpen)
        #expect(cutter.feed(second: 40, hasSpeech: false) == [.endPiece(at: 13)])
        #expect(!cutter.pieceOpen)
        #expect(cutter.conversationStart == 8)
    }

    @Test func aPauseOf31SecondsIsDroppedAfterItsFirstTwoSeconds() {
        let (ledger, _) = Self.run(Self.stream(80, speechAt: [10, 42]))
        #expect(ledger.problems.isEmpty, "\(ledger.problems)")
        // One conversation, two pieces: 13 to 39 were never answered; 40 and 41 lead the second piece.
        #expect(ledger.conversations == [[8...12, 40...44]])
        #expect(ledger.answered.isDisjoint(with: Set(13...39)))
    }

    @Test func fiveMinutesWithoutSpeechEndTheConversation() {
        var cutter = ConversationCutter()
        for second in 0...10 { _ = cutter.feed(second: second, hasSpeech: second == 10) }
        for second in 11...308 { _ = cutter.feed(second: second, hasSpeech: false) }
        #expect(cutter.feed(second: 309, hasSpeech: false).isEmpty)
        #expect(cutter.conversationStart == 8)
        #expect(cutter.feed(second: 310, hasSpeech: false) == [.endConversation])
        #expect(cutter.conversationStart == nil)
        // Speech after 299 quiet seconds joins the same conversation as a new piece; after 300 it starts another.
        let (ledger, _) = Self.run(Self.stream(400, speechAt: [10, 310]))
        #expect(ledger.conversations == [[8...12, 308...312]])
        let (apart, _) = Self.run(Self.stream(400, speechAt: [10, 311]))
        #expect(apart.conversations == [[8...12], [309...313]])
    }

    @Test func after25MinutesTheFirstSecondWithoutSpeechEndsIt() {
        // Speech from 0 to 1499 with one quiet second at 1000: the quiet second is still before 25 minutes.
        let speech = Self.stream(1_600, speechIn: [0..<1_000, 1_001..<1_500])
        let (ledger, _) = Self.run(speech)
        #expect(ledger.problems.isEmpty, "\(ledger.problems)")
        // 1500 is the first quiet second at 25 minutes: the conversation ends before it.
        #expect(ledger.conversations == [[0...1_499]])
        // Speech continuing through 1500 keeps it going until its next quiet second.
        let longer = Self.stream(1_600, speechIn: [0..<1_520])
        #expect(Self.run(longer).0.conversations == [[0...1_519]])
    }

    @Test func thirtyMinutesIsTheMost() {
        let (ledger, _) = Self.run(Self.stream(1_801, speechIn: [0..<1_801]))
        #expect(ledger.conversations == [[0...1_799], [1_800...1_800]])
        let (shorter, _) = Self.run(Self.stream(1_800, speechIn: [0..<1_800]))
        #expect(shorter.conversations == [[0...1_799]])
    }

    @Test func seventyMinutesOfTalkLoseNoSecond() {
        let length = 70 * 60
        let (ledger, _) = Self.run(Self.stream(length, speechIn: [0..<length]))
        #expect(ledger.problems.isEmpty, "\(ledger.problems)")
        #expect(ledger.conversations == [[0...1_799], [1_800...3_599], [3_600...4_199]])
        #expect(ledger.answered == Set(0..<length))
    }

    @Test func endDropsWhatWaits() {
        var cutter = ConversationCutter()
        for second in 0...20 { _ = cutter.feed(second: second, hasSpeech: second == 10) }
        #expect(cutter.end() == [.endPiece(at: 13), .endConversation])
        #expect(cutter.end().isEmpty)
        // The next speech never reuses an answered second.
        #expect(cutter.feed(second: 21, hasSpeech: true) == [.beginPiece(at: 19), .journal(through: 21)])
        var close = ConversationCutter()
        _ = close.feed(second: 0, hasSpeech: true)
        _ = close.end()
        #expect(close.feed(second: 1, hasSpeech: true) == [.beginPiece(at: 1), .journal(through: 1)])
    }

    @Test func aHoleInTheStreamEndsTheConversation() {
        var cutter = ConversationCutter()
        _ = cutter.feed(second: 0, hasSpeech: true)
        #expect(
            cutter.feed(second: 60, hasSpeech: true) == [
                .endPiece(at: 1), .endConversation, .beginPiece(at: 60), .journal(through: 60),
            ])
        // A repeated or earlier second is ignored.
        #expect(cutter.feed(second: 60, hasSpeech: true).isEmpty)
        #expect(cutter.feed(second: 3, hasSpeech: true).isEmpty)
    }

    @Test func noSecondIsAnsweredTwiceInARandomDay() {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        var speech: [Bool] = []
        var talking = false
        for _ in 0..<(6 * 3_600) {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            if seed >> 58 == 0 { talking.toggle() }
            speech.append(talking && (seed >> 40) & 7 != 0)
        }
        let (ledger, _) = Self.run(speech)
        #expect(ledger.problems.isEmpty, "\(ledger.problems.prefix(5))")
        #expect(!ledger.conversations.isEmpty)
        for second in speech.indices where speech[second] { #expect(ledger.answered.contains(second)) }
        for pieces in ledger.conversations {
            let start = pieces.first!.lowerBound
            #expect(pieces.last!.upperBound - start < ConversationCutter.hardLimit)
        }
    }
}
