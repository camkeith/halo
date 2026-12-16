import Foundation
import HaloModels
import Testing

@testable import Halo

/// The rule behind "Model downloaded after launch" (add-dictation-cleanup task 8.1): the app asks the speech service
/// to prepare again only when S1-mini's store readiness changes to ready after the first observation.
@Suite @MainActor struct CleanupModelObserverTests {
    private static let ready = ModelReadiness.ready(URL(fileURLWithPath: "/tmp/s1-mini"))

    /// Feeds `sequence` the way the observer sees it (the first value has no previous one) and counts prepares.
    private func prepares(_ sequence: [ModelReadiness?]) -> Int {
        var wasReady: Bool?
        var count = 0
        for readiness in sequence {
            let isReady = AppDelegate.isReady(readiness)
            if AppDelegate.cleanupModelBecameReady(wasReady: wasReady, isReady: isReady) { count += 1 }
            wasReady = isReady
        }
        return count
    }

    @Test func aDownloadThatFinishesPreparesOnce() {
        let sequence: [ModelReadiness?] = [
            .missing, .downloading(completedBytes: 1, totalBytes: 2), .verifying, Self.ready,
        ]
        #expect(prepares(sequence) == 1)
    }

    @Test func aModelReadyAtLaunchDoesNotPrepareAgain() {
        #expect(prepares([Self.ready]) == 0)
        #expect(prepares([Self.ready, Self.ready]) == 0)
    }

    @Test func aRepairAfterAFailurePreparesOnceMore() {
        #expect(prepares([Self.ready, .failed(.download(description: "offline")), Self.ready]) == 1)
    }

    @Test func noReadinessNeverPrepares() {
        #expect(prepares([nil, .missing]) == 0)
    }
}
