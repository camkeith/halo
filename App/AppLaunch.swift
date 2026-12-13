import Foundation
import HaloCore
import HaloData

@MainActor enum AppLaunch {
    struct ShippingComposition {
        let privateContainer: () -> URL?
        let modelRoot: () -> URL?
        let openCommittedStore: (URL) async throws -> LocalStore
    }

    static func prepareShipping() async -> AppDelegate? {
        // Live protected storage is unavailable until the shipping topology is approved.
        #if HALO_DISTRIBUTION
            await prepareShipping(composition: nil, resolvePeerPolicy: PeerSigningPolicy.distribution)
        #else
            await prepareShipping(composition: nil, resolvePeerPolicy: { nil })
        #endif
    }

    static func prepareShipping(
        composition: ShippingComposition?, resolvePeerPolicy: () -> PeerSigningPolicy?
    ) async -> AppDelegate? {
        guard let composition,
            resolvePeerPolicy() != nil,
            let privateContainer = composition.privateContainer(),
            composition.modelRoot() != nil,
            let store = try? await composition.openCommittedStore(privateContainer)
        else {
            HaloLog.app.error("distribution startup blocked: protected storage unavailable")
            return nil
        }
        return await AppDelegate.prepareCommittedLibrary(store)
    }
}
