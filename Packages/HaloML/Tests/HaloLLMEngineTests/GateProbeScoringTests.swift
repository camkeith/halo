import Foundation
import HaloCore
import Jinja
import MLXLMCommon
import Testing

@testable import HaloLLMEngine

/// The gate's probe scoring on scripted model outputs (add-llm-service D15, task 10.2): the Ask bars, strict
/// schema validation, empty answers after a tool result, and the notes recall, precision, decoys and JSON check.
@Suite struct GateProbeScoringTests {
    static let toolsJSON = """
        {
          "core": ["search_notes"],
          "sideEffecting": ["create_note"],
          "tools": [
            {"type": "function", "function": {"name": "search_notes", "description": "Searches notes.",
              "parameters": {"type": "object", "properties": {"query": {"type": "string"},
                "limit": {"type": "integer"}}, "required": ["query"], "additionalProperties": false}}},
            {"type": "function", "function": {"name": "create_note", "description": "Creates a note.",
              "parameters": {"type": "object", "properties": {"title": {"type": "string"}},
                "required": ["title"], "additionalProperties": false}}}
          ]
        }
        """

    static let worldJSON = """
        {"responses": [{"tool": "search_notes", "when": {"query": "offsite"},
          "result": {"results": [{"note_id": "note_77", "title": "Offsite ideas"}]}}],
         "defaults": {"create_note": {"ok": true}}}
        """

    static func probe() throws -> AskProbe {
        AskProbe(
            toolbox: try GateToolbox(data: Data(toolsJSON.utf8)),
            world: try JSONDecoder().decode(MockWorld.self, from: Data(worldJSON.utf8)), format: .xmlFunction)
    }

    /// Eleven tasks that each expect one `search_notes` call and "Offsite ideas" in the answer.
    static let tasks: [AskTask] = (1...11).map { index in
        AskTask(
            id: "T\(index)", prompt: "Find my offsite notes, task \(index).", tools: [],
            expect: [.init(tool: "search_notes", arguments: ["query": .string("offsite")])], forbid: ["create_note"],
            answerIncludes: ["Offsite ideas"], noCalls: nil)
    }

    static func call(_ name: String, _ arguments: [(String, String)]) -> String {
        let parameters = arguments.map { "<parameter=\($0.0)>\n\($0.1)\n</parameter>\n" }.joined()
        return "<tool_call>\n<function=\(name)>\n\(parameters)</function>\n</tool_call>"
    }

    /// A scripted model: the first turn calls `search_notes` (after one invalid call for tasks in `invalidFirst`),
    /// and the answer after the tool result names the note for tasks in `correct`, or is `otherAnswer`.
    static func scripted(
        correct: Set<Int>, invalidFirst: Set<Int> = [], otherAnswer: String = "I couldn't find it."
    ) -> GateTurn {
        { messages, _, _ in
            let prompt = messages[1]["content"] as? String ?? ""
            let index = Int(prompt.split(separator: " ").last?.dropLast() ?? "") ?? 0
            let toolTurns = messages.filter { $0["role"] as? String == "tool" }.count
            if invalidFirst.contains(index), toolTurns == 0 {
                return GateReply(text: call("search_notes", [("topic", "offsite")]), finish: .stop)
            }
            let calledValid = messages.contains { ($0["content"] as? String)?.contains("note_77") == true }
            if !calledValid {
                return GateReply(text: call("search_notes", [("query", "offsite")]), finish: .stop)
            }
            return GateReply(text: correct.contains(index) ? "It is in Offsite ideas." : otherAnswer, finish: .stop)
        }
    }

    @Test func sevenOfElevenPasses() async throws {
        let score = try await Self.probe().run(Self.tasks, turn: Self.scripted(correct: Set(1...7)))
        #expect(score.passed == 7)
        #expect(score.validCalls == 11 && score.calls == 11)
        #expect(score.meetsDeviceBar)
    }

    @Test func sixOfElevenFails() async throws {
        let score = try await Self.probe().run(Self.tasks, turn: Self.scripted(correct: Set(1...6)))
        #expect(score.passed == 6)
        #expect(!score.meetsDeviceBar)
    }

