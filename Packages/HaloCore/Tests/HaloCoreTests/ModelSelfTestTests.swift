import Foundation
import Testing

@testable import HaloCore

/// The self-test's fixed sample, transcript check, stamp and stored record (add-model-self-test D2, D6).
@Suite struct ModelSelfTestTests {
    private static let sentence = ModelSelfTestSample.sentence

    @Test("the sample sentence has eleven words") func sampleHasElevenWords() {
        #expect(ModelSelfTestCheck.words(Self.sentence).count == 11)
        #expect(!ModelSelfTestSample.cleanupInput.isEmpty)
    }

    /// Found by the real s1-mini run (task 10.2): every word the rules keep must be one a faithful cleanup keeps.
    @Test("the guard accepts a faithful cleanup of the cleanup input") func cleanupInputPassesGuard() {
        let faithful = "This is a quick check that cleanup works on this computer."
        #expect(CleanupGuard.check(input: ModelSelfTestSample.cleanupInput, output: faithful) == nil)
    }

    @Test("the exact sentence passes") func exactSentencePasses() {
        #expect(ModelSelfTestCheck.transcriptPasses(Self.sentence))
    }

    @Test("case and punctuation changes pass") func caseAndPunctuationPass() {
        #expect(
            ModelSelfTestCheck.transcriptPasses(
                "THIS short sentence, checks that speech-recognition works on this computer!"))
        #expect(
            ModelSelfTestCheck.transcriptPasses(
                "this short sentence checks that speech recognition works on this computer"))
        #expect(
            ModelSelfTestCheck.transcriptPasses(
                "This short sentence checks that speech recognition works on this computer. "))
    }

    @Test("two wrong words pass") func twoWrongWordsPass() {
        #expect(
            ModelSelfTestCheck.transcriptPasses(
                "This sport sentence checks that speech recognition works on his computer."))
    }

    @Test("four wrong words fail") func fourWrongWordsFail() {
        #expect(
            !ModelSelfTestCheck.transcriptPasses(
                "Miss sport cadence checks that speech recognition works on his computer."))
    }

    @Test("an empty transcript fails") func emptyFails() {
        #expect(!ModelSelfTestCheck.transcriptPasses(""))
        #expect(!ModelSelfTestCheck.transcriptPasses("   "))
    }

    @Test("an unrelated or repeated transcript fails") func unrelatedFails() {
        #expect(!ModelSelfTestCheck.transcriptPasses("The quick brown fox jumps over the lazy dog near the river."))
        #expect(!ModelSelfTestCheck.transcriptPasses("this this this this this this this this this this this"))
    }

    @Test("stamps differ on each field") func stampInequality() {
        let stamp = ModelSelfTestStamp(osBuild: "25B78", appBuild: "1", revision: "abc")
        #expect(stamp == ModelSelfTestStamp(osBuild: "25B78", appBuild: "1", revision: "abc"))
        #expect(stamp != ModelSelfTestStamp(osBuild: "25C56", appBuild: "1", revision: "abc"))
        #expect(stamp != ModelSelfTestStamp(osBuild: "25B78", appBuild: "2", revision: "abc"))
        #expect(stamp != ModelSelfTestStamp(osBuild: "25B78", appBuild: "1", revision: "def"))
    }

    @Test("records round trip through JSON") func recordRoundTrip() throws {
        let stamp = ModelSelfTestStamp(osBuild: "25B78", appBuild: "1", revision: "abc")
        let records = [
            ModelSelfTestRecord(
                modelID: "parakeet-ultra", stamp: stamp, outcome: .passed(milliseconds: 71, engine: .ultra)),
            ModelSelfTestRecord(modelID: "s1-mini", stamp: stamp, outcome: .passed(milliseconds: 180, engine: nil)),
            ModelSelfTestRecord(
                modelID: "parakeet-ultra", stamp: stamp, outcome: .passed(milliseconds: nil, engine: .ultra)),
            ModelSelfTestRecord(modelID: "parakeet-v2", stamp: stamp, outcome: .failed(.transcriptMismatch)),
        ]
        for record in records {
            let decoded = try JSONDecoder().decode(ModelSelfTestRecord.self, from: JSONEncoder().encode(record))
            #expect(decoded == record)
        }
        for failure in ModelSelfTestFailure.allCases {
            let record = ModelSelfTestRecord(modelID: "m", stamp: stamp, outcome: .failed(failure))
            #expect(try JSONDecoder().decode(ModelSelfTestRecord.self, from: JSONEncoder().encode(record)) == record)
        }
    }

    @Test("failure codes are the logged strings") func failureCodes() {
        #expect(
            ModelSelfTestFailure.allCases.map(\.rawValue) == [
                "loadFailed", "loadTimedOut", "noEngine", "transcriptMismatch", "sessionFailed", "cleanupFailed",
                "connection",
            ])
    }
}
