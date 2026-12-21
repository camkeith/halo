import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Auditor's attacks on the persistent-domain read (head 3399c061c).
@Suite @MainActor struct AlwaysOnSettingsAttackTests {
    private final class Suite {
        let name = "halo.alwaysOn.audit.\(UUID().uuidString)"
        var defaults: UserDefaults { UserDefaults(suiteName: name)! }
        deinit { UserDefaults().removePersistentDomain(forName: name) }
    }

    /// A registered default (the registration domain) never turns it on or records consent.
    @Test func aRegisteredDefaultIsIgnored() {
        let suite = Suite()
        let defaults = suite.defaults
        // The registration domain is process-wide: put it back, and run only alone (HALO_AUDIT_REGISTER=1).
        guard ProcessInfo.processInfo.environment["HALO_AUDIT_REGISTER"] == "1" else { return }
        let registered = defaults.volatileDomain(forName: UserDefaults.registrationDomain)
        defer { defaults.setVolatileDomain(registered, forName: UserDefaults.registrationDomain) }
        defaults.register(defaults: [
            AlwaysOnSettings.Key.isOn: true, AlwaysOnSettings.Key.consentVersion: AlwaysOnConsentText.version,
            AlwaysOnSettings.Key.ranCleanly: false,
        ])
        #expect(defaults.bool(forKey: AlwaysOnSettings.Key.isOn))
        let settings = AlwaysOnSettings(defaults: defaults, domain: suite.name)
        #expect(!settings.isOn)
        #expect(settings.needsConsent)
        #expect(settings.ranCleanly)
    }

    /// Values of the wrong type in the owner's domain read as Off and as no consent.
    @Test func wrongTypesReadAsOffAndNoConsent() {
        let suite = Suite()
        let defaults = suite.defaults
        defaults.set("YES", forKey: AlwaysOnSettings.Key.isOn)
        defaults.set("1", forKey: AlwaysOnSettings.Key.consentVersion)
        let settings = AlwaysOnSettings(defaults: defaults, domain: suite.name)
        #expect(!settings.isOn)
        #expect(settings.needsConsent)
    }

    /// The wrong domain name reads nothing: Off, consent needed.
    @Test func aWrongDomainReadsNothing() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        settings.recordConsent(at: Date())
        settings.markRunning()
        let other = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name + ".other")
        #expect(!other.isOn)
        #expect(other.needsConsent)
        #expect(other.ranCleanly)
        let same = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        #expect(same.isOn && !same.needsConsent && !same.ranCleanly)
    }

    /// The store edition is Off whatever was stored.
    @Test func theStoreEditionRestoresOff() {
        #expect(!AlwaysOnState.isOffered(isAppStore: true))
        #expect(AlwaysOnState.isOffered(isAppStore: false))
        #expect(
            AlwaysOnState.restored(isOn: true, ownerPaused: false, ranCleanly: true, automatic: [], offered: false)
                == .off)
        #expect(
            AlwaysOnState.restored(isOn: true, ownerPaused: false, ranCleanly: false, automatic: [], offered: false)
                == .off)
    }
}
