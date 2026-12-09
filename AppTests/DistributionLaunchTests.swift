import Testing

@testable import Halo

@Suite @MainActor struct DistributionLaunchTests {
    @Test(arguments: [false, true]) func shippingStartupRequiresPreparation(authorized: Bool) {
        var events: [String] = []
        let launch = AppLaunch.distribution {
            events.append("prepare")
            guard authorized else { return .unavailable }
            return .ready { events += ["library", "models", "capture", "network"] }
        }

        #expect(launch.run() == authorized)
        #expect(events == (authorized ? ["prepare", "library", "models", "capture", "network"] : ["prepare"]))
    }

    @Test func liveShippingProviderRemainsUnavailable() {
        #expect(!AppLaunch.distribution(prepare: AppLaunch.prepareShipping).run())
    }

    @Test func developmentEntersAppKitStartup() {
        var startupCalls = 0
        let launch = AppLaunch.development { startupCalls += 1 }

        #expect(launch.run())
        #expect(startupCalls == 1)
    }
}
