import Foundation
import HaloCore
import Observation

/// Which pinned models the checklist will download. The tier supplies the first selection. A change is stored
/// so a cleared model stays cleared on the next launch.
@MainActor @Observable final class DownloadChoice {
    /// The models first run offers: every pinned model except the word boosting model, which the Dictionary pane
    /// and Settings › Models offer once there is a dictionary (add-personalization D6), and the search model, which
    /// only Settings › Models offers (add-context-retrieval D8).
    static let firstRunModels = ModelRegistry.all.filter { spec in
        !(ModelRegistry.personalization + ModelRegistry.retrieval).contains { $0.id == spec.id }
    }

    private let progress: OnboardingProgress
    private(set) var checked: Set<String>
    /// The tier default, used to decide when "Recommended for this Mac." still applies.
    let recommended: Set<String>
    let memoryKnown: Bool

    init(progress: OnboardingProgress, memoryBytes: UInt64?) {
        self.progress = progress
        let defaults = HardwareModelTiers.defaultSelection(
            memoryBytes: memoryBytes, downloadableIDs: Self.firstRunModels.map(\.id))
        recommended = Set(defaults)
        memoryKnown = memoryBytes != nil
        // Settings › Models checks any pinned model, word boosting included, so a saved check of any of them stays.
        let resolved =
            progress.downloadSelection.map { saved in
                HardwareModelTiers.resolvedSelection(
                    memoryBytes: memoryBytes, downloadableIDs: ModelRegistry.all.map(\.id), saved: saved)
            } ?? defaults
        checked = Set(resolved)
    }

    func contains(_ id: String) -> Bool { checked.contains(id) }

    func toggle(_ id: String) {
        // Freeze the selection from older builds before a new check can expand their saved consent.
        if progress.downloadConsent, progress.consentedModelIDs == nil {
            progress.consentedModelIDs = firstRunOrder
        }
        if checked.contains(id) {
            checked.remove(id)
        } else {
            checked.insert(id)
        }
        progress.downloadSelection = ModelRegistry.all.map(\.id).filter { checked.contains($0) }
    }

    /// Checked ids in registry order, which is the one-at-a-time install order.
    var installOrder: [String] {
        ModelRegistry.all.map(\.id).filter { checked.contains($0) }
    }

    /// The checked first-run models: what a launch resumes with saved consent and what onboarding's ledger
    /// downloads. A model only Settings offers, such as word boosting, downloads when Settings' Download is
    /// pressed, never on its own at launch or from the ledger, which does not show it.
    var firstRunOrder: [String] {
        let firstRun = Set(Self.firstRunModels.map(\.id))
        return installOrder.filter { firstRun.contains($0) }
    }

    /// A missing model needs attention only if a launch would resume it.
    var attentionOrder: [String] {
        let removed = progress.removedModels
        let requested = progress.consentedModelIDs
        return firstRunOrder.filter { !removed.contains($0) && requested?.contains($0) != false }
    }
}
