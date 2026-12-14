import HaloCore
import HaloUI

/// The one in-app notice for selected models whose check on this Mac failed after onboarding (add-model-self-test
/// D11). During onboarding the ledger shows the failure, so no notice is needed there.
enum FailedChecks {
    /// The selected models, in the user's order, whose latest check failed.
    static func ids(selected: [ModelSpec.ID], checks: [String: ModelCheckPhase]) -> [ModelSpec.ID] {
        selected.filter { checks[$0]?.isFailed == true }
    }

    /// The notice for `ids`, nil when there is none.
    static func notice(for ids: [ModelSpec.ID]) -> FloatingBarNotice? {
        let names = ids.compactMap { id in ModelRegistry.all.first { $0.id == id }?.displayName }
        return names.isEmpty ? nil : .modelCheckFailed(names: names)
    }
}
