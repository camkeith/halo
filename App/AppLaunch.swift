import HaloCore

@MainActor enum AppLaunch {
    enum ShippingStartup {
        case unavailable
        case ready(() -> Void)
    }

    case development(start: () -> Void)
    case distribution(prepare: () -> ShippingStartup)

    static func prepareShipping() -> ShippingStartup {
        // Return a shipping composition only after protected storage, relocation and shared gates are ready.
        .unavailable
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
