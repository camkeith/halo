import HaloCore
import HaloModels
import HaloUI

/// Where Parakeet Ultra's engine stands in the speech service after its install (design.md D8 "Engine
/// readiness"): loading until `prepare()` reports it ready, failed on `.failed` or after 180 s.
enum EngineReadiness: Equatable {
    case loading, ready, failed
}

extension LedgerRow {
    /// One onboarding model's ledger row (design.md D8). A missing model is queued once the user consented to
    /// the download, else not downloaded. A removed model reads as not downloaded while its files are still
    /// ready; a failed removal keeps the failure sentence. Parakeet Ultra reads "loading" after its install
    /// until its engine is ready; a model without an engine in this change goes straight to its hallmark.
    static func make(
        spec: ModelSpec, readiness: ModelReadiness?, consent: Bool, meter: DownloadMeter?, engine: EngineReadiness,
        checked: Bool = true, withheld: Bool = false
    ) -> LedgerRow {
        if withheld, !isFailed(readiness) {
            return LedgerRow(
                id: spec.id, name: spec.displayName, phase: .notDownloaded(totalBytes: spec.totalBytes))
        }
        let phase: Phase =
            switch readiness ?? .missing {
            case .missing:
                consent && checked
                    ? .queued(totalBytes: spec.totalBytes) : .notDownloaded(totalBytes: spec.totalBytes)
            case .downloading(let completed, let total):
                .downloading(
                    completed: completed, total: total, bytesPerSecond: meter?.bytesPerSecond,
                    secondsLeft: meter?.secondsLeft(totalBytes: total))
            case .verifying:
                .verifying
            case .ready:
                switch (spec.id == ModelRegistry.parakeetUltra.id, engine) {
                case (true, .loading): .checkQueued
                case (true, .failed):
                    .checkFailed(
                        message: WaitReason.engineFailed(engine: spec.displayName, failure: .couldNotStart).line,
                        fallbackTitle: nil, fallbackChecking: nil)
                default: .ready(hallmark: hallmark(for: spec))
                }
            case .failed(let failure):
                .failed(message: failure.sentence)
            }
        return LedgerRow(id: spec.id, name: spec.displayName, phase: phase, role: role(for: spec.id), checked: checked)
    }

    /// The one short job line on a checkbox row.
    static func role(for id: String) -> String {
        switch id {
        case ModelRegistry.parakeetUltra.id: "Dictation"
        case ModelRegistry.s1MiniQ4KM.id: "Cleanup"
        case ModelRegistry.parakeetV2.id: "English fallback"
        default: "Assistant"
        }
    }

    private static func isFailed(_ readiness: ModelReadiness?) -> Bool {
        if case .failed = readiness { return true }
        return false
    }

    /// "on this Mac · SHA-256 315ba01f": the first 8 hex of the largest file's pinned digest, which the store
    /// verified before the model became ready.
    static func hallmark(for spec: ModelSpec) -> String {
        let largest = spec.files.max { $0.size < $1.size }
        return "on this Mac · SHA-256 \(largest?.sha256.prefix(8) ?? "")"
    }

    /// The row on the Complete step: the hallmark when ready, else the state in words (design.md D13).
    var completionRow: CompletionRow {
        switch phase {
        case .ready(let hallmark): CompletionRow(name: name, value: hallmark, kind: .hallmark)
        case .notDownloaded: CompletionRow(name: name, value: "Not downloaded", kind: .status(.info))
        case .queued: CompletionRow(name: name, value: "Queued", kind: .status(.pending))
        case .downloading: CompletionRow(name: name, value: "Downloading", kind: .status(.pending))
        case .verifying: CompletionRow(name: name, value: "Verifying SHA-256", kind: .status(.pending))
        case .checkQueued, .checking: CompletionRow(name: name, value: "Checking", kind: .status(.pending))
        case .failed: CompletionRow(name: name, value: "Didn't download", kind: .status(.problem))
        case .checkFailed: CompletionRow(name: name, value: "Didn't pass", kind: .status(.problem))
        }
    }
}

extension WaitReason {
    /// Why Try it waits for an engine, from Parakeet Ultra's ledger state (design.md D10 "Readiness").
    static func from(ultra readiness: ModelReadiness?, consent: Bool, engine: EngineReadiness) -> WaitReason {
        switch readiness ?? .missing {
        case .missing: consent ? .downloading : .notDownloaded
        case .downloading, .verifying: .downloading
        case .failed: .downloadFailed
        case .ready:
            engine == .failed
                ? .engineFailed(engine: ModelRegistry.parakeetUltra.displayName, failure: .couldNotStart)
                : .loading(engine: ModelRegistry.parakeetUltra.displayName)
        }
    }
}
