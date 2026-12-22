import Testing

@testable import Halo

/// The bundled Privacy Policy against what this build offers (add-always-on D21, task 6.2).
@MainActor @Suite struct AlwaysOnLegalTextTests {
    /// The policy calls Always-on planned until the app offers it, and says what it does from then on. The change that
    /// empties `AlwaysOnOffer.missing` runs `openspec/changes/add-always-on/legal-text.py --apply` with it.
    @Test func thePolicyMovesAlwaysOnOutOfPlannedWhenTheAppOffersIt() throws {
        let policy = try #require(LegalBundle.markdown("privacy"))
        #expect(policy.contains("### Background recording") == !AlwaysOnOffer.isEnabled)
        #expect(policy.contains("**Always-on.** Always-on is off until you turn it on") == AlwaysOnOffer.isEnabled)
    }
}
