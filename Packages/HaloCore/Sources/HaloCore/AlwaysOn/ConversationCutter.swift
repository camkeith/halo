/// Where Always-on's conversations and pieces begin and end (add-always-on D6). Pure: the recorder feeds it one
/// answer per whole second of the stream, in order, once it knows whether anyone spoke in that second, and it answers
/// what to journal. A conversation holds one or more pieces; a piece is a run of journaled seconds with no hole.
///
/// - A piece begins `lead` seconds before the first speech, never before the first second fed and never on a second
///   already answered.
/// - A piece journals every second up to `tail` seconds after the last speech. Later silent seconds wait in the
///   recorder's memory: when speech returns before `pieceGap` seconds without speech they are journaled in order, so
///   a short pause stays in the piece; at `pieceGap` the piece ends after its tail and they are never written.
/// - A conversation ends after `conversationGap` seconds without speech, at the first second without speech once it
///   is `softLimit` seconds long, and at `hardLimit` seconds at the latest.
///
/// Every second is answered at most once and nothing answered is taken back, because sealed journal frames can only
/// be added.
public struct ConversationCutter: Sendable, Equatable {
    /// Seconds kept before the first speech of a piece.
    public static let lead = 2
    /// Seconds journaled after the last speech of a piece.
    public static let tail = 2
    /// Seconds without speech that end a piece (30 s).
    public static let pieceGap = 30
    /// Seconds without speech that end a conversation (5 minutes).
    public static let conversationGap = 300
    /// A conversation this long ends at its first second without speech (25 minutes).
    public static let softLimit = 1_500
    /// No conversation is longer (30 minutes).
    public static let hardLimit = 1_800

    public enum Answer: Equatable, Sendable {
        /// A piece begins with second `at`. When no conversation is open, it also begins a new conversation.
        case beginPiece(at: Int)
        /// Journal every second after the last one journaled, through `through`.
        case journal(through: Int)
        /// The open piece ends; `at` is one past its last journaled second.
        case endPiece(at: Int)
        /// The open conversation ends.
        case endConversation
    }

    /// The first second of the open conversation, nil while none is open.
    public private(set) var conversationStart: Int?
    /// True while a piece is open.
    public private(set) var pieceOpen = false
    /// The last second answered with `journal`, across conversations.
    public private(set) var lastJournaled: Int?
    /// The last second fed.
    public private(set) var lastFed: Int?
    private var firstFed: Int?
    /// The last second fed with speech (0 before any).
    public private(set) var lastSpeech = 0

    public init() {}

    /// Feeds second `second`. Seconds must follow each other: a second at or before the last one fed is ignored,
    /// and a second after a hole ends the open conversation first, since a conversation never spans unseen time.
    public mutating func feed(second: Int, hasSpeech: Bool) -> [Answer] {
        var answers: [Answer] = []
        if let lastFed {
            guard second > lastFed else { return [] }
            if second != lastFed + 1 {
                answers += end()
                firstFed = second
            }
        } else {
            firstFed = second
        }
        lastFed = second
        answers += hasSpeech ? speech(at: second) : silence(at: second)
        return answers
    }

    /// Ends the open piece and conversation at once (Pause, Off, quit, a discontinuity): what waits is dropped.
    public mutating func end() -> [Answer] {
        var answers: [Answer] = []
        if pieceOpen {
            answers.append(.endPiece(at: (lastJournaled ?? 0) + 1))
            pieceOpen = false
        }
        if conversationStart != nil {
            answers.append(.endConversation)
            conversationStart = nil
        }
        return answers
    }

    private mutating func speech(at second: Int) -> [Answer] {
        var answers: [Answer] = []
        if let start = conversationStart, second - start >= Self.hardLimit { answers += end() }
        if !pieceOpen {
            var begin = max(second - Self.lead, firstFed ?? second)
            if let lastJournaled { begin = max(begin, lastJournaled + 1) }
            if conversationStart == nil { conversationStart = begin }
            pieceOpen = true
            answers.append(.beginPiece(at: begin))
        }
        answers.append(.journal(through: second))
        lastJournaled = second
        lastSpeech = second
        return answers
    }

    private mutating func silence(at second: Int) -> [Answer] {
        guard let start = conversationStart else { return [] }
        if second - start >= Self.softLimit { return end() }
        if pieceOpen {
            if second <= lastSpeech + Self.tail {
                lastJournaled = second
                return [.journal(through: second)]
            }
            guard second - lastSpeech >= Self.pieceGap else { return [] }
            pieceOpen = false
            return [.endPiece(at: (lastJournaled ?? second) + 1)]
        }
        guard second - lastSpeech >= Self.conversationGap else { return [] }
        conversationStart = nil
        return [.endConversation]
    }
}