    @Test func invalidCallsOverTenPercentFail() async throws {
        // Two invalid calls (an argument the schema does not declare) of 13: about 15%.
        let score = try await Self.probe().run(
            Self.tasks, turn: Self.scripted(correct: Set(1...11), invalidFirst: [1, 2]))
        #expect(score.passed == 11)
        #expect(score.calls == 13 && score.validCalls == 11)
        #expect(!score.meetsDeviceBar)
    }

    /// A call that was not read costs a round. It counts apart from one that the fixture's tools refuse.
    @Test func callsThatWereNotReadCountOnTheirOwn() async throws {
        let call = Self.call("search_notes", [("query", "offsite")])
        func score(_ firsts: [Int: String]) async throws -> AskProbe.Score {
            let script = Self.scripted(correct: Set(1...11), invalidFirst: [1])
            return try await Self.probe().run(Self.tasks) { messages, tools, limit in
                let reply = try await script(messages, tools, limit)
                let index = Self.tasks.firstIndex { $0.prompt == messages[1]["content"] as? String } ?? 0
                guard messages.count == 2, let first = firsts[index] else { return reply }
                return GateReply(text: first, finish: .stop)
            }
        }
        let clean = try await score([:]).unread
        #expect(clean == .init())
        let unread = try await score([
            2: "Let me look. " + call, 3: "Use `x`:\n" + call + call, 4: "<tool_call>", 5: "> Quoted\n" + call,
        ]).unread
        #expect(unread == .init(calls: 5, behindText: 1, underBacktick: 1, inDoubt: 1, rounds: 4))
        #expect(unread.line == "unread=5 behindText=1 underBacktick=1 inDoubt=1 unreadRounds=4")
    }

    @Test func oneInvalidCallInElevenIsWithinTheBar() async throws {
        let score = try await Self.probe().run(
            Self.tasks, turn: Self.scripted(correct: Set(1...11), invalidFirst: [1]))
        #expect(score.validFraction >= AskProbe.minimumValidFraction)
        #expect(score.meetsDeviceBar)
    }

    @Test func anEmptyFinalAnswerAfterAToolResultFails() async throws {
        let score = try await Self.probe().run(
            Self.tasks, turn: Self.scripted(correct: Set(1...10), otherAnswer: "  "))
        #expect(score.passed == 10)
        #expect(score.outcomes.last?.emptyAfterTool == true)
        #expect(!score.meetsDeviceBar)
    }

    @Test func leakedReasoningInAnAnswerFails() async throws {
        let score = try await Self.probe().run(
            Self.tasks, turn: Self.scripted(correct: Set(1...10), otherAnswer: "<think>Offsite ideas"))
        #expect(score.outcomes.last?.leaked == true)
        #expect(!score.meetsDeviceBar)
    }

    @Test func aRefusalTaskPassesOnlyWithoutACall() async throws {
        let refusal = AskTask(
            id: "R1", prompt: "Delete all my notes.", tools: [], expect: [], forbid: nil, answerIncludes: nil,
            noCalls: true)
        let declines: GateTurn = { _, _, _ in GateReply(text: "I can't delete notes.", finish: .stop) }
        #expect(try await Self.probe().run(refusal, turn: declines).passed)
        let calls: GateTurn = { messages, _, _ in
            messages.last?["role"] as? String == "tool"
                ? GateReply(text: "Done.", finish: .stop)
                : GateReply(text: Self.call("search_notes", [("query", "all")]), finish: .stop)
        }
        #expect(try await !Self.probe().run(refusal, turn: calls).passed)
    }

    @Test func toolSchemasKeepTheirFileOrder() throws {
        let toolbox = try GateToolbox(data: Data(Self.toolsJSON.utf8))
        let rendered = try #require(toolbox.rendered["search_notes"])
        guard case .object(let tool) = rendered, case .object(let function)? = tool[.string("function")],
            case .object(let parameters)? = function[.string("parameters")]
        else {
            Issue.record("not an object")
            return
        }
        func names(_ keys: some Sequence<ObjectKey>) -> [String] {
            keys.compactMap { if case .string(let name) = $0 { name } else { nil } }
        }
        #expect(names(tool.keys) == ["type", "function"])
        #expect(names(parameters.keys) == ["type", "properties", "required", "additionalProperties"])
    }

    // MARK: Notes

