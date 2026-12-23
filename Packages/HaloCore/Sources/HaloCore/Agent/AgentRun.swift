import Foundation

/// One Ask reply that may call tools: its numbers, what it has read, its limits and its messages (add-agent-tools D3,
/// D4). It runs nothing and knows no library.
public struct AgentRun: Equatable, Sendable {
    /// What one number stands for. `kind` is an `AskSourceRecord.kind` or another library kind, such as `folder`.
    public struct Source: Equatable, Sendable {
        public var kind: String
        public var id: String
        /// UTF-16 offsets of the words that were read. Nil is the item itself, such as a row of a list.
        public var span: Range<Int>?

        public init(kind: String, id: String, span: Range<Int>? = nil) {
            self.kind = kind
            self.id = id
            self.span = span
        }
    }

    /// The last of these rounds has no tools, so that it ends in an answer.
    public static let maximumRounds = 6
    public static let maximumWrongCalls = 2
    /// `LLMRequest.maxTokens`: a note's text is an argument, so a round needs more room than an answer.
    public static let replyTokens = 2_048
    public static let searchTokens = 1_200
    public static let pageTokens = 1_500
    /// All results of one run together.
    public static let resultTokens = 4_000
    public static let maximumChangedItems = 5
    /// Cards that may wait for the owner in one reply, one per tool at most (D6).
    public static let maximumCards = 3
    static let leftOut = "(left out to save room)"

    /// Whether the run has read text that the owner did not write. It never clears.
    public private(set) var hasReadOutsideText: Bool
    private var sources: [Source]
    private var exchange: [LLMMessage] = []
    private var finished: [LLMToolCall: String] = [:]
    private var round = 0
    private var wrongCalls = 0
    private var cards: Set<AgentToolName> = []

    /// - Parameters:
    ///   - passages: the sources in the prompt, in the order of their numbers, which start at 1.
    ///   - changed: what Halo created or changed earlier in this chat, oldest first. The last five get numbers.
    ///   - outside: whether the prompt holds text that the owner did not write.
    public init(passages: [Source], changed: [Source] = [], outside: Bool = false) {
        sources = passages
        hasReadOutsideText = outside
        for source in changed.suffix(Self.maximumChangedItems) { _ = number(for: source) }
    }

    // MARK: Numbers

    public func source(_ number: Int) -> Source? {
        sources.indices.contains(number - 1) ? sources[number - 1] : nil
    }

    /// The number of `source`, which is new unless the model has seen the same words or, without a span, the same item.
    /// Register only a new one: the item behind an old number may have changed since.
    public mutating func number(for source: Source) -> (number: Int, isNew: Bool) {
        let known = sources.firstIndex {
            $0.kind == source.kind && $0.id == source.id && (source.span == nil || $0.span == source.span)
        }
        if let known { return (known + 1, false) }
        sources.append(source)
        return (sources.count, true)
    }

    // MARK: Cards

    /// How many calls of this reply wait for the owner (D6).
    public var cardCount: Int { cards.count }

    /// Whether a card of this tool already waits, so a second one is refused.
    public func hasCard(for tool: AgentToolName) -> Bool { cards.contains(tool) }

    /// What this answer created itself. Changing it later in the same answer needs no name from the owner.
    public private(set) var created: Set<AgentItem> = []

    public mutating func didCreate(_ item: AgentItem) { created.insert(item) }

    /// Records a card that now waits for the owner.
    public mutating func opened(card tool: AgentToolName) { cards.insert(tool) }

    // MARK: Reading

    /// Call it before the text joins the run.
    public mutating func read(outside: Bool) {
        hasReadOutsideText = hasReadOutsideText || outside
    }

    // MARK: Rounds

    /// Starts the next round. False means it is the last: ask it with an empty `LLMRequest.tools`.
    public mutating func startRound() -> Bool {
        round += 1
        if wrongCalls >= Self.maximumWrongCalls { round = Self.maximumRounds }
        return round < Self.maximumRounds
    }

    /// The messages to add after the prompt. The oldest results give way when all of them are too long together.
    public var messages: [LLMMessage] {
        var room = Self.resultTokens
        var messages = exchange
        for index in messages.indices.reversed() where messages[index].role == .tool {
            room -= AskPrompt.tokens(messages[index].content)
            if room < 0 { messages[index].content = Self.leftOut }
        }
        return messages
    }

    /// Adds a reply that called tools. Answer its calls next, in order.
    public mutating func add(_ reply: LLMResult) {
        exchange.append(
            LLMMessage(role: .assistant, content: reply.text, calls: reply.calls.isEmpty ? nil : reply.calls))
    }

    /// What the same call gave before in this run. Return it again: a change never runs twice.
    public func earlierResult(of call: LLMToolCall) -> String? {
        finished[call]
    }

    /// Adds the answer to one call, without the characters that nobody sees (task 1.15a). `call` is nil for one that
    /// the service could not read.
    public mutating func answer(_ call: LLMToolCall?, _ result: Result<String, AgentCallError>) {
        let text: String
        switch result {
        case .success(let value):
            wrongCalls = 0
            let limit = call?.name == AgentToolName.searchLibrary.rawValue ? Self.searchTokens : Self.pageTokens
            text = String(AskPrompt.seen(value).prefix(Int(Double(limit) * AskPrompt.charactersPerToken)))
            if let call, finished[call] == nil { finished[call] = text }
        case .failure(let error):
            wrongCalls += 1
            text = "Error: " + AskPrompt.seen(error.message)
        }
        exchange.append(LLMMessage(role: .tool, content: text))
    }
}

extension AgentCallError {
    /// For a call that was cut off, malformed, or beside other text, where it could be a quotation.
    public static let unreadable = AgentCallError(
        "the call could not be read, so nothing was done. Write only the call again, and write a long text in parts. "
            + "A note cannot hold the marks that begin a tool call or a function, so such text cannot be written.")
}
