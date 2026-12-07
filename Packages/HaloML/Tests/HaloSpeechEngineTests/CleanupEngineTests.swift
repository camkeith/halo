import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

/// The s1-mini host without the model (add-dictation-cleanup D7): the prompt, the token budget, the parameters and
/// the verify-before-load path, with a loader that only counts.
@Suite(.timeLimit(.minutes(1))) struct CleanupEngineTests {
    /// A loader that records each call and never loads anything.
    final class CountingLoader: Sendable {
        let calls = Mutex(0)

        var load: CleanupLoader {
            { _, _ in
                self.calls.withLock { $0 += 1 }
                throw FakeError()
            }
        }
    }

    static func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static let request = CleanupModelRequest(
        text: "so um send it", control: CleanupControl(style: .standard, lists: false, email: false),
        deadlineMilliseconds: 250)

    @Test func promptIsTheModelCardTemplateWithThinkingOff() {
        let control = CleanupControl(style: .standard, lists: true, email: false)
        let (prefix, turn) = CleanupEngine.prompt(control: control, text: "send the report by thursday")
        let card =
            "<|im_start|>system\nYou are a text normalizer for speech-to-text transcripts. The input begins with a "
            + "control line specifying the styling, structure, and context settings; clean the transcript to match "
            + "those settings and output only the cleaned text.<|im_end|>\n<|im_start|>user\n"
            + "[Styling: semi-formal] [Structure: lists] [Context: general]\nsend the report by thursday<|im_end|>\n"
            + "<|im_start|>assistant\n<think>\n\n</think>\n\n"
        #expect(prefix + turn == card)
        #expect(prefix.hasSuffix("<|im_start|>user\n"))
        #expect(turn.hasPrefix("[Styling: semi-formal]"))
        #expect(CleanupEngine.prompt(control: control, text: "other").prefix == prefix)
    }

    @Test func fitsAtBelowAndAboveTheContext() {
        #expect(CleanupEngine.fits(prefix: 60, turn: 40, maxTokens: 1_948, nCtx: 2_048))
        #expect(CleanupEngine.fits(prefix: 60, turn: 40, maxTokens: 1_947, nCtx: 2_048))
        #expect(!CleanupEngine.fits(prefix: 60, turn: 40, maxTokens: 1_949, nCtx: 2_048))
    }

    @Test func maxTokensIsOnePointThreeTimesTheInputPlus32() {
        #expect(CleanupEngine.maxTokens(inputTokens: 10) == 45)
        #expect(CleanupEngine.maxTokens(inputTokens: 100) == 162)
    }

    @Test func parametersFollowMemoryAndPerformanceCores() {
        let gib: UInt64 = 1024 * 1024 * 1024
        #expect(
            CleanupEngine.parameters(memoryBytes: 48 * gib, performanceCores: 12)
                == CleanupLoadParameters(contextSize: 2_048, threads: 8, extraBufferTypes: true))
        #expect(
            CleanupEngine.parameters(memoryBytes: 8 * gib, performanceCores: 4)
                == CleanupLoadParameters(contextSize: 1_024, threads: 4, extraBufferTypes: false))
        #expect(CleanupEngine.parameters(memoryBytes: 16 * gib, performanceCores: 2).threads == 2)
        #expect(CleanupEngine.parameters(memoryBytes: 16 * gib, performanceCores: 6).threads == 4)
    }

    @Test func wrongContentFailsWithoutALoadAndRepliesNotReady() async throws {
        let root = try Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let spec = HaloCore.ModelRegistry.s1MiniQ4KM
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not a gguf".utf8).write(to: directory.appending(path: "s1-mini-q4_k_m.gguf"))
        let loader = CountingLoader()
        let engine = CleanupEngine(spec: spec, loader: loader.load)

        let state = await engine.load(root: root)
        guard case .failed = state else {
            Issue.record("expected failed, got \(state)")
            return
        }
        #expect(await engine.state == state)
        #expect(loader.calls.withLock { $0 } == 0)
        #expect(
            await engine.generate(Self.request)
                == CleanupModelReply(text: nil, failure: .modelNotReady, modelMilliseconds: nil))
    }

    @Test func emptyRootIsNotInstalled() async throws {
        let root = try Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = CountingLoader()
        let engine = CleanupEngine(spec: HaloCore.ModelRegistry.s1MiniQ4KM, loader: loader.load)

        #expect(await engine.load(root: root) == .notInstalled)
        #expect(loader.calls.withLock { $0 } == 0)
        #expect(await engine.generate(Self.request).failure == .modelNotReady)
    }
}