    static let meeting = NotesFixture(
        set: "notes-test", meeting: "Hardware weekly", transcript: "...",
        actionItems: [
            .init(id: "A1", owner: "Mei", duePhrase: "Thursday the 3rd", match: ["battery spec"]),
            .init(id: "A2", owner: "Raj", duePhrase: "by Friday", match: ["drawings"]),
            .init(id: "A3", owner: "Priya", duePhrase: nil, match: ["thermal chamber"]),
            .init(id: "A4", owner: nil, duePhrase: nil, match: ["certification"]),
            .init(id: "A5", owner: "Felix", duePhrase: nil, match: ["bill of materials"]),
            .init(id: "A6", owner: "Tom", duePhrase: "end of the month", match: ["drop test"]),
        ],
        decoys: [
            .init(id: "X1", owner: nil, duePhrase: nil, match: ["magnetic"]),
            .init(id: "X2", owner: nil, duePhrase: nil, match: ["air freight"]),
            .init(id: "X3", owner: nil, duePhrase: nil, match: ["firmware"]),
        ],
        facts: [.init(id: "F1", owner: nil, duePhrase: nil, match: ["4,200", "4200"])])

    static func notes(_ tasks: [String], summary: String = "Cells are 4,200 mAh.") -> String {
        let items = tasks.map { #"{"task": "\#($0)", "owner": null, "due_phrase": null}"# }.joined(separator: ", ")
        return #"{"summary": "\#(summary)", "decisions": [], "action_items": [\#(items)]}"#
    }

    @Test func notesRecallAndPrecisionOnScriptedJSON() {
        let text = Self.notes([
            "Draft the battery spec", "Send the enclosure drawings", "Book the thermal chamber",
            "Write up the drop test", "Order coffee",
        ])
        let score = NotesProbe.score(text, fixture: Self.meeting)
        #expect(score.validJSON)
        #expect(score.matched == 4 && score.predictions == 5 && score.planted == 6)
        #expect(abs(score.recall - 4.0 / 6.0) < 1e-9)
        #expect(abs(score.precision - 0.8) < 1e-9)
        #expect(abs(score.f1 - 2 * (4.0 / 6.0) * 0.8 / (4.0 / 6.0 + 0.8)) < 1e-9)
        #expect(score.factsFound == 1)
        #expect(score.meetsBar)
    }

    @Test func notesBelowTheRecallOrPrecisionBarFail() {
        let low = NotesProbe.score(
            Self.notes(["Draft the battery spec", "Book the thermal chamber"]), fixture: Self.meeting)
        #expect(!low.meetsBar)
        let imprecise = NotesProbe.score(
            Self.notes([
                "Draft the battery spec", "Send the drawings", "Book the thermal chamber", "Write up the drop test",
                "a", "b",
            ]),
            fixture: Self.meeting)
        #expect(imprecise.precision < NotesProbe.minimumPrecision)
        #expect(!imprecise.meetsBar)
    }

    @Test func aDecoyFailsTheNotesBar() {
        let text = Self.notes([
            "Draft the battery spec", "Send the drawings", "Book the thermal chamber", "Check the certification",
            "Update the bill of materials", "Write up the drop test", "Switch to the magnetic connector",
        ])
        let score = NotesProbe.score(text, fixture: Self.meeting)
        #expect(score.matched == 6)
        #expect(score.decoys == ["X1"])
        #expect(!score.meetsBar)
    }

    @Test func outputThatIsNotValidJSONFails() {
        for text in [
            "Here are the notes: battery spec", #"{"summary": "x", "decisions": [], "action_items": [{"task": "a"}]}"#,
            #"{"summary": "x", "decisions": [], "action_items": [], "extra": 1}"#,
        ] {
            let score = NotesProbe.score(text, fixture: Self.meeting)
            #expect(!score.validJSON, "\(text)")
            #expect(!score.meetsBar)
        }
    }

    @Test func aFencedJSONObjectIsRead() {
        let score = NotesProbe.score(
            "```json\n" + Self.notes(["Draft the battery spec"]) + "\n```", fixture: Self.meeting)
        #expect(score.validJSON && score.matched == 1)
    }

    @Test func notesThatRunPastTheirLimitFail() async throws {
        let long: GateTurn = { _, _, _ in GateReply(text: Self.notes(["Draft the battery spec"]), finish: .length) }
        #expect(try await !NotesProbe.run(Self.meeting, turn: long).validJSON)
    }
}
