import Foundation
import HaloModels

/// Composes the model download entry points before launch can resume a saved checklist or queue.
@MainActor struct ModelDownloadProducers {
    let settings: ModelEgressSettings
    let resources: ResourceCoordinator
    let installs: OnboardingInstalls
    let launch: (route: LaunchRoute, resumeInstalls: Bool)

    init(
        settings: ModelEgressSettings, defaults: UserDefaults, progress: OnboardingProgress,
        makeStore: (ModelEgressPolicy) -> ModelStore = { .live(egress: $0) }
    ) {
        self.settings = settings

        let policy = settings.policy
        let resources = ResourceCoordinator(store: makeStore(policy), defaults: defaults)
        self.resources = resources
        installs = OnboardingInstalls(installer: resources, egress: policy, progress: progress)
        launch = LaunchRoute.decide(progress: progress)
    }

    func resumeSavedChecklist(_ ids: [String]) {
        if launch.resumeInstalls { installs.start(ids) }
    }
}
