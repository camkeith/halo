import Foundation
import Testing

@testable import HaloModels

/// The readiness log line names a space failure without byte counts: the volume's free space is a fact about the Mac
/// that the Privacy Policy says Halo never stores (update-legal-terms, audit round 4, finding 5).
@Suite @MainActor struct ResourceCoordinatorLogTests {
    @Test func spaceFailureLogsNoByteCounts() {
        let state = ModelReadiness.failed(
            .insufficientSpace(requiredBytes: 2_173_741_824, availableBytes: 1_500_000_000))
        let line = ResourceCoordinator.logName(state)
        #expect(line == "failed insufficientSpace")
        #expect(line.rangeOfCharacter(from: .decimalDigits) == nil)
    }
}
