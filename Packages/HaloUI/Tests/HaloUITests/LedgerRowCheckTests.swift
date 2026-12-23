import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The ledger's check states (add-model-self-test D8, D9).
@Suite struct LedgerRowCheckTests {
    private let since = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func row(_ phase: LedgerRow.Phase, seconds: Double? = nil, cleanup: Bool = false) -> LedgerRow {
        LedgerRow(id: "u", name: "Parakeet Ultra", phase: phase, role: "Dictation", seconds: seconds, cleanup: cleanup)
    }

    @Test("checkFailed never offers Try Again") func checkFailedNeverOffersTryAgain() {
        let failures: [LedgerRow.Phase] = [
            .checkFailed(
                message: "Parakeet Ultra couldn't start on this Mac.", fallbackTitle: nil, fallbackChecking: nil),
            .checkFailed(
                message: "Parakeet Ultra didn't pass its check on this Mac.", fallbackTitle: "Use Apple Speech",
                fallbackChecking: nil),
            .checkFailed(
                message: "Parakeet Ultra couldn't start on this Mac. Checking Parakeet TDT v2 instead.",
                fallbackTitle: "Use Parakeet TDT v2", fallbackChecking: since),
        ]
        for phase in failures {
            #expect(row(phase).control == .checkAgain)
        }
        #expect(row(.failed(message: "Didn't download.")).control == .tryAgain)
        #expect(row(.ready(hallmark: "h")).control == .remove(.ready))
        #expect(row(.checking(since: since)).control == .remove(.pending))
        #expect(row(.checkQueued).control == .remove(.pending))
        #expect(row(.verifying).control == .none)
    }

    @Test("queued row has no timer") func queuedRowHasNoTimer() {
        let queued = row(.checkQueued)
        #expect(queued.checkingSince == nil)
        #expect(queued.statusText == "waiting to check")
        #expect(queued.measured == nil)
        #expect(queued.accessibilityValue == "Waiting to check on this Mac")
    }

    @Test("status text and accessibility values per phase") func statusAndValues() {
        let checking = row(.checking(since: since))
        #expect(checking.statusText == nil)
        #expect(checking.checkingSince == since)
        #expect(checking.accessibilityValue == "Checking on this Mac")

        let ready = row(.ready(hallmark: "on this Mac · SHA-256 315ba01f"), seconds: 0.07)
        #expect(ready.statusText == "ready · 0.07 s")
        #expect(ready.measured == "0.07 s")
        let speechHelp =
            "Checked on this Mac with a built-in sentence; nothing was recorded. 0.07 seconds from end of speech to text."
        #expect(ready.help == speechHelp)
        #expect(ready.accessibilityValue == speechHelp)

        let cleanup = row(.ready(hallmark: "h"), seconds: 0.19, cleanup: true)
        #expect(
            cleanup.help
                == "Checked on this Mac with a built-in sentence; nothing was recorded. 0.19 seconds for the cleanup "
                + "model to answer.")

        let untimed = row(.ready(hallmark: "on this Mac · SHA-256 315ba01f"))
        #expect(untimed.statusText == "ready")
        #expect(untimed.help == nil)
        #expect(untimed.accessibilityValue == "on this Mac · SHA-256 315ba01f")

        let failed = row(
            .checkFailed(
                message: "Parakeet Ultra didn't pass its check on this Mac.", fallbackTitle: "Use Apple Speech",
                fallbackChecking: nil))
        #expect(failed.statusText == nil)
        #expect(failed.accessibilityValue == "Parakeet Ultra didn't pass its check on this Mac.")
        #expect(failed.announcement == "Parakeet Ultra didn't pass its check on this Mac.")
        #expect(failed.fallbackTitle == "Use Apple Speech")
        #expect(failed.checkingSince == nil)
        #expect(failed.isDownloaded)

