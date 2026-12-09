import HaloCore
import Testing

@testable import Halo

@Suite @MainActor struct DistributionLaunchTests {
    @Test func distributionDoesNotEnterAppKitStartup() {
        var startupCalls = 0
        let started = AppDelegate.runLaunch(distribution: true) { startupCalls += 1 }

        #expect(!started)
        #expect(startupCalls == 0)
    }

    @Test func developmentEntersAppKitStartup() {
        var startupCalls = 0
        let started = AppDelegate.runLaunch(distribution: false) { startupCalls += 1 }

        #expect(started)
        #expect(startupCalls == 1)
    }

    @Test func missingPeerSigningPolicyQuitsBeforeStartup() {
        var quitRequests = 0

        let policy = AppDelegate.requireDistributionPeerSigning(nil) { quitRequests += 1 }

        #expect(policy == nil)
        #expect(quitRequests == 1)
    }

    @Test func validPeerSigningPolicyPassesIdentityCheck() throws {
        let configured = try #require(PeerSigningPolicy(teamIdentifier: "ABCDE12345"))
        var quitRequests = 0

        let policy = AppDelegate.requireDistributionPeerSigning(configured) { quitRequests += 1 }

        #expect(policy != nil)
        #expect(quitRequests == 0)
    }
}
