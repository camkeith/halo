import Foundation
import HaloCore
import HaloData

@MainActor enum AppLaunch {
    struct ShippingComposition {
        let privateContainer: () -> URL?
        let modelRoot: () -> URL?
        let openCommittedStore: (URL) async throws -> LocalStore
        let start: (ShippingStartup) async -> Void
    }

    struct ShippingStartup {
        let store: LocalStore
        let modelRoot: URL
        let peerPolicy: PeerSigningPolicy
    }

    static func runShipping() async -> Bool {
        // Live protected storage is unavailable until the shipping topology is approved.
        #if HALO_DISTRIBUTION
            await runShipping(composition: nil, resolvePeerPolicy: PeerSigningPolicy.distribution)
        #else
            await runShipping(composition: nil, resolvePeerPolicy: { nil })
        #endif
    }

    static func runShipping(
        composition: ShippingComposition?, resolvePeerPolicy: () -> PeerSigningPolicy?
    ) async -> Bool {
        guard let composition,
            let peerPolicy = resolvePeerPolicy(),
            let privateContainer = composition.privateContainer(),
            let modelRoot = composition.modelRoot(),
            let store = try? await composition.openCommittedStore(privateContainer)
        else {
            HaloLog.app.error("distribution startup blocked: protected storage unavailable")
            return false
        }
        await composition.start(ShippingStartup(store: store, modelRoot: modelRoot, peerPolicy: peerPolicy))
        return true
    }
}
