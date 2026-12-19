import Foundation
import HaloCore
import Testing

@Suite struct LLMContractTests {
    private static func roundTrip<T: Codable & Equatable>(_ value: T) throws {
        let decoded = try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
    }

    static let stats = LLMStats(
        modelID: HardwareModelTiers.qwen4B, promptTokens: 12, generatedTokens: 2, loadMilliseconds: 900,
        timeToFirstTokenMilliseconds: 40, prefillTokensPerSecond: 1_800, decodeTokensPerSecond: 119,
        peakBytes: 3_000_000_000, preemptions: 1, guardWaits: 2)

    static let measurement = SpeedMeasurement(
        modelID: HardwareModelTiers.qwen4B, chip: "Apple M4 Max", memoryGB: 48, onCharger: true, lowPower: false,
        loadSeconds: 1.2, loadBytesPerSecond: 2.0e9, prefillTokPerSec: 1_800, decodeTokPerSec: 119,
        spreadPercent: 2.5, peakBytes: 3_100_000_000, date: Date(timeIntervalSinceReferenceDate: 818_000_000.25))

    @Test func roleClassesMatchTheContract() {
        #expect(ModelRole.agent.isInteractive)
        #expect(ModelRole.rewrite.isInteractive)
        #expect(!ModelRole.notes.isInteractive)
        #expect(!ModelRole.embeddings.isInteractive)
        #expect(!ModelRole.cleanup.isInteractive)
    }

    @Test func everyTypeRoundTripsThroughJSON() throws {
        let spec = ModelRegistry.qwen35_4B
        try Self.roundTrip(ModelRole.notes)
        try Self.roundTrip(LLMMessage(role: .system, content: "Be brief."))
        try Self.roundTrip(
            LLMRequest(role: .agent, messages: [LLMMessage(role: .user, content: "Hi")], maxTokens: 16))
        try Self.roundTrip(LLMFinish.length)
        try Self.roundTrip(Self.stats)
        try Self.roundTrip(LLMResult(text: "OK", finish: .stop, stats: Self.stats))
        try Self.roundTrip(ModelSlot.second)
        try Self.roundTrip(LoadInitiator.background)
        try Self.roundTrip(ActivateRequest(spec: spec, slot: .second, initiator: .background, loadNow: true))
        for outcome: SwitchOutcome in [
            .ready(loadMilliseconds: 1_500, beside: true), .selected,
            .queued(neededBytes: 5_000_000_000, freeBytes: 3_000_000_000), .refused(.integrity("model.safetensors")),
        ] {
            try Self.roundTrip(outcome)
        }
        try Self.roundTrip(LLMResidency(modelID: spec.id, slot: .main, state: .loading(fraction: 0.5)))
        try Self.roundTrip(LLMPressure.critical)
        try Self.roundTrip(LLMLastExit.memoryPressure)
        try Self.roundTrip(
            LLMServiceStatus(
                memoryBytes: 48 * HardwareModelTiers.gibibyte, workingSetBytes: 40_201_000_000,
                freeBytes: 20_000_000_000,
                residency: [LLMResidency(modelID: spec.id, slot: .main, state: .resident(bytes: 2_600_000_000))],
                guardHeld: true, pressure: .warning, lastExit: .crash))
        let errors: [LLMServiceError] = [
            .unsupportedRole, .unsupportedArchitecture("gemma9"), .malformedSpec, .quickCheckFailed("leak"),
            .integrity("config.json"), .notEnoughMemory(neededBytes: 2, freeBytes: 1), .loadFailed("code"),
            .cancelled, .needsConversion, .toolsUnsupported,
        ]
        for error in errors {
            try Self.roundTrip(error)
        }
        try Self.roundTrip(QuickCheckResult(passed: false, failure: "<think>", stages: ["B": 4, "B0": 900, "C": 80]))
        try Self.roundTrip(Self.measurement)
        try Self.roundTrip(LLMAck())
        let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
        let phases: [LLMPhase] = [
            .loading(fraction: 0.25), .waitingForMemory, .pausedForDictation, .waitingForTurn, .prefill, .writing,
        ]
        for phase in phases {
            try Self.roundTrip(phase)
            try Self.roundTrip(LLMStreamEvent(requestID: id, sequence: 3, kind: .phase(phase)))
        }
        let text = LLMStreamEvent(requestID: id, sequence: 4, kind: .text("caf\u{E9} [1]"))
        try Self.roundTrip(text)
        #expect(try LLMStreamEvent(jsonData: text.jsonData()) == text)
    }

