import HaloCore
import HaloModels
import HaloPlatform
import HaloUI

/// Whether the status item leads with "Halo Needs Attention" once onboarding is complete (design.md D11): the
/// Microphone is not granted (skipped or not), typing is not granted and its step was not skipped, Fn listening
/// is off where the flow needs it and its step was not skipped, the key listener failed to start although its
/// permission reads granted (add-dictation D13) and the hotkey step was not skipped, a selected model failed its
/// check on this Mac (`failedChecks`, add-model-self-test D11), or an onboarding model failed or is missing after
/// download consent. The app passes `DownloadChoice.attentionOrder`: the checked first-run models not removed.
func needsAttention(
    report: HealthReport, readiness: [ModelSpec.ID: ModelReadiness], skipped: Set<OnboardingStep>,
    downloadConsent: Bool, selectedModelIDs: [String] = ModelRegistry.onboarding.map(\.id),
    listener: ListenerState = .off, failedChecks: Set<ModelSpec.ID> = []
) -> Bool {
    if report.microphone != .granted { return true }
    // In the store edition pasting is optional, and Input Monitoring is always its own step.
    if !HaloEdition.isAppStore && report.scope == .notGranted && !skipped.contains(.typing) { return true }
    // The hotkey step is in the flow on 27.3, and before 27.3 only when typing is not fully granted (D4).
    let hotkeyNeeded = HaloEdition.isAppStore || report.regime == .protectionOverride || report.scope != .full
    if hotkeyNeeded && !report.hotkeyReady && !skipped.contains(.hotkey) { return true }
    // macOS refused the tap while the permission reads granted: the dictation key does nothing (QA DIAG-8).
    if report.hotkeyReady && listener == .failed && !skipped.contains(.hotkey) { return true }
    if selectedModelIDs.contains(where: failedChecks.contains) { return true }
    guard downloadConsent else { return false }
    return selectedModelIDs.contains { id in
        switch readiness[id] ?? .missing {
        case .missing, .paused, .failed: true
        case .queued, .downloading, .verifying, .ready: false
        }
    }
}
