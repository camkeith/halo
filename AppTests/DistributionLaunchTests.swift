import Foundation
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

@Suite @MainActor struct ShippingLocationTests {
    enum Denial: CaseIterable {
        case privateContainer, modelContainer, keychainLocked
    }

    enum KeychainFailure: Error {
        case locked
    }

    private let libraryRoot = URL(filePath: "/fixture/private/HaloData.noindex", directoryHint: .isDirectory)
    private let modelRoot = URL(filePath: "/fixture/model-group/Models", directoryHint: .isDirectory)

    @Test(arguments: Denial.allCases) func deniesStartupBeforeComposition(_ denial: Denial) {
        var lookups: [Denial] = []
        let launch = AppLaunch.distribution {
            AppLaunch.prepareShipping(
                access: .init(
                    libraryRoot: {
                        lookups.append(.privateContainer)
                        return denial == .privateContainer ? nil : libraryRoot
                    },
                    modelRoot: {
                        lookups.append(.modelContainer)
                        return denial == .modelContainer ? nil : modelRoot
                    },
                    checkLibraryKeyAccess: {
                        lookups.append(.keychainLocked)
                        throw KeychainFailure.locked
                    }
                )
            ) { _ in
                Issue.record("Denied protected access must not construct interim roots or writers")
                return .ready { Issue.record("Denied protected access must not start writers") }
            }
        }

        #expect(!launch.run())
        switch denial {
        case .privateContainer: #expect(lookups == [.privateContainer])
        case .modelContainer: #expect(lookups == [.privateContainer, .modelContainer])
        case .keychainLocked: #expect(lookups == [.privateContainer, .modelContainer, .keychainLocked])
        }
    }

    @Test func passesOnlyTheResolvedRootsAfterKeyAccessSucceeds() {
        var keyAccessChecked = false
        var didStart = false
        let launch = AppLaunch.distribution {
            AppLaunch.prepareShipping(
                access: .init(
                    libraryRoot: { libraryRoot },
                    modelRoot: { modelRoot },
                    checkLibraryKeyAccess: { keyAccessChecked = true }
                )
            ) { storage in
                #expect(keyAccessChecked)
                #expect(storage.libraryRoot == libraryRoot)
                #expect(storage.modelRoot == modelRoot)
                return .ready { didStart = true }
            }
        }

        #expect(launch.run())
        #expect(didStart)
    }
}
