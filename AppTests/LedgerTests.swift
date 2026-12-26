import Foundation
import HaloCore
import HaloModels
import HaloUI
import Testing

@testable import Halo

/// The ledger mapping (design.md D8, add-model-self-test D8): every `ModelReadiness`, every `ModelStoreFailure` and
/// every check state to its row, with the D8 sentences, and Try it's waiting reason from the same state (D10, D9).
@Suite @MainActor struct LedgerTests {
    let ultra = ModelRegistry.parakeetUltra
    let s1 = ModelRegistry.s1MiniQ4KM
    let directory = URL(filePath: "/nonexistent")
    static let passedNoTime = ModelCheckPhase.passed(milliseconds: nil, engine: nil)

    private func row(
        _ spec: ModelSpec, _ readiness: ModelReadiness?, consent: Bool = true,
        check: ModelCheckPhase? = LedgerTests.passedNoTime, route: CheckRoute = .none, meter: DownloadMeter? = nil
    ) -> LedgerRow.Phase {
        LedgerRow.make(spec: spec, readiness: readiness, consent: consent, meter: meter, check: check, route: route)
            .phase
    }

    private func failed(_ message: String, fallback: String? = nil, since: Date? = nil) -> LedgerRow.Phase {
        .checkFailed(message: message, fallbackTitle: fallback, fallbackChecking: since)
    }

    @Test func missing() {
        #expect(row(ultra, .missing, consent: false) == .notDownloaded(totalBytes: ultra.totalBytes))
        #expect(row(ultra, nil, consent: false) == .notDownloaded(totalBytes: ultra.totalBytes))
        #expect(row(ultra, .missing, consent: true) == .queued(totalBytes: ultra.totalBytes))
        let notDownloaded = LedgerRow.make(spec: s1, readiness: .missing, consent: false, meter: nil, check: nil)
        #expect(notDownloaded.statusText == "484.2 MB")
        #expect(notDownloaded.name == "S1-mini")
    }

