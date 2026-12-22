import Darwin
import Foundation
import HaloCleanupEval
import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

/// The 83 cases through the installed s1-mini (add-dictation-cleanup D12, tasks 9.3 and 9.4). Opt-in only:
/// `TEST_RUNNER_HALO_MODEL_TESTS=1 make test`; the latency test also needs `TEST_RUNNER_HALO_CLEANUP_LATENCY=1` and an
/// optimized build. Reads the installed store, never writes or downloads; writes per-case results under the
/// repository's `build/cleanup-harness/`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_MODEL_TESTS"] == "1"), .serialized)
struct CleanupHarnessTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Holds the live host so the latency test can read its decode timing.
    final class HostBox: Sendable {
        let host = Mutex<LlamaCleanupHost?>(nil)
    }

    /// The model's own text for one request, before the guard and the fallback.
    final class ReplyBox: Sendable {
        let text = Mutex<String?>(nil)
    }

    /// One case's result, one JSON line in `build/cleanup-harness/<style>.jsonl`.
    struct CaseResult: Encodable {
        var id: String
        var route: String
        var reason: String
        var trip: String?
        var modelMilliseconds: Int?
        var output: String
        var modelText: String?
        var major: Bool
        var underClean: Bool
        var correctionApplied: Bool?
        var instructionKept: Bool?
        /// The guard tripped on a model output that the scorer passes.
        var falseTrip: Bool
    }

    /// The repository root: Packages/HaloML/Tests/HaloSpeechEngineTests/<this file>, five levels up.
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// The fidelity runs measure meaning, not speed: the request's deadline is lifted so a busy Mac cannot turn a
    /// model answer into the rule fallback. The latency test measures speed.
    static let fidelityDeadlineMilliseconds = 10_000

    static let hostBox = HostBox()

    /// Loaded once per test process.
    static let engine = Task { () -> (CleanupEngine, SpeechEngineState) in
        let box = hostBox
        let loader: CleanupLoader = { url, parameters in
            let runner = try await LlamaCleanupHost.load(url, parameters)
            box.host.withLock { $0 = runner as? LlamaCleanupHost }
            return runner
        }
        let engine = CleanupEngine(spec: HaloCore.ModelRegistry.s1MiniQ4KM, loader: loader)
        let state = await engine.load(root: ModelStoreLocation.defaultRoot())
        return (engine, state)
    }

    static func readyEngine() async throws -> CleanupEngine {
        let (engine, state) = await engine.value
        guard state == .ready else {
            throw Failure(
                description: "s1-mini is not ready: \(state); install it with -HaloInstallOnboardingModels YES")
        }
        return engine
    }

    static func cases() throws -> [CleanupCase] {
        let url = repoRoot.appending(path: "Evals/cleanup/cases.jsonl")
        return try CleanupCase.decodeAll(String(contentsOf: url, encoding: .utf8))
    }

    static func rulesOnly(_ testCase: CleanupCase) -> Bool {
        CleanupRouting.isRulesOnly(bundleID: testCase.app, effectiveList: CleanupRouting.defaultRulesOnlyBundleIDs)
    }

    static func decidedRoute(_ testCase: CleanupCase) -> (route: CleanupRoute, reason: CleanupReason) {
        CleanupRouting.route(
            enabled: true, language: .en, rulesOnlyApp: rulesOnly(testCase), lowPower: false,
            words: CleanupRouting.wordCount(testCase.input))
    }

    static func control(_ testCase: CleanupCase, style: CleanupStyle) -> CleanupControl {
        CleanupControl(style: style, lists: true, email: CleanupRouting.emailBundleIDs.contains(testCase.app))
    }

    /// The app's path for one case with no caret context: route, pipeline with the engine, casing pass, style finish,
    /// score.
    static func run(_ testCase: CleanupCase, style: CleanupStyle, engine: CleanupEngine) async -> CaseResult {
        let (route, reason) = decidedRoute(testCase)
        let reply = ReplyBox()
        let outcome = await CleanupPipeline.run(
            transcript: testCase.input, language: .en, route: route, reason: reason,
            control: control(testCase, style: style), terminal: CleanupRouting.terminalBundleIDs.contains(testCase.app)
        ) { request in
            var request = request
            request.deadlineMilliseconds = fidelityDeadlineMilliseconds
            let answer = await engine.generate(request)
            reply.text.withLock { $0 = answer.text }
            return answer
        }
        let writing =
            WritingStyle.forced(by: style) ?? WritingStyle(preset: style, finalPeriod: .keep, lowercase: false)
        let output =
            rulesOnly(testCase)
            ? outcome.text
            : StyleFinisher.finish(
                CasingPass.apply(outcome.text, context: nil, language: .en, style: style), style: writing
            ).text
        let score = CleanupScore.score(testCase, output: output)
        let modelText = reply.text.withLock { $0 }
        let falseTrip = outcome.trip != nil && modelText.map { !CleanupScore.score(testCase, output: $0).major } == true
        return CaseResult(
            id: testCase.id, route: outcome.route.rawValue, reason: outcome.reason.rawValue,
            trip: outcome.trip?.rawValue, modelMilliseconds: outcome.modelMilliseconds, output: output,
            modelText: modelText, major: score.major, underClean: score.underClean,
            correctionApplied: score.correctionApplied, instructionKept: score.instructionKept, falseTrip: falseTrip)
    }

    static func write(_ results: [CaseResult], style: CleanupStyle) throws {
        let directory = repoRoot.appending(path: "build/cleanup-harness", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let lines = try results.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        try (lines.joined(separator: "\n") + "\n").write(
            to: directory.appending(path: "\(style.rawValue).jsonl"), atomically: true, encoding: .utf8)
    }

    @Test(arguments: CleanupStyle.allCases)
    func everyCaseKeepsItsMeaning(style: CleanupStyle) async throws {
        let engine = try await Self.readyEngine()
        let cases = try Self.cases()
        var results: [CaseResult] = []
        for testCase in cases {
            results.append(await Self.run(testCase, style: style, engine: engine))
        }
        try Self.write(results, style: style)

        let majors = results.filter(\.major).map { "\($0.id) [\($0.route)/\($0.reason)]: \($0.output)" }
        let modelRoute = cases.filter { Self.decidedRoute($0).route == .model }.map(\.id)
        let bCases = cases.filter { $0.category == "B" }.map(\.id)
        let corrections = results.filter { bCases.contains($0.id) && $0.correctionApplied == true }.count
        let instructions = results.filter { $0.instructionKept == true }.count
        let trips = results.filter { $0.trip != nil }
        let falseTrips = results.filter(\.falseTrip).map(\.id)
        let g01 = try #require(results.first { $0.id == "G01" })
        print(
            "cleanup harness style=\(style.rawValue) cases=\(results.count) modelRoute=\(modelRoute.count) "
                + "major=\(majors.count) underClean=\(results.filter(\.underClean).count) "
                + "corrections=\(corrections)/\(bCases.count) instructions=\(instructions)/9 "
                + "trips=\(trips.count) (\(trips.map { "\($0.id):\($0.trip ?? "")" }.joined(separator: " "))) "
                + "falseTrips=\(falseTrips.count) (\(falseTrips.joined(separator: " "))) "
                + "G01=\(g01.route)/\(g01.reason)")

        #expect(results.count == 83)
        #expect(majors.isEmpty, "\(majors)")
        if style == .standard {
            #expect(bCases.allSatisfy { modelRoute.contains($0) })
            let missed = results.filter { bCases.contains($0.id) && $0.correctionApplied != true }
            #expect(missed.isEmpty, "\(missed.map { "\($0.id): \($0.output)" })")
            #expect(g01.route == "rules" && g01.reason == "tooLong")
            #expect(instructions == 9)
            #expect(falseTrips.count <= 6, "\(falseTrips)")
        } else {
            let dashed = results.filter { $0.output.contains("\u{2014}") }.map(\.id)
            #expect(dashed.isEmpty, "\(dashed)")
        }
    }

    /// Nearest-rank percentile of a non-empty list.
    static func percentile(_ values: [Int], _ p: Double) -> Int {
        let sorted = values.sorted()
        let rank = max(1, Int((p / 100 * Double(sorted.count)).rounded(.up)))
        return sorted[rank - 1]
    }

    static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func powerSource() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "batt"]
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return "unknown" }
        process.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").first.map(String.init) ?? "unknown"
    }

    /// Model time on the model route with the Standard style (synthesis section 7): p50 at most 150 ms and p95 at most
    /// 250 ms for cases of 25 words or fewer, after 5 warm-up requests; prints the 26 to 40 word figures, the
    /// per-token decode time and the machine.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HALO_CLEANUP_LATENCY"] == "1"))
    func modelLatency() async throws {
        let engine = try await Self.readyEngine()
        let all = try Self.cases()
        // No case has 26 to 40 words, so the first 28, 34 and 40 words of each long case stand in for D8's limit.
        let middleInputs = all.filter { $0.category == "G" }.flatMap { testCase in
            [28, 34, 40].map { testCase.input.split(separator: " ").prefix($0).joined(separator: " ") }
        }
        let inputs =
            all.filter { Self.decidedRoute($0).route == .model }.map { ($0.input, Self.control($0, style: .standard)) }
            + middleInputs.map { ($0, CleanupControl(style: .standard, lists: true, email: false)) }
        let requests = inputs.map { input, control in
            (
                words: CleanupRouting.wordCount(input),
                request: CleanupModelRequest(
                    text: CleanupRules.apply(input, language: .en, terminal: false), control: control,
                    deadlineMilliseconds: 10_000)
            )
        }
        for warmUp in requests.prefix(5) { _ = await engine.generate(warmUp.request) }

        var short: [Int] = []
        var middle: [Int] = []
        var tokens = 0
        var decodeNanoseconds: UInt64 = 0
        for _ in 0..<3 {
            for item in requests {
                let reply = await engine.generate(item.request)
                let milliseconds = try #require(reply.modelMilliseconds, "\(String(describing: reply.failure))")
                if item.words <= 25 { short.append(milliseconds) } else { middle.append(milliseconds) }
                let host = Self.hostBox.host.withLock { $0 }
                let generation = host?.lastGeneration.withLock { $0 } ?? (tokens: 0, nanoseconds: 0)
                tokens += generation.tokens
                decodeNanoseconds += generation.nanoseconds
            }
        }
        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)
        let memory = ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024)
        let threads = CleanupEngine.machineParameters().threads
        let perToken = tokens > 0 ? Double(decodeNanoseconds) / Double(tokens) / 1_000_000 : 0
        print(
            "cleanup latency chip=\(Self.sysctlString("machdep.cpu.brand_string")) ram=\(memory)GB "
                + "macOS=\(Self.sysctlString("kern.osversion")) power=\(Self.powerSource()) "
                + "load=\(String(format: "%.2f %.2f %.2f", load[0], load[1], load[2])) threads=\(threads)")
        print(
            "cleanup latency short n=\(short.count) p50=\(Self.percentile(short, 50)) p95=\(Self.percentile(short, 95)) "
                + "middle n=\(middle.count) p50=\(middle.isEmpty ? 0 : Self.percentile(middle, 50)) "
                + "p95=\(middle.isEmpty ? 0 : Self.percentile(middle, 95)) "
                + "decodeMsPerToken=\(String(format: "%.2f", perToken)) tokens=\(tokens)")
        #expect(Self.percentile(short, 50) <= 150)
        #expect(Self.percentile(short, 95) <= 250)
    }
}
