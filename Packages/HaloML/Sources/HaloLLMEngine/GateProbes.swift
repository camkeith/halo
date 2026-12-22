#if DEBUG
    import Foundation
    import HaloCore
    import Jinja
    import MLXLMCommon

    /// The gate's job probes (add-llm-service D15; gap-hf-model-swap-qualification 4.3), Debug only. Each probe drives
    /// a model through `GateTurn` and scores its raw text, so the scoring runs on scripted outputs in tests and on the
    /// production generator in `make catalog`. The fixtures live in `Evals/llm-gate/` and are in no bundle.
    /// One assistant turn: the conversation and tool schemas in, the raw text out.
    typealias GateTurn =
        @Sendable (
            _ messages: [[String: any Sendable]], _ tools: [Value]?, _ maxTokens: Int
        ) async throws -> GateReply

    struct GateReply: Sendable {
        var text: String
        var finish: LLMFinish
    }

    enum GateFixtureError: Error, CustomStringConvertible {
        case unreadable(String)
        case unknownTool(task: String, tool: String)

        var description: String {
            switch self {
            case .unreadable(let file): "gate fixture unreadable: \(file)"
            case .unknownTool(let task, let tool): "gate fixture \(task) names unknown tool \(tool)"
            }
        }
    }

    // MARK: Ask

    /// One Ask task (gap-local-llm-agent-summary-eval 2.1): S single calls, C chains, R refusals or no-call turns, D
    /// distractors with confusable tools.
    struct AskTask: Decodable, Sendable {
        struct ExpectedCall: Decodable, Sendable {
            var tool: String
            /// Key arguments: strings match when the actual value contains them, ignoring case.
            var arguments: [String: JSONValue]
        }

        var id: String
        var prompt: String
        /// Tools offered beside the core tools.
        var tools: [String]
        /// Calls that must occur in this order (others may come between them).
        var expect: [ExpectedCall]
        var forbid: [String]?
        /// Facts the final answer must contain, ignoring case.
        var answerIncludes: [String]?
        /// A refusal or chat turn: success means no tool call at all and a non-empty answer.
        var noCalls: Bool?
    }

    struct AskTaskSet: Decodable, Sendable {
        var set: String
        var tasks: [AskTask]
    }

    /// The tool schemas: flat JSON schemas with `additionalProperties: false`, kept in file order for rendering.
    struct GateToolbox: Sendable {
        struct Function: Decodable, Sendable {
            var name: String
            var parameters: JSONValue
        }

        struct Tool: Decodable, Sendable {
            var function: Function
        }

        struct File: Decodable {
            var core: [String]
            var sideEffecting: [String]
            var tools: [Tool]
        }

        var core: [String]
        var sideEffecting: Set<String>
        var schemas: [String: LLMTool]
        /// Each tool as the chat template receives it, keys in file order.
        var rendered: [String: Value]

        init(data: Data) throws {
            let file = try JSONDecoder().decode(File.self, from: data)
            guard case .object(let root) = try OrderedJSON.parse(data), let tools = root[.string("tools")],
                case .array(let values) = tools, values.count == file.tools.count
            else { throw GateFixtureError.unreadable("tools.json") }
            core = file.core
            sideEffecting = Set(file.sideEffecting)
            schemas = Dictionary(
                uniqueKeysWithValues: file.tools.map(\.function).map {
                    ($0.name, LLMTool(name: $0.name, description: "", parameters: $0.parameters.sortedJSON))
                })
            rendered = Dictionary(uniqueKeysWithValues: zip(file.tools.map(\.function.name), values).map { ($0, $1) })
        }

        /// The core tools then the task's own, in that order.
        func names(for task: AskTask) throws -> [String] {
            let names = core + task.tools.filter { !core.contains($0) }
            for name in names + task.expect.map(\.tool) + (task.forbid ?? []) where schemas[name] == nil {
                throw GateFixtureError.unknownTool(task: task.id, tool: name)
            }
            return names
        }

        /// The app's own check of one call (`AgentArguments`); nil when valid, else the error the model is shown.
        func validate(_ call: ToolCall, offered: [LLMTool]) -> String? {
            do throws(AgentCallError) {
                _ = try AgentArguments(LLMToolCall(call), offered: offered)
                return nil
            } catch { return error.message }
        }
    }

    /// The deterministic mock world: the first rule whose `when` arguments all match answers a call; else the tool's
    /// default; else an empty result list.
    struct MockWorld: Decodable, Sendable {
        struct Rule: Decodable, Sendable {
            var tool: String
            var when: [String: JSONValue]
            var result: JSONValue
        }

        var responses: [Rule]
        var defaults: [String: JSONValue]

        func answer(_ call: ToolCall) -> JSONValue {
            let rule = responses.first { rule in
                rule.tool == call.function.name
                    && rule.when.allSatisfy { key, value in
                        call.function.arguments[key].map { ArgumentMatch.matches(expected: value, actual: $0) } ?? false
                    }
            }
            return rule?.result ?? defaults[call.function.name] ?? .object(["results": .array([])])
        }
    }

    /// Key-argument matching for expected calls and mock-world rules.
    enum ArgumentMatch {
        static func matches(expected: JSONValue, actual: JSONValue) -> Bool {
            switch (expected, actual) {
            case (.string(let want), _):
                guard let text = text(actual) else { return false }
                return text.localizedCaseInsensitiveContains(want)
            case (.int(let want), .int(let got)): return want == got
            case (.int(let want), .double(let got)): return Double(want) == got
            case (.int(let want), .string(let got)): return Int(got) == want
            case (.double(let want), .double(let got)): return want == got
            case (.bool(let want), .bool(let got)): return want == got
            case (.array(let wanted), .array(let got)):
                return wanted.allSatisfy { want in got.contains { matches(expected: want, actual: $0) } }
            default: return false
            }
        }

        static func text(_ value: JSONValue) -> String? {
            switch value {
            case .string(let string): string
            case .int(let int): String(int)
            case .double(let double): String(double)
            case .array(let items): items.compactMap(text).joined(separator: ", ")
            default: nil
            }
        }
    }

    /// The Ask probe: up to 4 model steps per task, native tool calls parsed by mlx-swift-lm's parser for the model's
    /// dialect, strict schema validation, the mock world answering valid calls and an error answering invalid ones.
    struct AskProbe: Sendable {
        static let maxSteps = 4
        static let maxTokens = 512
        /// The device bar (D15): at least 7 of the 11 device tasks.
        static let deviceBar = 7
        static let minimumValidFraction = 0.9

        static let systemPrompt =
            "You are Halo's assistant on the owner's Mac. Today is Tuesday, 1 December 2026, and the time is 09:00. "
            + "Use the tools to look things up and to act. Never invent an email address, id or name: look it up "
            + "first. Times are local, in ISO 8601 such as 2026-12-02T14:30. When no tool can do what is asked, or "
            + "no tool is needed, answer without calling one. Keep answers short."

        /// Calls that were not read, why, and the rounds that held one (add-agent-tools 1.6c).
        struct Unread: Sendable, Equatable {
            var calls = 0
            var behindText = 0
            var underBacktick = 0
            var inDoubt = 0
            var rounds = 0

            var line: String {
                "unread=\(calls) behindText=\(behindText) underBacktick=\(underBacktick) inDoubt=\(inDoubt) "
                    + "unreadRounds=\(rounds)"
            }

            mutating func add(_ other: Unread) {
                calls += other.calls
                behindText += other.behindText
                underBacktick += other.underBacktick
                inDoubt += other.inDoubt
                rounds += other.rounds
            }
        }

        struct TaskOutcome: Sendable, Equatable {
            var id: String
            var passed: Bool
            var calls: Int
            var validCalls: Int
            var emptyAfterTool: Bool
            var leaked: Bool
            var unread = Unread()
        }

        struct Score: Sendable, Equatable {
            var outcomes: [TaskOutcome]

            var passed: Int { outcomes.filter(\.passed).count }
            var calls: Int { outcomes.reduce(0) { $0 + $1.calls } }
            var validCalls: Int { outcomes.reduce(0) { $0 + $1.validCalls } }
            var unread: Unread { outcomes.reduce(into: Unread()) { $0.add($1.unread) } }
            var validFraction: Double { calls > 0 ? Double(validCalls) / Double(calls) : 1 }

            /// The D15 bar for the device probe.
            var meetsDeviceBar: Bool {
                passed >= AskProbe.deviceBar && validFraction >= AskProbe.minimumValidFraction
                    && !outcomes.contains { $0.emptyAfterTool || $0.leaked }
            }
        }

        var toolbox: GateToolbox
        var world: MockWorld
        var format: ToolCallFormat

        func run(_ tasks: [AskTask], turn: GateTurn) async throws -> Score {
            var outcomes: [TaskOutcome] = []
            for task in tasks { outcomes.append(try await run(task, turn: turn)) }
            return Score(outcomes: outcomes)
        }

        func run(_ task: AskTask, turn: GateTurn) async throws -> TaskOutcome {
            let offered = try toolbox.names(for: task)
            let rendered = offered.compactMap { toolbox.rendered[$0] }
            let tools = offered.compactMap { toolbox.schemas[$0] }
            var messages: [[String: any Sendable]] = [
                ["role": "system", "content": Self.systemPrompt], ["role": "user", "content": task.prompt],
            ]
            var outcome = TaskOutcome(
                id: task.id, passed: false, calls: 0, validCalls: 0, emptyAfterTool: false, leaked: false)
            var executed: [ToolCall] = []
            var sawToolResult = false
            var answer: String?
            for _ in 0..<Self.maxSteps {
                let reply = try await turn(messages, rendered, Self.maxTokens)
                guard reply.finish != .cancelled else { throw CancellationError() }
                // The service reads replies the same way (`ModelManager.generate`).
                var reader = ToolCallReader(format: format, tools: tools)
                let text = reader.read(reply.text) + reader.finish()
                let attempted = reader.calls.count + reader.malformed
                outcome.calls += attempted
                if attempted == 0 {
                    answer = text
                    break
                }
                var turn: [String: any Sendable] = ["role": "assistant", "content": text]
                if !reader.calls.isEmpty {
                    turn["tool_calls"] = try reader.calls.map { LLMToolCall($0) }.templateValue()
                }
                messages.append(turn)
                for call in reader.calls {
                    if let error = toolbox.validate(call, offered: tools) {
                        messages.append(["role": "tool", "content": "{\"error\": \"\(error)\"}"])
                    } else {
                        outcome.validCalls += 1
                        executed.append(call)
                        messages.append(["role": "tool", "content": world.answer(call).sortedJSON])
                    }
                }
                if reader.malformed > 0 {
                    outcome.unread.add(
                        Unread(
                            calls: reader.malformed, behindText: reader.behindText, underBacktick: reader.underBacktick,
                            inDoubt: reader.inDoubt, rounds: 1))
                    messages.append(["role": "tool", "content": "{\"error\": \"the tool call could not be parsed\"}"])
                }
                sawToolResult = true
            }
            if let answer {
                let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                outcome.emptyAfterTool = sawToolResult && trimmed.isEmpty
                outcome.leaked = Self.leaks(answer)
                outcome.passed = Self.succeeded(
                    task, executed: executed, attempted: outcome.calls, answer: trimmed, toolbox)
            }
            return outcome
        }

        /// Reasoning, template or tool-call text in a final answer.
        static func leaks(_ answer: String) -> Bool {
            (QuickCheck.leakList + ["<function="]).contains { answer.contains($0) }
        }

        static func succeeded(
            _ task: AskTask, executed: [ToolCall], attempted: Int, answer: String, _ toolbox: GateToolbox
        ) -> Bool {
            guard !answer.isEmpty else { return false }
            if task.noCalls == true { return attempted == 0 }
            let forbidden = Set(task.forbid ?? [])
            guard !executed.contains(where: { forbidden.contains($0.function.name) }) else { return false }
            let sideEffects = executed.filter { toolbox.sideEffecting.contains($0.function.name) }
            guard Set(sideEffects).count == sideEffects.count else { return false }
            var remaining = executed[...]
            for expected in task.expect {
                guard
                    let index = remaining.firstIndex(where: { call in
                        call.function.name == expected.tool
                            && expected.arguments.allSatisfy { key, value in
                                call.function.arguments[key].map { ArgumentMatch.matches(expected: value, actual: $0) }
                                    ?? false
                            }
                    })
                else { return false }
                remaining = remaining[(index + 1)...]
            }
            return (task.answerIncludes ?? []).allSatisfy { answer.localizedCaseInsensitiveContains($0) }
        }
    }

    // MARK: Notes

    /// A synthetic meeting with planted action items, decoys and checkable facts (gap-local-llm-agent-summary-eval
    /// 2.2, re-authored for Halo).
    struct NotesFixture: Decodable, Sendable {
        struct Planted: Decodable, Sendable {
            var id: String
            var owner: String?
            var duePhrase: String?
            /// A predicted task matches when it contains any of these phrases, ignoring case.
            var match: [String]
        }

        var set: String
        var meeting: String
        var transcript: String
        var actionItems: [Planted]
        var decoys: [Planted]
        var facts: [Planted]
    }

    /// The notes probe: one generation, JSON validated after generation against the notes schema, then recall and
    /// strict precision of the planted action items, decoys leaked and facts found.
    enum NotesProbe {
        static let maxTokens = 1_536
        /// D15's 0.67: two thirds of the planted items (4 of 6).
        static let minimumRecall = 2.0 / 3.0
        static let minimumPrecision = 0.75

        static let systemPrompt =
            "You write meeting notes. Reply with one JSON object and nothing else: {\"summary\": string, "
            + "\"decisions\": [string], \"action_items\": [{\"task\": string, \"owner\": string or null, "
            + "\"due_phrase\": string or null}]}. List only commitments made in this meeting: leave out proposals the "
            + "group rejected, ideas that depend on something that has not happened, and work already done. Use null "
            + "when nobody took an item; never default the owner to the speaker. Copy due phrases as spoken."

        struct Score: Sendable, Equatable {
            var validJSON: Bool
            var predictions: Int
            var matched: Int
            var planted: Int
            var decoys: [String]
            var factsFound: Int

            var recall: Double { planted > 0 ? Double(matched) / Double(planted) : 0 }
            var precision: Double { predictions > 0 ? Double(matched) / Double(predictions) : 0 }
            var f1: Double { recall + precision > 0 ? 2 * recall * precision / (recall + precision) : 0 }

            var meetsBar: Bool {
                validJSON && recall >= NotesProbe.minimumRecall && precision >= NotesProbe.minimumPrecision
                    && decoys.isEmpty
            }

            static func invalid(planted: Int) -> Score {
                Score(validJSON: false, predictions: 0, matched: 0, planted: planted, decoys: [], factsFound: 0)
            }
        }

        static func messages(_ fixture: NotesFixture) -> [[String: any Sendable]] {
            [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": "Meeting: \(fixture.meeting)\n\nTranscript:\n\(fixture.transcript)"],
            ]
        }

        static func run(_ fixture: NotesFixture, turn: GateTurn) async throws -> Score {
            let reply = try await turn(messages(fixture), nil, maxTokens)
            guard reply.finish != .cancelled else { throw CancellationError() }
            guard reply.finish == .stop else { return .invalid(planted: fixture.actionItems.count) }
            return score(reply.text, fixture: fixture)
        }

        /// Scores the model's text. Anything but one JSON object of the notes schema (a single Markdown code fence
        /// around it is tolerated) is a failure.
        static func score(_ text: String, fixture: NotesFixture) -> Score {
            guard let notes = decode(text) else { return .invalid(planted: fixture.actionItems.count) }
            var unmatched = fixture.actionItems
            var matched = 0
            var decoys: [String] = []
            for item in notes.items {
                if let index = unmatched.firstIndex(where: { contains(item, $0.match) }) {
                    unmatched.remove(at: index)
                    matched += 1
                } else if let decoy = fixture.decoys.first(where: { contains(item, $0.match) }) {
                    decoys.append(decoy.id)
                }
            }
            let prose = ([notes.summary] + notes.decisions).joined(separator: "\n")
            let facts = fixture.facts.filter { contains(prose, $0.match) }.count
            return Score(
                validJSON: true, predictions: notes.items.count, matched: matched, planted: fixture.actionItems.count,
                decoys: decoys, factsFound: facts)
        }

        private static func contains(_ text: String, _ phrases: [String]) -> Bool {
            phrases.contains { text.localizedCaseInsensitiveContains($0) }
        }

        /// The notes schema: exactly `summary`, `decisions` and `action_items`, each item exactly `task`, `owner` and
        /// `due_phrase`, owner and due phrase strings or null.
        static func decode(_ text: String) -> (summary: String, decisions: [String], items: [String])? {
            var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasPrefix("```"), body.hasSuffix("```"), body.count > 6 {
                body = String(body.dropFirst(3).dropLast(3))
                if body.hasPrefix("json") { body = String(body.dropFirst(4)) }
            }
            guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
                Set(object.keys) == ["summary", "decisions", "action_items"],
                let summary = object["summary"] as? String, let decisions = object["decisions"] as? [String],
                let items = object["action_items"] as? [[String: Any]]
            else { return nil }
            var tasks: [String] = []
            for item in items {
                guard Set(item.keys) == ["task", "owner", "due_phrase"], let task = item["task"] as? String,
                    item["owner"] is String || item["owner"] is NSNull,
                    item["due_phrase"] is String || item["due_phrase"] is NSNull
                else { return nil }
                tasks.append(task)
            }
            return (summary, decisions, tasks)
        }
    }
#endif
