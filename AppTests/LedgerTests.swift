import Foundation
import HaloCore
import HaloModels
import HaloUI
import Testing

@testable import Halo

/// The ledger mapping (design.md D8): every `ModelReadiness` and every `ModelStoreFailure` to its row, with the
/// D8 sentences, and Try it's waiting reason from the same state (D10).
@Suite @MainActor struct LedgerTests {
    let ultra = ModelRegistry.parakeetUltra
    let s1 = ModelRegistry.s1MiniQ4KM

    private func row(
        _ spec: ModelSpec, _ readiness: ModelReadiness?, consent: Bool = true, engine: EngineReadiness = .ready,
        meter: DownloadMeter? = nil
    ) -> LedgerRow.Phase {
        LedgerRow.make(spec: spec, readiness: readiness, consent: consent, meter: meter, engine: engine).phase
    }

    @Test func missing() {
        #expect(row(ultra, .missing, consent: false) == .notDownloaded(totalBytes: ultra.totalBytes))
        #expect(row(ultra, nil, consent: false) == .notDownloaded(totalBytes: ultra.totalBytes))
        #expect(row(ultra, .missing, consent: true) == .queued(totalBytes: ultra.totalBytes))
        let notDownloaded = LedgerRow.make(spec: s1, readiness: .missing, consent: false, meter: nil, engine: .ready)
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
            meter: meter, engine: .loading)
        #expect(rated.rateText == "38.2 MB/s · 0:01 left")
        #expect(rated.statusText == "38.2 / 76.4 MB")
    }

    @Test func verifyingAndReady() {
        #expect(row(ultra, .verifying) == .verifying)
        let directory = URL(filePath: "/nonexistent")
        #expect(row(ultra, .ready(directory), engine: .loading) == .checkQueued)
        #expect(
            row(ultra, .ready(directory), engine: .failed)
                == .checkFailed(
                    message: "Parakeet Ultra couldn't start on this Mac.", fallbackTitle: nil, fallbackChecking: nil))
        #expect(row(ultra, .ready(directory), engine: .ready) == .ready(hallmark: "on this Mac · SHA-256 315ba01f"))
        // S1-mini has no engine in this change: verified means ready, whatever Ultra's engine does.
        let s1Hallmark = LedgerRow.hallmark(for: s1)
        #expect(row(s1, .ready(directory), engine: .loading) == .ready(hallmark: s1Hallmark))
        let largest = s1.files.max { $0.size < $1.size }!
        #expect(s1Hallmark == "on this Mac · SHA-256 \(largest.sha256.prefix(8))")
    }

    @Test func everyFailureHasItsSentence() {
        let cases: [(ModelStoreFailure, String)] = [
            (
                .insufficientSpace(requiredBytes: 1_200_000_000, availableBytes: 400_000_000),
                "Needs 1.2 GB free. 0.4 GB is free."
            ),
            (.download(description: "offline"), "Couldn't reach huggingface.co."),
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
            ready.completionRow
                == CompletionRow(name: "Parakeet Ultra", value: "on this Mac · SHA-256 315ba01f", kind: .hallmark))
        let engine = LedgerRow(
            id: ultra.id, name: "Parakeet Ultra",
            phase: .checkFailed(message: "m", fallbackTitle: nil, fallbackChecking: nil))
        #expect(
            engine.completionRow == CompletionRow(name: "Parakeet Ultra", value: "Didn't pass", kind: .status(.problem))
        )
        let download = LedgerRow(id: ultra.id, name: "Parakeet Ultra", phase: .failed(message: "m"))
        #expect(download.completionRow.value == "Didn't download")
        let checking = LedgerRow(id: ultra.id, name: "Parakeet Ultra", phase: .checking(since: .now))
        #expect(
            checking.completionRow == CompletionRow(name: "Parakeet Ultra", value: "Checking", kind: .status(.pending)))
        let later = LedgerRow(id: s1.id, name: "S1-mini", phase: .notDownloaded(totalBytes: 1))
        #expect(later.completionRow == CompletionRow(name: "S1-mini", value: "Not downloaded", kind: .status(.info)))
    }

    @Test func waitReasonFollowsTheLedger() {
        let directory = URL(filePath: "/nonexistent")
        #expect(WaitReason.from(ultra: .missing, consent: false, engine: .loading) == .notDownloaded)
        #expect(WaitReason.from(ultra: nil, consent: true, engine: .loading) == .downloading)
        #expect(
            WaitReason.from(ultra: .downloading(completedBytes: 1, totalBytes: 2), consent: true, engine: .loading)
                == .downloading)
        #expect(WaitReason.from(ultra: .verifying, consent: true, engine: .loading) == .downloading)
        #expect(
            WaitReason.from(ultra: .failed(.download(description: "x")), consent: true, engine: .loading)
                == .downloadFailed)
        #expect(
            WaitReason.from(ultra: .ready(directory), consent: true, engine: .loading)
                == .loading(engine: "Parakeet Ultra"))
        #expect(
            WaitReason.from(ultra: .ready(directory), consent: true, engine: .failed)
                == .engineFailed(engine: "Parakeet Ultra", failure: .couldNotStart))
    }
}