        let fallbackChecking = row(
            .checkFailed(
                message: "Parakeet Ultra couldn't start on this Mac. Checking Parakeet TDT v2 instead.",
                fallbackTitle: "Use Parakeet TDT v2", fallbackChecking: since))
        #expect(fallbackChecking.fallbackTitle == nil)
        #expect(fallbackChecking.checkingSince == since)
    }

    @Test("the checkbox rule is unchanged by the check states") func checkboxRuleUnchanged() {
        #expect(row(.notDownloaded(totalBytes: 1)).showsCheckbox)
        let others: [LedgerRow.Phase] = [
            .queued(totalBytes: 1), .verifying, .checkQueued, .checking(since: since), .ready(hallmark: "h"),
            .failed(message: "m"), .checkFailed(message: "m", fallbackTitle: nil, fallbackChecking: nil),
        ]
        for phase in others {
            #expect(!row(phase).showsCheckbox)
        }
    }

    @Test("CheckTrack draws no segment under Reduce Motion") func checkTrackReduceMotion() {
        #expect(!CheckTrack.drawsSegment(reduceMotion: true, frozen: false))
        #expect(!CheckTrack.drawsSegment(reduceMotion: true, frozen: true))
        #expect(!CheckTrack.drawsSegment(reduceMotion: false, frozen: true))
        #expect(CheckTrack.drawsSegment(reduceMotion: false, frozen: false))
    }

    @Test("the segment comes in at the left, leaves at the right and starts over") func segmentPath() {
        #expect(CheckTrack.segmentOffset(at: 0) == -0.25)
        #expect(abs(CheckTrack.segmentOffset(at: 0.6) - 0.375) < 1e-9)
        #expect(CheckTrack.segmentOffset(at: 1.2) == -0.25)
        #expect(CheckTrack.segmentOffset(at: 1.1999) > 0.99)
        let samples = stride(from: 0.0, to: 1.2, by: 0.05).map(CheckTrack.segmentOffset(at:))
        let steps = zip(samples, samples.dropFirst()).map { $1 - $0 }
        #expect(steps.allSatisfy { abs($0 - steps[0]) < 1e-9 }, "it never slows down or stops")
    }

    /// Where the segment is drawn, as parts of the track's width: cut at both ends, never beside the track.
    @Test(
        "the segment is cut off at the ends of its track",
        arguments: [
            (-0.25, 0.0, 0.0), (-0.1, 0.0, 0.15), (0.375, 0.375, 0.625), (0.9, 0.9, 1.0), (1.0, 0.0, 0.0),
        ]) @MainActor func segmentStaysOnItsTrack(offset: Double, from: Double, to: Double) throws
    {
        let track = 200.0
        let side = 60.0
        let renderer = ImageRenderer(
            content: CheckTrack.track(offset: offset).frame(width: track).padding(.horizontal, side)
                .environment(\.colorScheme, .light))
        renderer.scale = 1
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        try #require(bitmap.pixelsWide == Int(track + 2 * side))
        // Graphite is dark, the light track is not, and beside the track nothing is drawn.
        var dark: [Int] = []
        for x in 0..<bitmap.pixelsWide {
            let color = try #require(bitmap.colorAt(x: x, y: 1)?.usingColorSpace(.sRGB))
            if x < Int(side) || x >= Int(side + track) { #expect(color.alphaComponent == 0, "x \(x)") }
            if color.alphaComponent > 0.5, color.brightnessComponent < 0.5 { dark.append(x - Int(side)) }
        }
        #expect(dark.count == Int(((to - from) * track).rounded()), "\(dark.first ?? -1) to \(dark.last ?? -1)")
        if let first = dark.first { #expect(first == Int((from * track).rounded())) }
    }

    @Test("the check timeline redraws at 300 ms and then each second") func checkSchedule() {
        let schedule = CheckSchedule(since: since)
        let fresh = Array(schedule.entries(from: since, mode: .normal).prefix(4))
        #expect(fresh == [since, since + 0.3, since + 1, since + 2])
        let late = Array(schedule.entries(from: since + 7.4, mode: .normal).prefix(3))
        #expect(late == [since + 7.4, since + 8, since + 9])
        #expect(!ModelCheckCopy.showsTrack(elapsed: 0.29))
        #expect(ModelCheckCopy.showsTrack(elapsed: 0.3))
        #expect(!ModelCheckCopy.showsTimer(elapsed: 2.9))
        #expect(ModelCheckCopy.showsTimer(elapsed: 3))
        #expect(LedgerRow.duration(7) == "0:07")
    }

    @Test("a trailing measured time is split off for Martian Mono") func splitFigure() {
        let split = ModelCheckCopy.splitFigure(
            "Parakeet Ultra didn't pass its check on this Mac, so dictation uses Parakeet TDT v2 · 0.31 s")
        #expect(split.words == "Parakeet Ultra didn't pass its check on this Mac, so dictation uses Parakeet TDT v2")
        #expect(split.figure == "0.31 s")
        #expect(ModelCheckCopy.splitFigure("Parakeet Ultra couldn't start on this Mac.").figure == nil)
        #expect(ModelCheckCopy.splitFigure("on this Mac · Parakeet Ultra").figure == nil)
    }

    @Test("the figure tail never breaks") func figureTailNeverBreaks() {
        #expect(ModelCheckCopy.figureTail("0.31 s") == "\u{00A0}·\u{00A0}0.31\u{00A0}s")
    }

    @Test("waiting line names Parakeet TDT v2") func waitingLineNamesEngine() {
        #expect(
            WaitReason.loading(engine: "Parakeet TDT v2").line
                == "Parakeet TDT v2 is starting on this Mac. The first start takes up to a minute.")
        #expect(
            WaitReason.engineFailed(engine: "Parakeet TDT v2", failure: .couldNotStart).line
                == "Parakeet TDT v2 couldn't start on this Mac.")
        #expect(
            WaitReason.engineFailed(engine: "Parakeet Ultra", failure: .didNotPass).line
                == "Parakeet Ultra didn't pass its check on this Mac.")
    }

    @Test("try it makes the fallback its primary action when offered") func tryItFallbackPrimary() {
        let failed = WaitReason.engineFailed(engine: "Parakeet Ultra", failure: .didNotPass)
        var state = OnboardingViewState(
            currentStep: .tryIt, numberedSteps: [.microphone, .typing, .tryIt], typingListName: "Accessibility",
            appName: "Halo", tryPhase: .waitingForModel(failed),
            ledger: [
                row(
                    .checkFailed(
                        message: "Parakeet Ultra didn't pass its check on this Mac.",
                        fallbackTitle: "Use Apple Speech", fallbackChecking: nil))
            ])
        #expect(state.tryFallback?.id == "u")
        #expect(state.primaryButton == .useFallback)
        #expect(state.primaryTitle == "Use Apple Speech")
        #expect(state.secondaryButtons == [.skip, .checkAgain])
        #expect(state.paragraph == "Parakeet Ultra didn't pass its check on this Mac.")

        state.ledger = [
            row(.checkFailed(message: "Parakeet Ultra didn't pass.", fallbackTitle: nil, fallbackChecking: nil))
        ]
        #expect(state.tryFallback == nil)
        #expect(state.primaryButton == .checkAgain)
        #expect(state.primaryTitle == "Check Again")
        #expect(state.secondaryButtons == [.skip])
    }

    @Test("try it's failed row keeps its sentence and leaves the buttons to the footer")
    func tryItPlateRowHasNoButtons() {
        let failed = WaitReason.engineFailed(engine: "Parakeet Ultra", failure: .didNotPass)
        let ultra = row(
            .checkFailed(
                message: "Parakeet Ultra didn't pass its check on this Mac.", fallbackTitle: "Use Apple Speech",
                fallbackChecking: nil))
        let cleanup = LedgerRow(
            id: "s", name: "S1-mini",
            phase: .checkFailed(
                message: "S1-mini didn't pass its check.",
                fallbackTitle: nil, fallbackChecking: nil))
        var state = OnboardingViewState(
            currentStep: .tryIt, numberedSteps: [.microphone, .typing, .tryIt], typingListName: "Accessibility",
            appName: "Halo", tryPhase: .waitingForModel(failed), ledger: [ultra, cleanup])
        #expect(state.headline == "The speech model needs another try.")
        #expect(state.plateLedger[0].control == .none)
        #expect(state.plateLedger[0].fallbackTitle == nil)
        #expect(state.plateLedger[0].phase == ultra.phase)
        // Another failed row keeps its own Check Again; the footer still offers both of Ultra's actions.
        #expect(state.plateLedger[1].control == .checkAgain)
        #expect(state.primaryTitle == "Use Apple Speech")
        #expect(state.secondaryButtons == [.skip, .checkAgain])
        state.currentStep = .complete
        #expect(state.plateLedger == state.ledger)
    }

    @Test("the plate takes the smaller mark only when the ledger overflows") func plateCompactsOnlyOnOverflow() {
        #expect(!PlateView.isCompact(available: 0, index: 200, ledger: 0))
        #expect(!PlateView.isCompact(available: 700, index: 200, ledger: 150))
        #expect(PlateView.isCompact(available: 480, index: 200, ledger: 150))
    }

    @Test("the live mark's ribbon keeps the plate's proportion in the smaller mark") func liveRibbonScalesWithTheMark()
    {
        #expect(PlateView.liveRibbonHeight(for: PlateView.fullMark) == HaloBrand.plateMarkRibbonHeight)
        #expect(PlateView.liveRibbonHeight(for: PlateView.compactMark) == 50)
    }

    @Test("the fallback button names Parakeet TDT v2 like every sentence") func fallbackNamesTheEngineOnce() {
        #expect(ModelCheckCopy.useParakeetV2 == "Use Parakeet TDT v2")
        #expect(ModelCheckCopy.unbroken("Parakeet TDT v2") == "Parakeet\u{00A0}TDT\u{00A0}v2")
    }

    @MainActor @Test("try it buttons run check again and the offered fallback") func tryItActions() {
        let log = Log()
        let actions = OnboardingActions(
            tryAgain: { log.append("tryAgain") }, useFallback: { log.append("fallback \($0)") })
        actions.perform(.checkAgain, asPrimary: false)
        actions.perform(.useFallback, asPrimary: true, modelID: "u")
        actions.perform(.useFallback, asPrimary: true)
        #expect(log.entries == ["tryAgain", "fallback u"])
    }
}

@MainActor private final class Log {
    var entries: [String] = []
    func append(_ entry: String) { entries.append(entry) }
}
