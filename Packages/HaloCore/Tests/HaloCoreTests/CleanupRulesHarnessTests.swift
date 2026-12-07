import HaloCleanupEval
import HaloCore
import Synchronization
import Testing

/// The 83 cases on the rules route (add-dictation-cleanup D12): the pipeline without the model, then the casing pass
/// without context, as Low Power Mode or a rules-only app would clean them. The research's rules row had 0 major.
@Suite struct CleanupRulesHarnessTests {
    @Test func theRulesRouteMakesNoMajorMeaningChange() async throws {
        let cases = try CleanupCasesTests.load()
        let modelCalls = Mutex(0)
        var majors: [String] = []
        var underClean: [String] = []
        var corrections = 0
        for testCase in cases {
            let rulesOnly = CleanupRouting.isRulesOnly(
                bundleID: testCase.app, effectiveList: CleanupRouting.defaultRulesOnlyBundleIDs)
            let (route, reason) = CleanupRouting.route(
                enabled: true, language: .en, rulesOnlyApp: rulesOnly, lowPower: true,
                words: CleanupRouting.wordCount(testCase.input))
            #expect(route == .rules)
            let control = CleanupControl(
                style: .standard, lists: true, email: CleanupRouting.emailBundleIDs.contains(testCase.app))
            let outcome = await CleanupPipeline.run(
                transcript: testCase.input, language: .en, route: route, reason: reason, control: control,
                terminal: CleanupRouting.terminalBundleIDs.contains(testCase.app)
            ) { _ in
                modelCalls.withLock { $0 += 1 }
                return CleanupModelReply(text: nil, failure: .modelFailed, modelMilliseconds: nil)
            }
            let output = CasingPass.apply(
                outcome.text, context: nil, language: .en, style: .standard,
                mode: rulesOnly ? .spacingOnly : .full)
            let score = CleanupScore.score(testCase, output: output)
            if score.major { majors.append("\(testCase.id): \(output)") }
            if score.underClean { underClean.append(testCase.id) }
            if score.correctionApplied == true { corrections += 1 }
        }
        #expect(modelCalls.withLock { $0 } == 0)
        #expect(majors.isEmpty, "\(majors)")
        let correctionCount = cases.filter(\.isCorrection).count
        print(
            "cleanup rules harness: major=\(majors.count) underClean=\(underClean.count) "
                + "(\(underClean.joined(separator: " "))) corrections=\(corrections)/\(correctionCount)")
    }
}
