import Foundation
import HaloCore
import Observation

/// Which pinned models the checklist will download. The tier supplies the first selection. A change is stored
/// so a cleared model stays cleared on the next launch.
@MainActor @Observable final class DownloadChoice {
    /// The models first run offers: every pinned model except the word boosting model, which the Dictionary pane
    /// and Settings › Models offer once there is a dictionary (add-personalization D6).
    static let firstRunModels = ModelRegistry.all.filter { spec in
        !ModelRegistry.personalization.contains { $0.id == spec.id }
    }

    private let progress: OnboardingProgress
    private(set) var checked: Set<String>
    /// The tier default, used to decide when "Recommended for this Mac." still applies.
    let recommended: Set<String>
    let memoryKnown: Bool

    init(progress: OnboardingProgress, memoryBytes: UInt64?) {
        self.progress = progress
        let downloadable = Self.firstRunModels.map(\.id)
        let defaults = HardwareModelTiers.defaultSelection(memoryBytes: memoryBytes, downloadableIDs: downloadable)
        recommended = Set(defaults)
        memoryKnown = memoryBytes != nil
        let resolved = HardwareModelTiers.resolvedSelection(
            memoryBytes: memoryBytes, downloadableIDs: downloadable, saved: progress.downloadSelection)
        checked = Set(resolved)
    }

    func contains(_ id: String) -> Bool { checked.contains(id) }

    func toggle(_ id: String) {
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
}
