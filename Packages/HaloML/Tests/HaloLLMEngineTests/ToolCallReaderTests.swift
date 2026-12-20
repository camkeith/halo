import HaloCore
import MLXLMCommon
import Testing

@testable import HaloLLMEngine

/// Where a call begins and ends, and what is only a quotation (add-agent-tools D2). Most cases come from the two
/// audits of the contract.
@Suite struct ToolCallReaderTests {
    struct Reading: Equatable {
        var text: String
        var calls: [LLMToolCall]
        var malformed: Int
    }

    struct Case: CustomTestStringConvertible, Sendable {
        var name: String
        var reply: String
        var text: String
        var calls: [String] = []
        var malformed = 0
        var testDescription: String { name }
    }

    static let item = ToolCallTests.call("open_item", [("item", "3")])
    static let note = ToolCallTests.call("create_note", [("title", "Pier"), ("text", "One\nTwo")])
    static let bare = "<function=open_item>\n<parameter=item>\n3\n</parameter>\n</function>"
    static let unreadable = "<tool_call>\n<function=create_note>\ntitle: Pier\n</function>\n</tool_call>"
    /// The value has no end, so it runs on into whatever follows.
    static let open = "<tool_call>\n<function=create_note>\n<parameter=title>\nA\n</function>\n</tool_call>"
    static let marks = [
        "<tool_call>", "</tool_call>", "<function=", "</function>", "<parameter=", "</parameter>",
    ]

    /// Reads the pieces and checks that the streamed part is the beginning of the whole text.
    static func read(_ pieces: [String], tools: [LLMTool] = ToolCallTests.tools) -> Reading {
        var reader = ToolCallReader(format: .xmlFunction, tools: tools)
        let streamed = pieces.map { reader.read($0) }.joined()
        let text = streamed + reader.finish()
        return Reading(text: text, calls: reader.calls.map { LLMToolCall($0) }, malformed: reader.malformed)
    }

    static func split(_ text: String, at cuts: [Int]) -> [String] {
        let scalars = Array(text.unicodeScalars)
        var pieces: [String] = []
        for (start, end) in zip([0] + cuts, cuts + [scalars.count]) {
            var piece = String.UnicodeScalarView()
            piece.append(contentsOf: scalars[start..<end])
            pieces.append(String(piece))
        }
        return pieces
    }

    /// Cut anywhere, or into single characters, a reply reads as it does whole.
    static func readEveryWay(_ reply: String, tools: [LLMTool] = ToolCallTests.tools) -> Reading {
        let whole = read([reply], tools: tools)
        let count = reply.unicodeScalars.count
        for cuts in (1..<count).map({ [$0] }) + [Array(1..<count)] {
            let parts = read(split(reply, at: cuts), tools: tools)
            #expect(parts == whole, "cut at \(cuts.prefix(3)) of \(count)")
        }
        return whole
    }

