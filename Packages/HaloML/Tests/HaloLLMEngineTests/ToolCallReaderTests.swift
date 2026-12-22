import Foundation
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
    static let line = item.replacing("\n", with: "")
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
        Case(
            name: "JSON in a frame without its end", reply: #"a <tool_call>{"a":"}\"{","b":{}}. More"#,
            text: "a . More",
            malformed: 1),
        Case(
            name: "JSON in a frame and a closing mark in code",
            reply: "a <tool_call>{...}. `</tool_call>` ends it.\n" + item,
            text: "a . `</tool_call>` ends it.\n", malformed: 2),
        Case(
            name: "JSON that the closing mark cuts off", reply: #"a <tool_call>{"a":1</tool_call> b"#, text: "a  b",
            malformed: 1),
        Case(name: "JSON cut off in its last mark", reply: "a <tool_call>{}\n</to", text: "a ", malformed: 1),
        Case(
            name: "JSON that names a call", reply: #"<tool_call>{"a":"<tool_call>","b":"<function=x>"}</tool_call> b"#,
            text: " b", malformed: 3),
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
            name: "lost only its last mark", reply: "a\n" + item.dropLast(12), text: "a\n", calls: ["open_item"]),
        Case(name: "a second closing mark", reply: item + "</tool_call> b", text: " b", calls: ["open_item"]),
        Case(name: "closing marks alone", reply: "a </tool_call> b </function> c", text: "a  b  c", malformed: 1),
        Case(name: "an opening mark alone", reply: "a <tool_call> b", text: "a  b", malformed: 1),
        Case(name: "an empty frame", reply: "<tool_call></tool_call> b", text: " b", malformed: 1),
        Case(name: "cut off inside a mark", reply: "a <tool_ca", text: "a ", malformed: 1),
        // A mark in prose takes no text with it.
        Case(
            name: "an opening mark in prose",
            reply: "The mark <tool_call> opens a call. Here is a long answer. `</tool_call>` ends it. Bye.",
            text: "The mark  opens a call. Here is a long answer. `</tool_call>` ends it. Bye.", malformed: 1),
        Case(
            name: "a function in prose", reply: "Use <function=a in it. Here is more. </function> Bye.",
            text: "Use a in it. Here is more.  Bye.", malformed: 1),
        // In doubt about code a call does not run.
        Case(name: "a stray backtick", reply: "The ` key. " + item, text: "The ` key. ", malformed: 1),
        Case(name: "a stray backtick a line before", reply: "The ` key:\n" + item, text: "The ` key:\n", malformed: 1),
        Case(
            name: "a stray backtick in the paragraph before", reply: "The ` key.\n\n" + item + "\n\nThe ` key.",
            text: "The ` key.\n\n\n\nThe ` key.", calls: ["open_item"]),
        Case(
            name: "an escaped backtick", reply: #"The \` key."# + "\n" + item + " and `.",
            text: #"The \` key."# + "\n and `.", malformed: 1),
        Case(name: "an open fence", reply: "```\nplan\n\n" + item, text: "```\nplan\n\n", malformed: 1),
        Case(
            name: "an open fence and two calls", reply: "~~~\n" + item + "\n~~\n\n" + note + "\nso",
            text: "~~~\n\n~~\n\n\nso", malformed: 2),
        Case(
            name: "a call before an open fence", reply: item + "\n```\n" + note, text: "\n```\n", calls: ["open_item"],
            malformed: 1),
        Case(
            name: "a fence that its quote ends", reply: "> ```\n> plan\n```\n" + item, text: "> ```\n> plan\n```\n",
            malformed: 1),
        Case(
            name: "a fence that its list may end", reply: "1. So:\n   ```\n" + item + "\n   ```\n" + note,
            text: "1. So:\n   ```\n\n   ```\n", malformed: 2),
        Case(
            name: "a fence in raw HTML", reply: "<div>\n```\n" + item + "\n```\n", text: "<div>\n```\n\n```\n",
            malformed: 1),
        Case(name: "a call in a quote", reply: "> " + item, text: "> ", malformed: 1),
        Case(name: "a call in indented code", reply: "So:\n\n    " + item, text: "So:\n\n    ", malformed: 1),
        // A span ends with its block.
        Case(
            name: "backticks in two list items", reply: "- Press ` to open\n" + item + "\n- Press ` to close",
            text: "- Press ` to open\n\n- Press ` to close", malformed: 1),
        Case(
            name: "a backtick in a heading", reply: "# The ` key\n" + item + "\nUse ` now",
            text: "# The ` key\n\nUse ` now", malformed: 1),
        Case(
            name: "backticks in two table rows", reply: "| a |\n|---|\n| ` |\n" + item + "\n| ` |",
            text: "| a |\n|---|\n| ` |\n\n| ` |", malformed: 1),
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
            name: "parameters named in the text", reply: "Use\n<parameter=item> and\n<parameter=item>.\n" + item,
            text: "Use\n and\n.\n", calls: ["open_item"]),
        Case(
            name: "a value that names a parameter twice",
            reply: ToolCallTests.call(
                "create_note", [("title", "A"), ("text", "Use <parameter=title> B <parameter=title>")]),
            text: "", calls: ["create_note"]),
        Case(
            name: "a parameter twice in one line",
            reply: "<tool_call>\n<function=open_item>\n<parameter=item>1</parameter><parameter=item>2</parameter>"
                + "</function></tool_call>", text: "", malformed: 1),
        Case(
            name: "a combining mark after a name",
            reply: note.replacing("<parameter=title>\nPier\n", with: "<parameter=title>\u{301}Pier"), text: "",
            malformed: 1),
        // What stands around a block must not become a mark.
        Case(name: "a mark around a mark", reply: "a <tool_</parameter>call> b", text: "a <tool_ b"),
        Case(
            name: "a mark around a call", reply: "a <tool_" + item + "call> b", text: "a <tool_ b", malformed: 1),
        Case(
            name: "a closing mark around two calls", reply: "a </func" + item + note + "tion> b", text: "a </func b",
            malformed: 2),
        Case(
            name: "a mark in three parts", reply: "<tool</tool_call>_ca</function>ll> b", text: "<tool_ca b",
            malformed: 1),
        Case(
            name: "thinking around a call", reply: "a <thi" + item + "nk> b", text: "a <thi b", malformed: 1),
        // A call runs only at the beginning of a line or after the block before it, with no backtick and no tag before
        // it in its paragraph and no line before it that began with a tag.
        Case(name: "a call after text", reply: "Sure. " + item + "\n" + note, text: "Sure. \n", malformed: 2),
        Case(name: "a call after spaces", reply: "Sure.\n  " + item, text: "Sure.\n  ", calls: ["open_item"]),
        Case(
            name: "a call after a call and spaces", reply: item + " \t" + note, text: " \t",
            calls: ["open_item", "create_note"]),
        Case(
            name: "a call after a call and text", reply: item + " and " + note, text: " and ", calls: ["open_item"],
            malformed: 1),
        Case(name: "a call after a mark and text", reply: "x </parameter>" + item, text: "x ", malformed: 1),
        Case(name: "a call under a quote", reply: "> It says\n" + item, text: "> It says\n", malformed: 1),
        Case(
            name: "a call right after thinking without a beginning", reply: "Maybe.</think>" + item,
            text: "Maybe.</think>", calls: ["open_item"]),
        Case(
            name: "a call after JSON in a frame", reply: "<tool_call>{}</tool_call>\n\n" + item, text: "\n\n",
            malformed: 2),
        Case(
            name: "a call after a backtick in a link", reply: "See [a](b`c). " + item + " `", text: "See [a](b`c).  `",
            malformed: 1),
        Case(
            name: "a call after a backtick in a tag", reply: #"See <a href="`">. "# + item + " `",
            text: #"See <a href="`">.  `"#, malformed: 1),
        // Only Markdown, HTML and thinking quote. A line of its own between other signs is a call.
        Case(
            name: "a call between dollar signs", reply: "$$\n" + item + "\n$$", text: "$$\n\n$$", calls: ["open_item"]),
        Case(name: "a call after a list mark", reply: "- " + item, text: "- ", malformed: 1),
        Case(name: "a call under a span", reply: "Use `x`:\n" + item, text: "Use `x`:\n", malformed: 1),
        Case(
            name: "a call in the paragraph after a span, a tag and a link",
            reply: "Use `x`, <b>b</b> and [c](d).\n\n" + item, text: "Use `x`, <b>b</b> and [c](d).\n\n",
            calls: ["open_item"]),
        Case(name: "a call under a tag", reply: "So <code>\n" + item, text: "So <code>\n", malformed: 1),
        Case(
            name: "a call in a comment", reply: "<!--\na\n\n" + item + "\n-->", text: "<!--\na\n\n\n-->", malformed: 1),
        Case(
            name: "a call in raw HTML in a list", reply: "- <pre>\n\n" + item, text: "- <pre>\n\n", malformed: 1),
        // Where Markdown reads a line or a backtick in another way than it looks.
        Case(
            name: "a backtick in a tag", reply: #"Say <a href="`"> ` "# + item + " `", text: #"Say <a href="`"> `  `"#,
            malformed: 1),
        Case(
            name: "a backtick in a link", reply: "See [a](b`c) and ` " + item + " `", text: "See [a](b`c) and `  `",
            malformed: 1),
        Case(
            name: "backticks in raw HTML", reply: "<pre>\na\n\n` " + item + " `", text: "<pre>\na\n\n`  `", malformed: 1
        ),
        Case(
            name: "a stray backtick and a call in one line", reply: "The ` key. " + item.replacing("\n", with: ""),
            text: "The ` key. ", malformed: 1),
        Case(
            name: "a fence that a lone carriage return hides", reply: "```\rx ```\n\n" + item, text: "```\rx ```\n\n",
            malformed: 1),
        Case(
            name: "a backtick in a link definition", reply: "[a]: /u \"`\"\nx " + item + " `",
            text: "[a]: /u \"`\"\nx  `", malformed: 1),
        Case(
            name: "a backtick in a row without its first line", reply: "a | b\n--|--\n` | x\n" + item + " `",
            text: "a | b\n--|--\n` | x\n `", malformed: 1),
        Case(
            name: "a rule after a stray backtick", reply: "The ` key\n***\n" + item + " `", text: "The ` key\n***\n `",
            malformed: 1),
        Case(
            name: "a call after a mark in prose", reply: "a <tool_call> b\n\n" + item, text: "a  b\n\n", malformed: 2),
        Case(name: "a lone carriage return", reply: "a\r" + item, text: "a\r", malformed: 1),
        Case(
            name: "a span over an empty list item", reply: "The ` key\n1.\n" + item + " `", text: "The ` key\n1.\n `",
            malformed: 1),
        Case(
            name: "a quote after a stray backtick", reply: "The ` key\n> " + item + " `", text: "The ` key\n>  `",
            malformed: 1),
        Case(
            name: "an underlined heading after a stray backtick", reply: "The ` key\n===\n" + item + "\n`",
            text: "The ` key\n===\n\n`", malformed: 1),
        Case(
            name: "a table after a stray backtick", reply: "The ` key\na | b\n--|--\n" + item + "\n`",
            text: "The ` key\na | b\n--|--\n\n`", malformed: 1),
        Case(
            name: "raw HTML after a stray backtick", reply: "The ` key\n<div>\n" + item + "\n`",
            text: "The ` key\n<div>\n\n`", malformed: 1),
        Case(
            name: "a fence that is indented code", reply: "-     ```\n  a\n  ```\n" + item,
            text: "-     ```\n  a\n  ```\n", malformed: 1),
        Case(
            name: "a fence that goes on a paragraph", reply: "a\n2. ```\n   b\n   ```\n" + item,
            text: "a\n2. ```\n   b\n   ```\n", malformed: 1),
        Case(
            name: "a closing line too far in", reply: "1. a\n\n   ```\n   b\n     ```\n" + item,
            text: "1. a\n\n   ```\n   b\n     ```\n", malformed: 1),
        Case(
            name: "a closing line after a tab", reply: "> 1. ```\n>    b\n>\t```\n\n" + item,
            text: "> 1. ```\n>    b\n>\t```\n\n", malformed: 1),
        Case(
            name: "a line that opens no fence", reply: "``` a ` b\n\n" + item, text: "``` a ` b\n\n",
            calls: ["open_item"]),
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
            reply: "<think>a <tool_call>\n<function=create_note>\n<parameter=text>\nb</think> c\n" + item,
            text: "<think>a </think> c\n", calls: ["open_item"]),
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
            name: "thinking without a beginning", reply: "Maybe\n" + item + ", no.\n</think>\n" + note + " b",
            text: "Maybe\n, no.\n</think>\n b", calls: ["create_note"], malformed: 1),
        Case(
            name: "thinking in code", reply: "Write `<think>`.\n\n" + item + "\n\nOr `</think>`.",
            text: "Write `<think>`.\n\n\n\nOr `</think>`.", calls: ["open_item"]),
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

    static let refused: [(String, [Int])] = [
        ("Sure. " + item, [1, 0, 0]), ("Sure. " + item + "\n" + note, [1, 0, 0]), ("- " + item, [1, 0, 0]),
        ("Use `x`: " + item, [1, 0, 0]), ("Use `x`:\n" + item, [0, 1, 0]),
        ("The \\` key\nis new.\n" + item, [0, 1, 0]),
        ("The ` key.\n" + item, [0, 0, 1]), ("> It says\n" + item, [0, 0, 1]), ("<pre>\n" + item, [0, 0, 1]),
        ("Use `x` <b>\n" + item, [0, 0, 1]), (item + "\n" + note, [0, 0, 0]),
        (unreadable + " " + item, [0, 0, 0]), ("<think>Maybe " + item + "</think>", [0, 0, 0]),
        ("`" + item + "`", [0, 0, 0]),
    ]

    /// For the owner, what follows a removed block or the thinking begins a line.
    @Test(
        arguments: [
            (item + "<pre>\n\n" + note + "\n</pre>", true), ("<think>a</think><pre>\n\n" + note, false),
            ("a</think> <!--\n\n" + note + "\n-->", false), ("</parameter><pre>\n\n" + note, false),
            ("<think>a</think>- <pre>\n\n" + note, false), ("<think>a</think>> b\n" + note, false),
            (item + "```\n\n" + note + "\n```", true), (item + " ~~~\n\n" + note, true),
            ("<think>a</think>```xml\n\n" + note + "\n```", false), ("The ` key </parameter>\n" + note, false),
        ] as [(String, Bool)]) func whatFollowsARemovedBlockBeginsALine(reply: String, runsFirst: Bool)
    {
        #expect(Self.readEveryWay(reply).calls.map(\.name) == (runsFirst ? ["open_item"] : []))
    }

    /// Why a whole call was refused, for the gate. One that follows a refused call has no reason of its own.
    @Test(arguments: refused) func aRefusedCallNamesItsReason(reply: String, reasons: [Int]) {
        for size in [reply.count, 1] {
            var reader = ToolCallReader(format: .xmlFunction, tools: ToolCallTests.tools)
            for piece in Self.split(reply, at: Array(stride(from: size, to: reply.unicodeScalars.count, by: size))) {
                _ = reader.read(piece)
            }
            _ = reader.finish()
            #expect([reader.behindText, reader.underBacktick, reader.inDoubt] == reasons)
        }
    }

    /// In closed code a call is a quotation: it stays as written, is not run and is not counted.
    @Test(arguments: [
        "Use `\(item)` so.", "Use `` a ` \(item) `` so.", "Write `<tool_call>` first.", "```xml\n\(item)\n```\nok",
        "~~~\n\(item)\n~~~", "````\n```\n\(item)\n```\n````",
        "1. So:\n   ```\n   \(item.replacing("\n", with: "\n   "))\n\n   ```\n",
        "> ```\n> \(bare.replacing("\n", with: "\n> "))\n> ```",
        "```\n1. Example:\n    ```\n    \(item)\n    ```\n```",
        "```\n> ```\n\(item)\n```",
        "````\n\(item)\n```\n\(item)\n````", "```\n\(item)\n``` so\n```",
        "```\n``` so\n\(item)\n```",
    ]) func closedCodeIsAQuotation(reply: String) {
        for tools in [ToolCallTests.tools, []] {
            #expect(Self.readEveryWay(reply, tools: tools) == Reading(text: reply, calls: [], malformed: 0))
        }
    }

    /// The replies of the audits in which a quoted call ran, and other tags that quote, also ones that only look like
    /// thinking.
    @Test(arguments: [
        // A cell, a bare link and a link label take the backtick that seems to open a span.
        "| Key | Use |\n|---|---|\n| ` | `\(line)` |", "| a | b |\n|---|---|\n| ` | code such as ` \(line) ` |",
        "| Key | Use |\n|---|---|\n| ` | backtick, e.g. `x` then `\(line)` |", "| a |\n|---|\n| \(line) |",
        "See http://a.com/` or ` \(line) `", "See www.a.com/` or ` \(line) `", "See http://a.com/` or `\n\(item)\n`",
        "[foo][r`] or ` \(line) `\n\n[r`]: /u", "[foo][r`] or `\n\(item) `\n\n[r`]: /u",
        "![a][r`] ` \(line) `\n\n[r`]: /u",
        "<pre>\n\(item)\n</pre>", "<pre><code>\n\(item)\n</code></pre>", "<pre>\(line)</pre>",
        "Use <code>\(line)</code> so.", "<code>\n\(item)\n</code>", "<!--\n\(item)\n-->", "a <!-- \(line) --> b",
        // A line begins after its list and quote marks.
        "- <pre>\n\n\(item)", "> <pre>\n\n\(item)", "> 1. <pre>\n\n\(item)",
        "<kbd>\n\(item)\n</kbd>", "<samp>\(line)</samp>", "<script>\n\(item)\n</script>",
        "<example>\n\n\(item)\n\n</example>", "<blockquote>\n\(item)\n</blockquote>",
        "<thinking>\n\(item)\n</thinking>", "<THINK>\n\n\(item)\n</THINK>", "<think >\n\(item)\n</think >",
    ]) func aQuotedCallDoesNotRun(reply: String) {
        #expect(Self.readEveryWay(reply).calls.isEmpty)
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
        let reply = "A.\n" + long + " B.\n" + Self.item + " C."
        for size in [reply.count, 4_000, 7] {
            let pieces = Self.split(reply, at: Array(stride(from: size, to: reply.count, by: size)))
            let reading = Self.read(pieces)
            #expect(reading.text == "A.\n B.\n C.")
            #expect(reading.calls.map(\.name) == ["open_item"] && reading.malformed == 1)
        }
    }

    /// Else the call would be read, refused by its tool, and then stop the next request that tells the model so.
    @Test func argumentsTooDeepForTheNextRequestDoNotRun() throws {
        let tool = LLMTool(name: "t", description: "", parameters: #"{"properties":{"a":{"type":"array"}}}"#)
        for (depth, runs) in [(OrderedJSON.maximumDepth - 1, true), (OrderedJSON.maximumDepth, false)] {
            let value = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
            let reading = Self.read([ToolCallTests.call("t", [("a", value)])], tools: [tool])
            #expect(reading.calls.count == (runs ? 1 : 0) && reading.malformed == (runs ? 0 : 1))
            _ = try reading.calls.templateValue()
        }
    }

    struct Generator: RandomNumberGenerator {
        var state: UInt64 = 20_261_219
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    /// A reply of random parts, checked to read the same when it is cut at random places.
    static func random(_ parts: [String], using random: inout Generator) -> (reply: String, reading: Reading) {
        let reply = (0..<Int.random(in: 1...12, using: &random)).map { _ in parts.randomElement(using: &random)! }
            .joined()
        let whole = read([reply])
        let cuts = (1..<reply.unicodeScalars.count).filter { _ in Int.random(in: 0..<4, using: &random) == 0 }
        #expect(read(split(reply, at: cuts)) == whole, "\(reply.debugDescription) at \(cuts)")
        return (reply, whole)
    }

    /// Random replies from the parts of calls. Without backticks and tildes there is no code, so no mark may be left.
    @Test func noMarkIsLeftOutsideCode() {
        var random = Generator()
        let parts =
            Self.marks + ["<think>", "</think>", "open_item>", "title>", "\n", " ", "3", "{", "word"]
            + ["<tool_", "call>", "</", "<", "<func", "tion", "tion=open_item>", "item>", "<thi", "nk>"]
            + [Self.item, Self.note, Self.bare]
        for code in [[], ["`", "``", "```", "\n```\n", "\n\n", "\\"]] {
            for _ in 0..<3_000 {
                let (reply, reading) = Self.random(parts + code, using: &random)
                guard code.isEmpty else { continue }
                #expect(Self.marks.allSatisfy { !reading.text.contains($0) }, "\(reply.debugDescription)")
            }
        }
    }

    static let otherPairs = [
        "| ", " | ", "http://a.b/", "www.a.b/", "[a][r`]", "[r`]", "\n\n[r`]: /u\n\n",
    ]

    /// Foundation reads the same replies as Markdown. No call that stands in code there may run. A call that stands
    /// outside code there may only be shown next to the forms in which Halo pairs a backtick with another one than
    /// Markdown does: cells, bare links and link labels.
    @Test func noCallRunsThatMarkdownQuotes() throws {
        var random = Generator()
        let call = "<tool_call>\n<function=open_item>\n<parameter=item>\n3\n</parameter>\n</function>\n</tool_call>"
        let parts =
            ["`", "`", "``", "```", "\n```\n", "\n```\n", "\n~~~\n", "~~~", "````", "\n", "\n", "\n\n", "\\"]
            + [" ", "   ", "    ", "\t", "> ", "- ", "1. ", "2) ", "# ", "\n# a\n", "| a | b |\n|---|---|\n"]
            + ["\na | b\n:--|--\n", "| ", "word", "a ` b", "<b>", "\n<div>\n", "</b>", "<!-- ", " -->", "[a](b"]
            + [")", "\n---\n", "\n===\n", "[a]: ", "<a href=\"", "\">", "\r\n", "\n- ", "\n> ", "\n   ```\n"]
            + ["\n> ```\n", "- ```\n", "\n  ", "<pre>", "</pre>", "<code>", "</code>", "<!--\n"]
            + Self.otherPairs
            + Array(repeating: call, count: 12) + Array(repeating: call.replacing("\n", with: ""), count: 6)
        var (ran, quoted) = (0, 0)
        for _ in 0..<6_000 {
            let (written, _) = Self.random(parts, using: &random)
            // Each call gets its own number.
            let pieces = written.components(separatedBy: "3")
            let reply = pieces.indices.dropFirst().reduce(pieces[0]) { $0 + "\(1_000 + $1)" + pieces[$1] }
            let reading = Self.read([reply])
            // Its parser takes these lines for raw HTML after a list item, which CommonMark does not.
            let known = reply.replacing("</function>", with: "</function_>")
                .replacing("</parameter>", with: "</parameter_>")
            let markdown = try AttributedString(markdown: known, options: .init(interpretedSyntax: .full))
            var code: Set<Int> = []
            var marks = 0
            for run in markdown.runs {
                let isCode =
                    run.inlinePresentationIntent?.contains(.code) == true
                    || run.presentationIntent?.components.contains {
                        if case .codeBlock = $0.kind { true } else { false }
                    } == true
                let text = String(markdown[run.range].characters)
                for number in pieces.indices.dropFirst() where isCode && text.contains("\(1_000 + number)") {
                    code.insert(number)
                }
                for _ in text.ranges(of: "<tool_call>") {
                    marks += 1
                    if isCode { code.insert(-marks) }
                }
            }
            for call in reading.calls {
                let number = (1..<pieces.count).first { call.arguments.contains("\(1_000 + $0)") }!
                ran += 1
                #expect(
                    !code.contains(number) && (marks != pieces.count - 1 || !code.contains(-number)),
                    "runs \(number) of \(reply.debugDescription)")
            }
            for number in 1..<max(pieces.count, 1) where reading.text.contains("\(1_000 + number)") {
                quoted += 1
                // Foundation leaves out what stands behind the mark that opens a fence.
                let line = reply.components(separatedBy: "\n").first { $0.contains("\(1_000 + number)") } ?? ""
                let isOther =
                    Self.otherPairs.contains { reply.contains($0) }
                    || ["```", "~~~"].contains { line.contains($0) }
                #expect(isOther || code.contains(number), "shows \(number) of \(reply.debugDescription)")
            }
        }
        #expect(ran > 1_000 && quoted > 100)
    }

    /// 112 seconds for 160 KB before the reader remembered what it had searched.
    @Test(.timeLimit(.minutes(5)), arguments: [64_000, 200_000]) func longRepliesTakeLittleTime(size: Int) {
        func fill(_ part: String) -> String { String(repeating: part, count: size / part.utf8.count) }
        let start = "<tool_call>\n<function=create_note>\n<parameter=title>\nT\n</parameter>\n<parameter=text>\n"
        let end = "\n</parameter>\n</function>\n</tool_call>"
        let replies = [
            start + fill("> a\n") + end, start + fill(String(repeating: "word ", count: 12) + ">\n") + end,
            start + fill("> a\n"), start + fill("</param") + end, fill("1"), fill("-"), fill("> "), fill("- "),
            fill("<tool_call>"), fill("<tool_call> x "), fill("<function=a "), fill("<function=a>"), fill("<tool_ "),
            fill("<parameter=a>"), fill("</tool_call>"), fill(Self.item), fill("<think>" + Self.item),
            "<think>" + fill(Self.item), "<think>" + fill("<tool_call>"), "```\n" + fill("<tool_call> x\n"),
            "` " + fill("<tool_call> x "), "` " + fill("<b> "), fill("`a` "), fill("`"), "```" + fill("word "),
            fill("\n"), "`\n" + fill(" "), fill("` \n\n"), fill("```\n"), fill("``` a ` \n"), fill("a\\"),
            fill("</think>" + Self.item), start + fill("<tool_call>"), "<tool_call>{" + fill("<tool_call>{"),
            fill("<tool_call>{</tool_call>"), fill("<tool_call>{}"), fill("<tool_call>{\"a\"} "),
            "<tool_call>\n<function=create_note>\n" + fill("<parameter=a>\n1\n</parameter>\n") + end,
            "<tool_call>\n<function=create_note>\n" + fill("<parameter=a>\n1\n"),
        ]
        for reply in replies {
            let cuts = Array(stride(from: 5, to: reply.unicodeScalars.count, by: 5))
            let pieces = Self.split(reply, at: cuts)
            let begin = ContinuousClock.now
            let parts = Self.read(pieces)
            let whole = Self.read([reply])
            let time = ContinuousClock.now - begin
            #expect(parts == whole, "\(reply.prefix(40).debugDescription)")
            #expect(time < .seconds(10), "\(reply.prefix(40).debugDescription)")
        }
    }
}