    @Test func downloadingWithAndWithoutARate() {
        #expect(
            row(ultra, .downloading(completedBytes: 412_300_000, totalBytes: 632_100_000))
                == .downloading(completed: 412_300_000, total: 632_100_000, bytesPerSecond: nil, secondsLeft: nil))
        var meter = DownloadMeter()
        let start = ContinuousClock.now
        meter.record(completedBytes: 0, at: start)
        meter.record(completedBytes: 38_200_000, at: start + .seconds(1))
        let rated = LedgerRow.make(
            spec: ultra, readiness: .downloading(completedBytes: 38_200_000, totalBytes: 76_400_000), consent: true,
            meter: meter, check: nil)
        #expect(rated.rateText == "38.2 MB/s · 0:01 left")
        #expect(rated.statusText == "38.2 / 76.4 MB")
    }

    @Test func verifyingAndReady() {
        #expect(row(ultra, .verifying) == .verifying)
        #expect(row(ultra, .ready(directory), check: nil) == .checkQueued)
        #expect(row(ultra, .ready(directory), check: .queued) == .checkQueued)
        let since = Date(timeIntervalSinceReferenceDate: 100)
        #expect(row(ultra, .ready(directory), check: .checking(since: since)) == .checking(since: since))
        #expect(row(ultra, .ready(directory)) == .ready(hallmark: "on this Mac · SHA-256 315ba01f"))
        let s1Hallmark = LedgerRow.hallmark(for: s1)
        #expect(row(s1, .ready(directory)) == .ready(hallmark: s1Hallmark))
        let largest = s1.files.max { $0.size < $1.size }!
        #expect(s1Hallmark == "on this Mac · SHA-256 \(largest.sha256.prefix(8))")
    }

    /// A passed check shows its time to two decimals; a check without a sample shows none.
    @Test func passedRowsCarryTheMeasuredTime() {
        let ultraRow = LedgerRow.make(
            spec: ultra, readiness: .ready(directory), consent: true, meter: nil,
            check: .passed(milliseconds: 71, engine: .ultra))
        #expect(ultraRow.statusText == "ready · 0.07 s")
        #expect(!ultraRow.cleanup)
        let s1Row = LedgerRow.make(
            spec: s1, readiness: .ready(directory), consent: true, meter: nil,
            check: .passed(milliseconds: 190, engine: nil))
        #expect(s1Row.statusText == "ready · 0.19 s")
        #expect(s1Row.cleanup)
        let untimed = LedgerRow.make(
            spec: ultra, readiness: .ready(directory), consent: true, meter: nil, check: Self.passedNoTime)
        #expect(untimed.statusText == "ready")
        #expect(untimed.measured == nil)
    }

    @Test func queuedHasNoTimer() {
        let queued = LedgerRow.make(
            spec: ultra, readiness: .ready(directory), consent: true, meter: nil, check: .queued)
        #expect(queued.phase == .checkQueued)
        #expect(queued.checkingSince == nil)
        #expect(queued.statusText == "waiting to check")
        #expect(queued.accessibilityValue == "Waiting to check on this Mac")
    }

    /// A failed check is never a failed download: its row offers Check Again and never Try Again.
    @Test func checkFailedNeverShowsTryAgain() {
        for failure in [ModelSelfTestFailure.loadFailed, .loadTimedOut, .transcriptMismatch, .sessionFailed, .noEngine]
        {
            let made = LedgerRow.make(
                spec: ultra, readiness: .ready(directory), consent: true, meter: nil, check: .failed(failure))
            #expect(made.control == .checkAgain)
        }
        #expect(
            row(ultra, .ready(directory), check: .failed(.loadFailed))
                == failed(
                    "Parakeet Ultra couldn't start on this Mac."))
        #expect(
            row(ultra, .ready(directory), check: .failed(.loadTimedOut))
                == failed(
                    "Parakeet Ultra couldn't start on this Mac."))
        for failure in [ModelSelfTestFailure.transcriptMismatch, .sessionFailed, .noEngine] {
            #expect(
                row(ultra, .ready(directory), check: .failed(failure))
                    == failed(
                        "Parakeet Ultra didn't pass its check on this Mac."))
        }
        #expect(
            row(ultra, .ready(directory), check: .failed(.connection))
                == failed(
                    "Halo's speech engine stopped. Check Again restarts it."))
    }

    @Test func checkFailedFallbackPassed() {
        let phase = row(
            ultra, .ready(directory), check: .failed(.transcriptMismatch),
            route: .routed(engine: .parakeetV2, seconds: 0.31))
        #expect(
            phase
                == failed(
                    "Parakeet Ultra didn't pass its check on this Mac, so dictation uses Parakeet\u{00A0}TDT\u{00A0}v2 · 0.31 s"
                ))
        let made = LedgerRow(id: ultra.id, name: "Parakeet Ultra", phase: phase)
        #expect(made.fallbackTitle == nil)
        #expect(
            made.completionRow(routedTo: "Parakeet TDT v2")
                == CompletionRow(name: "Parakeet Ultra", value: "Uses Parakeet TDT v2", kind: .status(.pending)))
    }

    @Test func checkFailedNoFallback() {
        let phase = row(ultra, .ready(directory), check: .failed(.loadFailed), route: .none)
        #expect(phase == failed("Parakeet Ultra couldn't start on this Mac."))
        #expect(LedgerRow(id: ultra.id, name: "Parakeet Ultra", phase: phase).fallbackTitle == nil)
        let both = row(ultra, .ready(directory), check: .failed(.loadFailed), route: .alsoFailed(.parakeetV2))
        #expect(
            both == failed("Parakeet Ultra and Parakeet\u{00A0}TDT\u{00A0}v2 didn't pass their checks on this Mac."))
        let pinned = row(ultra, .ready(directory), check: .failed(.transcriptMismatch), route: .pinned)
        #expect(
            pinned
                == failed(
                    "Parakeet Ultra didn't pass its check on this Mac. Dictation still uses it because it's chosen "
                        + "in Settings."))
    }

    @Test func checkFailedAppleOfferedWhenV2Failed() {
        let phase = row(ultra, .ready(directory), check: .failed(.transcriptMismatch), route: .offer(.appleSpeech))
        #expect(phase == failed("Parakeet Ultra didn't pass its check on this Mac.", fallback: "Use Apple Speech"))
        let v2 = row(ultra, .ready(directory), check: .failed(.loadFailed), route: .offer(.parakeetV2))
        #expect(v2 == failed("Parakeet Ultra couldn't start on this Mac.", fallback: "Use Parakeet TDT v2"))
        let since = Date(timeIntervalSinceReferenceDate: 50)
        let checking = row(
            ultra, .ready(directory), check: .failed(.loadFailed),
            route: .fallbackChecking(engine: .appleSpeech, since: since))
        #expect(
            checking
                == failed(
                    "Parakeet Ultra couldn't start on this Mac. Checking Apple\u{00A0}Speech instead.", since: since))
        #expect(LedgerRow(id: ultra.id, name: "Parakeet Ultra", phase: checking).fallbackTitle == nil)
    }

    @Test func cleanupCheckFailures() {
        #expect(
            row(s1, .ready(directory), check: .failed(.cleanupFailed))
                == failed("S1-mini didn't pass its check. Dictation uses Halo's rules until it does."))
        #expect(
            row(s1, .ready(directory), check: .failed(.loadFailed))
                == failed("S1-mini couldn't start. Dictation uses Halo's rules until it does."))
        #expect(
            row(s1, .ready(directory), check: .failed(.connection))
                == failed("Halo's speech engine stopped. Check Again restarts it."))
    }

    @Test func everyFailureHasItsSentence() {
        let cases: [(ModelStoreFailure, String)] = [
            (
                .insufficientSpace(requiredBytes: 1_200_000_000, availableBytes: 400_000_000),
                "Needs 1.2 GB free. 0.4 GB is free."
            ),
            (.download(description: "timeout"), "Couldn't reach huggingface.co."),
            (.offline, "Halo is Offline. Turn off Offline in Settings > Privacy to download."),
            (
                .integrity(.checksumMismatch(path: "model.bin")),
                "The download didn't match its checksum, so Halo discarded it."
            ),
            (.fileSystem(description: "disk"), "Couldn't save the model."),
        ]
        for (failure, sentence) in cases {
            #expect(row(ultra, .failed(failure)) == .failed(message: sentence))
        }
    }

    @Test func completionRows() {
        let ready = LedgerRow(
            id: ultra.id, name: "Parakeet Ultra", phase: .ready(hallmark: "on this Mac · SHA-256 315ba01f"))
        #expect(
            ready.completionRow()
                == CompletionRow(name: "Parakeet Ultra", value: "on this Mac · SHA-256 315ba01f", kind: .hallmark))
        let timed = LedgerRow(
            id: ultra.id, name: "Parakeet Ultra", phase: .ready(hallmark: "on this Mac · SHA-256 315ba01f"),
            seconds: 0.07)
        // The time stays on the plate's row; with it the hallmark would not fit the step's value column.
        #expect(
            timed.completionRow()
                == CompletionRow(name: "Parakeet Ultra", value: "on this Mac · SHA-256 315ba01f", kind: .hallmark))
        let engine = LedgerRow(
            id: ultra.id, name: "Parakeet Ultra",
            phase: .checkFailed(message: "m", fallbackTitle: nil, fallbackChecking: nil))
        #expect(
            engine.completionRow()
                == CompletionRow(name: "Parakeet Ultra", value: "Didn't pass", kind: .status(.problem)))
        let download = LedgerRow(id: ultra.id, name: "Parakeet Ultra", phase: .failed(message: "m"))
        #expect(download.completionRow().value == "Didn't download")
        let checking = LedgerRow(id: ultra.id, name: "Parakeet Ultra", phase: .checking(since: .now))
        #expect(
            checking.completionRow()
                == CompletionRow(name: "Parakeet Ultra", value: "Checking", kind: .status(.pending)))
        let queued = LedgerRow(id: ultra.id, name: "Parakeet Ultra", phase: .checkQueued)
        #expect(queued.completionRow().value == "Checking")
        let later = LedgerRow(id: s1.id, name: "S1-mini", phase: .notDownloaded(totalBytes: 1))
        #expect(later.completionRow() == CompletionRow(name: "S1-mini", value: "Not downloaded", kind: .status(.info)))
    }

    @Test func waitReasonFollowsTheLedger() {
        func from(_ readiness: ModelReadiness?, consent: Bool = true, check: ModelCheckPhase? = nil) -> WaitReason {
            WaitReason.from(readiness: readiness, consent: consent, engine: "Parakeet Ultra", check: check)
        }
        #expect(from(.missing, consent: false) == .notDownloaded)
        #expect(from(.paused(completedBytes: 1, totalBytes: 2)) == .downloadPaused)
        #expect(from(nil) == .queued)
        #expect(from(.downloading(completedBytes: 1, totalBytes: 2)) == .downloading)
        #expect(from(.verifying) == .verifying)
        #expect(from(.failed(.download(description: "x"))) == .downloadFailed)
        #expect(from(.ready(directory)) == .loading(engine: "Parakeet Ultra"))
        #expect(from(.ready(directory), check: .queued) == .loading(engine: "Parakeet Ultra"))
        #expect(from(.ready(directory), check: .checking(since: .now)) == .loading(engine: "Parakeet Ultra"))
        #expect(
            from(.ready(directory), check: .failed(.loadTimedOut))
                == .engineFailed(engine: "Parakeet Ultra", failure: .couldNotStart))
        #expect(
            from(.ready(directory), check: .failed(.transcriptMismatch))
                == .engineFailed(engine: "Parakeet Ultra", failure: .didNotPass))
        #expect(
            WaitReason.from(engine: "Apple Speech", check: .failed(.noEngine))
                == .engineFailed(engine: "Apple Speech", failure: .didNotPass))
    }
}
