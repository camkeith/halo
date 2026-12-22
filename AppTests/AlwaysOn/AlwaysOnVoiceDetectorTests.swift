import Foundation
import HaloModels
import HaloUI
import Testing

@testable import Halo

/// The voice detector's line on the consent sheet, from its model's readiness (add-always-on D7).
@MainActor @Suite struct AlwaysOnVoiceDetectorTests {
    @Test func theSheetFollowsTheModelsReadiness() {
        let ready = ModelReadiness.ready(URL(filePath: "/dev/null"))
        #expect(AlwaysOnVoiceDetector.state(ready, offline: true) == .installed)
        #expect(AlwaysOnVoiceDetector.isReady(ready))
        #expect(
            AlwaysOnVoiceDetector.state(.downloading(completedBytes: 1, totalBytes: 4), offline: false)
                == .downloading(fraction: 0.25))
        #expect(
            AlwaysOnVoiceDetector.state(.downloading(completedBytes: 0, totalBytes: 0), offline: false)
                == .downloading(fraction: nil))
        for missing in [ModelReadiness.missing, .failed(.offline), nil] {
            #expect(!AlwaysOnVoiceDetector.isReady(missing))
            #expect(AlwaysOnVoiceDetector.state(missing, offline: false) == .missing)
            #expect(AlwaysOnVoiceDetector.state(missing, offline: true) == .offline)
        }
    }
}