    /// The streaming seam leaves `LLMRequest` as it was (add-ask D6): the fixture is the base branch's encoding.
    @Test func requestEncodesAsOnTheBaseBranch() throws {
        let request = LLMRequest(
            id: UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!, role: .agent,
            messages: [LLMMessage(role: .system, content: "Be brief."), LLMMessage(role: .user, content: "Hi")],
            maxTokens: 1_024, temperature: 0.5)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let fixture =
            #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","maxTokens":1024,"messages":[{"content":"Be brief.","role":"system"},{"content":"Hi","role":"user"}],"role":"agent","temperature":0.5}"#
        #expect(String(decoding: try encoder.encode(request), as: UTF8.self) == fixture)
    }

    /// A run with tools (add-agent-tools D2): the offered tools, the earlier calls and their results all cross XPC.
    @Test func aRequestAndAResultWithToolsRoundTrip() throws {
        let tool = LLMTool(
            name: "search_library", description: "Searches.",
            parameters: #"{"type":"object","properties":{"words":{"type":"string"}},"required":["words"]}"#)
        let raw = "<tool_call>\n<function=search_library>\n</function>\n</tool_call>"
        var request = LLMRequest(
            role: .agent,
            messages: [
                LLMMessage(role: .user, content: "Find it"), LLMMessage(role: .assistant, content: "", calls: raw),
                LLMMessage(role: .tool, content: "[4] Harbor plan"),
            ], maxTokens: 2_048)
        request.tools = [tool]
        try Self.roundTrip(request)
        #expect(try LLMRequest(jsonData: request.jsonData()).tools?.first?.parameters == tool.parameters)

        let result = LLMResult(
            text: "Let me look.", finish: .stop, stats: Self.stats,
            calls: [LLMToolCall(name: "search_library", arguments: #"{"words":"harbor"}"#)], rawCalls: raw,
            malformedCalls: 1)
        try Self.roundTrip(result)
    }

    @Test func aResultHasNoCallsByDefault() {
        let result = LLMResult(text: "OK", finish: .stop, stats: Self.stats)
        #expect(result.calls.isEmpty && result.rawCalls == nil && result.malformedCalls == 0)
    }

    @Test func repliesCarryAValueOrAServiceError() throws {
        let value = LLMReply<SwitchOutcome>.value(.selected)
        let failure = LLMReply<SwitchOutcome>.failure(.unsupportedRole)
        guard case .value(.selected) = try LLMReply<SwitchOutcome>(jsonData: value.jsonData()) else {
            Issue.record("value did not round-trip")
            return
        }
        guard case .failure(.unsupportedRole) = try LLMReply<SwitchOutcome>(jsonData: failure.jsonData()) else {
            Issue.record("failure did not round-trip")
            return
        }
    }

    @Test func statsHoldNoTextExceptTheModelID() {
        let strings = Mirror(reflecting: Self.stats).children.filter { $0.value is String }.compactMap(\.label)
        #expect(strings == ["modelID"])
    }

    @Test func requestHasNoSchemaField() throws {
        let request = LLMRequest(role: .agent, messages: [], maxTokens: 8)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
        #expect(Set(object?.keys ?? [:].keys) == ["id", "role", "messages", "maxTokens", "temperature"])
        #expect(request.temperature == 0)
    }
}
