import Foundation
import HaloCore
import HaloModels

/// Composes the model download entry points before launch can resume a saved checklist or queue.
@MainActor struct ModelDownloadProducers {
    // Meeting models use the same coordinator and stay out of the onboarding and Models checklists.
    private static let managedModels = ModelRegistry.all + ModelRegistry.meetings

    let settings: ModelEgressSettings
    let resources: ResourceCoordinator
    let installs: OnboardingInstalls
    let launch: (route: LaunchRoute, resumeInstalls: Bool)
    #if DEBUG
        private let debugInstallPermit: ModelEgressPolicy.Permit
    #endif

    init(
        settings: ModelEgressSettings, defaults: UserDefaults, progress: OnboardingProgress,
        makeStore: (ModelEgressPolicy) -> ModelStore = { .live(egress: $0) }
    ) {
        self.settings = settings

        let policy = settings.policy
        #if DEBUG
            debugInstallPermit = policy.permit()
        #endif
        let resources = ResourceCoordinator(store: makeStore(policy), models: Self.managedModels, defaults: defaults)
        self.resources = resources
        installs = OnboardingInstalls(installer: resources, egress: policy, progress: progress)
        launch = LaunchRoute.decide(progress: progress)
    }

    func resumeSavedChecklist(_ ids: [String]) {
        if launch.resumeInstalls { installs.start(ids) }
    }

    #if DEBUG
        func runDebugInstalls(arguments: [String]) async {
            var requested: [ModelSpec.ID] = []
            if let index = arguments.firstIndex(of: "-HaloInstallOnboardingModels"),
                arguments.indices.contains(index + 1), arguments[index + 1] == "YES"
            {
                requested.append(contentsOf: ModelRegistry.onboarding.map(\.id))
            }
            if let index = arguments.firstIndex(of: "-HaloInstallModel"), arguments.indices.contains(index + 1) {
                let id = arguments[index + 1]
                if (Self.managedModels + ModelRegistry.languageModels).contains(where: { $0.id == id }) {
                    requested.append(id)
                } else {
                    HaloLog.models.notice("install failed: unknown model id \(id, privacy: .public)")
                }
            }
            for id in requested {
                guard (try? settings.policy.check(debugInstallPermit)) != nil else { return }
                await resources.install(id)?.value
            }
        }
    #endif
}
