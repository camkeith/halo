import HaloCore
import HaloUI

/// The one in-app toast for selected models whose check on this Mac failed after onboarding (add-model-self-test
/// D11). During onboarding the ledger shows the failure, so no toast is needed there.
enum FailedChecks {
    static let toastKey = "models.check"

    /// The selected models, in the user's order, whose latest check failed.
    static func ids(selected: [ModelSpec.ID], checks: [String: ModelCheckPhase]) -> [ModelSpec.ID] {
        selected.filter { checks[$0]?.isFailed == true }
    }

    /// The toast for `ids`, nil when there is none. Settings opens Settings › Models, where the failure, Check Again
    /// and the way around it are.
    @MainActor static func toast(
        for ids: [ModelSpec.ID], openModels: @escaping @MainActor () -> Void = {}
    ) -> NoticeCenter.FeatureToast? {
        let names = ids.compactMap { id in ModelRegistry.all.first { $0.id == id }?.displayName }
        guard !names.isEmpty else { return nil }
        return NoticeCenter.FeatureToast(
            key: toastKey,
            title: names.count == 1
                ? "\(names[0]) didn't pass its check on this Mac."
                : "\(names.count) models didn't pass their check on this Mac.",
            tier: .p2, role: .error,
            primary: .init("Settings", hint: "Opens Settings, Models") {
                openModels()
                return true
            })
    }
}
