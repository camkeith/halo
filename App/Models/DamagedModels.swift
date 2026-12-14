import HaloCore
import HaloModels
import HaloUI

/// Installed models whose files failed their SHA-256 at launch, and the one notice that offers to repair them
/// (add-model-self-test D17, magic audit T25). Nothing here downloads: only the notice's Repair does.
enum DamagedModels {
    static func isDamaged(_ readiness: ModelReadiness?) -> Bool {
        if case .failed(.integrity)? = readiness { true } else { false }
    }

    /// The damaged models in registry order.
    static func ids(readiness: [ModelSpec.ID: ModelReadiness]) -> [ModelSpec.ID] {
        ModelRegistry.all.map(\.id).filter { isDamaged(readiness[$0]) }
    }

    /// The notice for `ids`, nil when there is none: their names, the bytes Repair would download, and whether
    /// Offline leaves no Repair to offer.
    static func notice(for ids: [ModelSpec.ID], offline: Bool) -> FloatingBarNotice? {
        let specs = ids.compactMap { id in ModelRegistry.all.first { $0.id == id } }
        guard !specs.isEmpty else { return nil }
        return .modelDamaged(
            names: specs.map(\.displayName), bytes: specs.reduce(0) { $0 + $1.totalBytes }, offline: offline)
    }
}
