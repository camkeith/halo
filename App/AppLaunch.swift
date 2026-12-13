import Foundation
import HaloCore

@MainActor enum AppLaunch {
    enum ShippingStartup {
        case unavailable
        case ready(() -> Void)
    }

    struct ShippingStorageAccess {
        let libraryRoot: () -> URL?
        let modelRoot: () -> URL?
        // Read-only, non-interactive capability check. Denial (including lock) must throw.
        let checkLibraryKeyAccess: () throws -> Void
    }

    struct ShippingRoots {
        let libraryRoot: URL
        let modelRoot: URL
    }

    case development(start: () -> Void)
    case distribution(prepare: () -> ShippingStartup)

    static func prepareShipping() -> ShippingStartup {
        // No live capability provider until OD6. Storage access alone does not permit startup.
        prepareShipping(access: nil) { _ in .unavailable }
    }

    static func prepareShipping(
        access: ShippingStorageAccess?,
        compose: (ShippingRoots) -> ShippingStartup
    ) -> ShippingStartup {
        guard let access, let libraryRoot = access.libraryRoot(), let modelRoot = access.modelRoot() else {
            return .unavailable
        }
        do {
            try access.checkLibraryKeyAccess()
        } catch {
            return .unavailable
        }
        // The composition must still gate relocation, assent, recovery and shared Offline.
        return compose(ShippingRoots(libraryRoot: libraryRoot, modelRoot: modelRoot))
    }

    func run() -> Bool {
        switch self {
        case .development(let start):
            start()
        case .distribution(let prepare):
            guard case .ready(let start) = prepare() else {
                HaloLog.app.error("distribution startup blocked: protected storage unavailable")
                return false
            }
            start()
        }
        return true
    }
}
