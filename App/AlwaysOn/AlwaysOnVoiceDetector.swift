import HaloCore
import HaloModels
import HaloUI

/// The voice detector (Silero, `ModelRegistry.sileroVad`) as the consent sheet shows and downloads it (add-always-on
/// D7). It is one of the meeting models, so a Mac that set up meetings already has it.
@MainActor enum AlwaysOnVoiceDetector {
    static func isReady(_ readiness: ModelReadiness?) -> Bool {
        if case .ready? = readiness { true } else { false }
    }

    static func state(_ readiness: ModelReadiness?, offline: Bool) -> AlwaysOnConsentState.Detector {
        switch readiness {
        case .ready: .installed
        case .downloading(let completed, let total):
            .downloading(fraction: total > 0 ? Double(completed) / Double(total) : nil)
        case .verifying: .downloading(fraction: 1)
        case .queued, .paused, .missing, .failed, nil: offline ? .offline : .missing
        }
    }

    /// Installs it, or joins a download that runs, and answers whether it is ready.
    static func download(_ coordinator: ResourceCoordinator) async -> Bool {
        let id = ModelRegistry.sileroVad.id
        await coordinator.install(id)?.value
        return isReady(coordinator.readiness[id])
    }
}
