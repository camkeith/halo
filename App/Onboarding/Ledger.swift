import Foundation
import HaloCore
import HaloModels
import HaloUI

extension LedgerRow {
    /// One onboarding model's ledger row (design.md D8; the check states are add-model-self-test D8). A missing
    /// model is queued once the user consented to the download, else not downloaded. A removed model reads as not
    /// downloaded while its files are still ready; a failed removal keeps the failure sentence. A verified model
    /// waits for its check on this Mac (`check`), then reads ready with the measured time, or the D8 sentence for
    /// its failure and `route`.
    static func make(
        spec: ModelSpec, readiness: ModelReadiness?, consent: Bool, meter: DownloadMeter?, check: ModelCheckPhase?,
        route: CheckRoute = .none, checked: Bool = true, withheld: Bool = false
    ) -> LedgerRow {
        if withheld, !isFailed(readiness) {
            return LedgerRow(
                id: spec.id, name: spec.displayName, phase: .notDownloaded(totalBytes: spec.totalBytes))
        }
        let cleanup = spec.id == ModelRegistry.s1MiniQ4KM.id
        // A ready row shows it; every other phase ignores it.
        var seconds: Double?
        if case .passed(let milliseconds?, _)? = check { seconds = Double(milliseconds) / 1000 }
        let phase: Phase =
            switch readiness ?? .missing {
            case .missing:
                consent && checked
                    ? .queued(totalBytes: spec.totalBytes) : .notDownloaded(totalBytes: spec.totalBytes)
            case .queued:
                .queued(totalBytes: spec.totalBytes)
            case .paused:
                .notDownloaded(totalBytes: spec.totalBytes)
            case .downloading(let completed, let total):
                .downloading(
                    completed: completed, total: total, bytesPerSecond: meter?.bytesPerSecond,
                    secondsLeft: meter?.secondsLeft(totalBytes: total))
            case .verifying:
                .verifying
            case .ready:
                switch check {
                case nil, .queued?: .checkQueued
                case .checking(let since)?: .checking(since: since)
                case .passed?: .ready(hallmark: hallmark(for: spec))
                case .failed(let failure)?:
                    .checkFailed(
                        message: checkSentence(
                            name: spec.displayName, failure: failure, cleanup: cleanup, route: route),
                        fallbackTitle: route.offerTitle, fallbackChecking: route.fallbackSince)
                }
            case .failed(let failure):
                .failed(message: failure.sentence)
            }
        return LedgerRow(
            id: spec.id, name: spec.displayName, phase: phase, role: role(for: spec.id), checked: checked,
            seconds: seconds, cleanup: cleanup)
    }

    /// The sentence of a failed check (add-model-self-test D8), shared by the ledger and Settings › Models.
    static func checkSentence(name: String, failure: ModelSelfTestFailure, cleanup: Bool, route: CheckRoute) -> String {
        if failure == .connection { return "Halo's speech engine stopped. Check Again restarts it." }
        if cleanup {
            return failure == .cleanupFailed
                ? "\(name) didn't pass its check. Dictation uses Halo's rules until it does."
                : "\(name) couldn't start. Dictation uses Halo's rules until it does."
        }
        let didNotPass = "\(name) didn't pass its check on this Mac"
        let failed =
            switch failure {
            case .loadFailed, .loadTimedOut: "\(name) couldn't start on this Mac"
            default: didNotPass
            }
        switch route {
        case .pinned:
            return "\(didNotPass). Dictation still uses it because it's chosen in Settings."
        case .routed(let engine, let seconds):
            let figure = seconds.map { " · \(ModelCheckCopy.seconds($0))" } ?? ""
            return "\(didNotPass), so dictation uses \(ModelCheckCopy.unbroken(engine.displayName))\(figure)"
        case .fallbackChecking(let engine, _):
            return "\(failed). Checking \(ModelCheckCopy.unbroken(engine.displayName)) instead."
        case .alsoFailed(let engine):
            return "\(name) and \(ModelCheckCopy.unbroken(engine.displayName)) didn't pass their checks on this Mac."
        case .none, .offer:
            return "\(failed)."
        }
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

    /// The hallmark's place, first in every hallmark (DESIGN.md "place first, then facts").
    static let place = "on this Mac"

    /// "on this Mac · SHA-256 315ba01f": the first 8 hex of the largest file's pinned digest, which the store
    /// verified before the model became ready.
    static func hallmark(for spec: ModelSpec) -> String {
        let largest = spec.files.max { $0.size < $1.size }
        return "\(place) · SHA-256 \(largest?.sha256.prefix(8) ?? "")"
    }

    /// The row on the Complete step: the hallmark when ready, else the state in words (design.md D13,
    /// add-model-self-test D8). The measured time stays on the plate's row beside it: with the time, the hallmark is
    /// wider than the step's value column. `routedTo` names the engine dictation uses instead of a failed speech
    /// model.
    func completionRow(routedTo: String? = nil) -> CompletionRow {
        switch phase {
        case .ready(let hallmark):
            return CompletionRow(name: name, value: hallmark, kind: .hallmark)
        case .notDownloaded: return CompletionRow(name: name, value: "Not downloaded", kind: .status(.info))
        case .queued: return CompletionRow(name: name, value: "Queued", kind: .status(.pending))
        case .downloading: return CompletionRow(name: name, value: "Downloading", kind: .status(.pending))
        case .verifying: return CompletionRow(name: name, value: "Verifying SHA-256", kind: .status(.pending))
        case .checkQueued, .checking: return CompletionRow(name: name, value: "Checking", kind: .status(.pending))
        case .failed: return CompletionRow(name: name, value: "Didn't download", kind: .status(.problem))
        case .checkFailed:
            if let routedTo { return CompletionRow(name: name, value: "Uses \(routedTo)", kind: .status(.pending)) }
            return CompletionRow(name: name, value: "Didn't pass", kind: .status(.problem))
        }
    }
}

extension CheckRoute {
    /// The fallback button's title, when the route offers one.
    var offerTitle: String? {
        guard case .offer(let engine) = self else { return nil }
        return engine == .appleSpeech ? ModelCheckCopy.useAppleSpeech : ModelCheckCopy.useParakeetV2
    }

    /// When the fallback's own check began, while it runs.
    var fallbackSince: Date? {
        guard case .fallbackChecking(_, let since) = self else { return nil }
        return since
    }

    /// The engine dictation uses instead, when it routes around the failed model.
    var routedName: String? {
        guard case .routed(let engine, _) = self else { return nil }
        return engine.displayName
    }
}

extension WaitReason {
    /// Why Try it waits for the engine it routes to (design.md D10 "Readiness", add-model-self-test D9), from that
    /// model's ledger state and its check.
    static func from(readiness: ModelReadiness?, consent: Bool, engine: String, check: ModelCheckPhase?) -> WaitReason {
        switch readiness ?? .missing {
        case .paused: .downloadPaused
        case .missing: consent ? .queued : .notDownloaded
        case .queued: .queued
        case .verifying: .verifying
        case .downloading: .downloading
        case .failed: .downloadFailed
        case .ready: from(engine: engine, check: check)
        }
    }

    /// An installed engine's reason: it starts while its check is queued or running, and fails with its check.
    static func from(engine: String, check: ModelCheckPhase?) -> WaitReason {
        guard case .failed(let failure)? = check else { return .loading(engine: engine) }
        switch failure {
        case .loadFailed, .loadTimedOut: return .engineFailed(engine: engine, failure: .couldNotStart)
        default: return .engineFailed(engine: engine, failure: .didNotPass)
        }
    }
}
