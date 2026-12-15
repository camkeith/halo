import HaloCore
import HaloModels
import HaloUI

/// Installed models whose files failed their SHA-256 at launch, and the one toast that offers to repair them
/// (add-model-self-test D17, magic audit T25). Nothing here downloads: only the toast's Repair does.
enum DamagedModels {
    static let toastKey = "models.damaged"

    static func isDamaged(_ readiness: ModelReadiness?) -> Bool {
        if case .failed(.integrity)? = readiness { true } else { false }
    }

    /// The damaged models in registry order.
    static func ids(readiness: [ModelSpec.ID: ModelReadiness]) -> [ModelSpec.ID] {
        ModelRegistry.all.map(\.id).filter { isDamaged(readiness[$0]) }
    }

    /// The models the repair toast speaks for, so the download failure notice (M5), which says Halo discarded the
    /// download, stays quiet about them. `atLaunch` is nil until the launch check ends: nothing downloads before that,
    /// so every integrity failure is a damaged install. A model that leaves the failure and fails again after a
    /// download is no longer in `atLaunch` and gets M5.
    static func quietNoticeKeys(
        readiness: [ModelSpec.ID: ModelReadiness], atLaunch: Set<ModelSpec.ID>?
    ) -> Set<String> {
        Set(
            ids(readiness: readiness).filter { atLaunch?.contains($0) ?? true }.map { NoticeCatalog.modelKey($0) })
    }

    /// The toast for `ids`, nil when there is none: their names, the bytes Repair would download and the host it
    /// downloads from, since that leaves the Mac. Offline leaves no Repair to offer. `repair` returns false when
    /// nothing is left to repair.
    @MainActor static func toast(
        for ids: [ModelSpec.ID], offline: Bool, repair: @escaping @MainActor () -> Bool = { true }
    ) -> NoticeCenter.FeatureToast? {
        let specs = ids.compactMap { id in ModelRegistry.all.first { $0.id == id } }
        guard !specs.isEmpty else { return nil }
        var toast = NoticeCenter.FeatureToast(
            key: toastKey,
            title: specs.count == 1 ? "\(specs[0].displayName) is damaged." : "\(specs.count) models are damaged.",
            detail: "Turn off Offline to repair \(specs.count == 1 ? "it" : "them").", tier: .p2, role: .error)
        guard !offline else { return toast }
        let size = ModelDownloadCopy.size(specs.reduce(0) { $0 + $1.totalBytes })
        toast.detail = "Repair: \(size) from huggingface.co"
        toast.primary = .init("Repair", hint: "Downloads the model again from huggingface.co", perform: repair)
        toast.secondary = .init("Not Now") { true }
        return toast
    }
}
