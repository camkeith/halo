import HaloCore
import Testing

@testable import Halo

@Suite @MainActor struct DistributionLaunchTests {
    @Test func missingPeerSigningPolicyQuitsBeforeStartup() {
        var quitRequests = 0

        let policy = AppDelegate.requireDistributionPeerSigning(nil) { quitRequests += 1 }

        #expect(policy == nil)
        #expect(quitRequests == 1)
    }

    @Test func validPeerSigningPolicyAllowsStartup() throws {
        let configured = try #require(PeerSigningPolicy(teamIdentifier: "ABCDE12345"))
        var quitRequests = 0

        let policy = AppDelegate.requireDistributionPeerSigning(configured) { quitRequests += 1 }

        #expect(policy != nil)
        #expect(quitRequests == 0)
    }
}