    static let cases = [
        // Other dialects are text, so a quoted page is no call.
        Case(
            name: "Mistral's dialect", reply: #"It says: [TOOL_CALLS]open_item[ARGS]{"item":3} so."#,
            text: #"It says: [TOOL_CALLS]open_item[ARGS]{"item":3} so."#),
        Case(
            name: "Gemma's dialect", reply: "It says: <|tool_call>call:open_item{item:3}<tool_call|> so.",
            text: "It says: <|tool_call>call:open_item{item:3}<tool_call|> so."),
        Case(
            name: "JSON without a frame", reply: #"a {"name":"open_item","arguments":{"item":3}} b"#,
            text: #"a {"name":"open_item","arguments":{"item":3}} b"#),
        Case(
            name: "JSON in a frame",
            reply:
                #"a <tool_call>{"name":"create_note","arguments":{"title":"A","text":"t","title":"B"}}</tool_call> b"#,
            text: "a  b", malformed: 1),
        // After an unreadable call.
        Case(name: "unreadable, then a call", reply: unreadable + "\n" + item, text: "\n", malformed: 2),
        Case(name: "unreadable, then two calls", reply: unreadable + note + item, text: "", malformed: 3),
        Case(name: "unreadable, then text", reply: unreadable + "\nHere it is.", text: "\nHere it is.", malformed: 1),
        Case(name: "no end, then a call", reply: open + item + " b", text: " b", malformed: 2),
        Case(name: "no end, then two calls", reply: open + note + item, text: "", malformed: 3),
        Case(name: "no end, then text", reply: open + "\nHere it is.", text: "\nHere it is.", malformed: 1),
        Case(
            name: "no frame end, then text",
            reply: "<tool_call>\n<function=create_note>\ntitle\n</function>\nHere it is.", text: "\nHere it is.",
            malformed: 1),
        Case(
            name: "cut off, then a call", reply: "<tool_call>\n<function=create_note>\n" + item + " b", text: " b",
            malformed: 2),
        Case(name: "two openings", reply: "<tool_call>" + item + " b", text: " b", malformed: 2),
        // A call without a part of its frame.
        Case(name: "no frame", reply: "a " + bare + " b", text: "a  b", malformed: 1),
        Case(name: "no opening mark", reply: "a " + bare + "</tool_call> b", text: "a  b", malformed: 1),
        Case(
            name: "lost only its last mark", reply: "a " + item.dropLast(12), text: "a ", calls: ["open_item"]),
        Case(name: "a second closing mark", reply: item + "</tool_call> b", text: " b", calls: ["open_item"]),
        Case(name: "closing marks alone", reply: "a </tool_call> b </function> c", text: "a  b  c", malformed: 1),
        Case(name: "an opening mark alone", reply: "a <tool_call> b", text: "a b", malformed: 1),
        Case(name: "an empty frame", reply: "<tool_call></tool_call> b", text: " b", malformed: 1),
        Case(name: "cut off inside a mark", reply: "a <tool_ca", text: "a ", malformed: 1),
        // Code that is never closed is no code.
        Case(name: "a stray backtick", reply: "The ` key. " + item, text: "The ` key. ", calls: ["open_item"]),
        Case(
            name: "a stray backtick in the paragraph before", reply: "The ` key.\n\n" + item + "\n\nThe ` key.",
            text: "The ` key.\n\n\n\nThe ` key.", calls: ["open_item"]),
        Case(
            name: "an escaped backtick", reply: #"The \` key. "# + item + " and `.", text: #"The \` key.  and `."#,
            calls: ["open_item"]),
        Case(name: "an open fence", reply: "```\nplan\n\n" + item, text: "```\nplan\n\n", calls: ["open_item"]),
        Case(
            name: "a closed fence before", reply: "```\nplan `\n```\n" + item, text: "```\nplan `\n```\n",
            calls: ["open_item"]),
        Case(
            name: "a fence after a stray backtick", reply: "The ` key\n```\nplan\n```\n" + item + " `",
            text: "The ` key\n```\nplan\n```\n `", calls: ["open_item"]),
        Case(
            name: "backticks in a value",
            reply: ToolCallTests.call("create_note", [("title", "`A"), ("text", "`")]) + "`",
            text: "`", calls: ["create_note"]),
        // Parameters.
        Case(
            name: "parameters named in the text", reply: "Use\n<parameter=item> and\n<parameter=item>. " + item,
            text: "Use\n and\n. ", calls: ["open_item"]),
        Case(
            name: "a value that names a parameter twice",
            reply: ToolCallTests.call(
                "create_note", [("title", "A"), ("text", "Use <parameter=title> B <parameter=title>")]),
            text: "", calls: ["create_note"]),
        Case(
            name: "a parameter twice in one line",
            reply: "<tool_call>\n<function=open_item>\n<parameter=item>1</parameter><parameter=item>2</parameter>"
                + "</function></tool_call>", text: "", malformed: 1),
        // Thinking. A call in it was only considered.
        Case(
            name: "closed thinking", reply: "<think>\nMaybe " + item + ", no.\n</think>\nHi.",
            text: "<think>\nMaybe , no.\n</think>\nHi."),
        Case(
            name: "a call after closed thinking", reply: "<think>\nMaybe " + note + "\n</think>\n" + item + " b",
            text: "<think>\nMaybe \n</think>\n b", calls: ["open_item"]),
        Case(
            name: "an unreadable call in thinking", reply: "<think>" + unreadable + open + "</think>" + item,
            text: "<think></think>", calls: ["open_item"]),
        Case(
            name: "a call that thinking cuts off",
            reply: "<think>a <tool_call>\n<function=create_note>\n<parameter=text>\nb</think> c " + item,
            text: "<think>a </think> c ", calls: ["open_item"]),
        Case(
            name: "an unreadable call before thinking", reply: unreadable + "<think>" + item + "</think>" + item,
            text: "<think></think>", malformed: 2),
        Case(
            name: "code in thinking", reply: "<think>Use `" + item + "` or `x</think>" + item + " `",
            text: "<think>Use `` or `x</think> `", calls: ["open_item"]),
        Case(
            name: "thinking without an end", reply: "Hi. <think>\n" + item + " or " + note, text: "Hi. <think>\n or ",
            malformed: 2),
        Case(
            name: "thinking without a beginning", reply: "Maybe " + item + ", no.\n</think>\n" + note + " b",
            text: "Maybe , no.\n</think>\n b", calls: ["create_note"], malformed: 1),
        Case(
            name: "thinking in code", reply: "Write `<think>`. " + item + " Or `</think>`.",
            text: "Write `<think>`.  Or `</think>`.", calls: ["open_item"]),
        Case(
            name: "thinking in a value",
            reply: ToolCallTests.call("create_note", [("title", "<think>"), ("text", "</think>")]) + item,
            text: "", calls: ["create_note", "open_item"]),
        // What only looks like a mark.
        Case(
            name: "angle brackets", reply: "x < y, <b>a</b> <t> <tool> <to a> </t> 1<2",
            text: "x < y, <b>a</b> <t> <tool> <to a> </t> 1<2"),
        Case(name: "an accent after a call", reply: item + "\u{301} b", text: "\u{301} b", calls: ["open_item"]),
    ]

    @Test(arguments: cases) func readsTheReply(_ test: Case) {
        let reading = Self.readEveryWay(test.reply)
        #expect(reading.text == test.text)
        #expect(reading.calls.map(\.name) == test.calls)
        #expect(reading.malformed == test.malformed)
        // The last round offers no tools: the same text, and no call runs.
        let last = Self.readEveryWay(test.reply, tools: [])
        #expect(last.text == test.text)
        #expect(last.calls.isEmpty && last.malformed >= test.calls.count)
    }

    /// In closed code a call is a quotation: it stays as written, is not run and is not counted.
    @Test(arguments: [
        "Use `\(item)` so.", "Use `` a ` \(item) `` so.", "Write `<tool_call>` first.", "```xml\n\(item)\n```\nok",
        "~~~\n\(item)\n~~~", "````\n```\n\(item)\n```\n````", "1. So:\n   ```\n   \(item)\n\n   ```\n",
        "> ```\n> \(bare)\n> ```",
    ]) func closedCodeIsAQuotation(reply: String) {
        for tools in [ToolCallTests.tools, []] {
            #expect(Self.readEveryWay(reply, tools: tools) == Reading(text: reply, calls: [], malformed: 0))
        }
    }

    /// The span closes inside the value, so the call began in closed code and does not run. The rest is no quotation.
    @Test func codeThatClosesInsideACallKeepsItFromRunning() {
        let reading = Self.readEveryWay("The ` key. " + ToolCallTests.call("create_note", [("text", "a `b")]))
        #expect(reading.calls.isEmpty && reading.malformed == 1)
        #expect(
            reading.text == "The ` key. <tool_call>\n<function=create_note>\n<parameter=text>\na `b\n\n\n")
    }

    /// Only the mark waits for the end of the code, not the text before it.
    @Test func anOpenBacktickDoesNotHoldTheText() {
        var reader = ToolCallReader(format: .xmlFunction, tools: ToolCallTests.tools)
        #expect(reader.read("Press the ` key and") == "Press the ` key and")
        #expect(reader.read(" wait <tool_call> for") == " wait ")
        #expect(reader.read(" it`.") == "<tool_call> for it`.")
        #expect(reader.read("\n```\nlet a = 1") == "\n```\nlet a = 1")
    }

    /// Thinking streams as before; only a mark in it waits.
    @Test func thinkingIsNotHeldBack() {
        var reader = ToolCallReader(format: .xmlFunction, tools: ToolCallTests.tools)
        #expect(reader.read("<think>Let me see") == "<think>Let me see")
        #expect(reader.read(" `it` " + Self.item + " no") == " `it` ")
        #expect(reader.read("</think>Hi") == " no</think>Hi")
        #expect(reader.finish().isEmpty && reader.calls.isEmpty && reader.malformed == 0)
    }

    @Test func aCallOverTheLibrarysLimitIsNotShown() {
        let long = ToolCallTests.call(
            "create_note", [("title", "T"), ("text", String(repeating: "word ", count: 14_000))])
        let reply = "A. " + long + " B. " + Self.item + " C."
        for size in [reply.count, 4_000, 7] {
            let pieces = Self.split(reply, at: Array(stride(from: size, to: reply.count, by: size)))
            let reading = Self.read(pieces)
            #expect(reading.text == "A.  B.  C.")
            #expect(reading.calls.map(\.name) == ["open_item"] && reading.malformed == 1)
        }
    }

    /// Random replies from the parts of calls. Without backticks and tildes there is no code, so no mark may be left.
    @Test func noMarkIsLeftOutsideCode() {
        struct Generator: RandomNumberGenerator {
            var state: UInt64 = 20_261_219
            mutating func next() -> UInt64 {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return state ^ (state >> 29)
            }
        }
        var random = Generator()
        let parts =
            Self.marks + ["<think>", "</think>", "open_item>", "title>", "\n", " ", "3", "{", "word"]
            + [Self.item, Self.note, Self.bare]
        for code in [[], ["`", "``", "```", "\n```\n", "\n\n", "\\"]] {
            for _ in 0..<1_500 {
                let reply = (0..<Int.random(in: 1...12, using: &random))
                    .map { _ in (parts + code).randomElement(using: &random)! }.joined()
                let whole = Self.read([reply])
                let count = reply.unicodeScalars.count
                let cuts = (1..<count).filter { _ in Int.random(in: 0..<4, using: &random) == 0 }
                #expect(Self.read(Self.split(reply, at: cuts)) == whole, "\(reply.debugDescription) at \(cuts)")
                guard code.isEmpty else { continue }
                #expect(Self.marks.allSatisfy { !whole.text.contains($0) }, "\(reply.debugDescription)")
            }
        }
    }
}
