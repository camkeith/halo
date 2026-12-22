import Testing

@testable import HaloCore

@Suite struct GraphStateCardPolicyTests {
    /// Switching this on needs the shared non-inferiority result (D14) in the change that does it, not only this edit.
    @Test func cardsAreNeverAddedToContextOnTheirOwn() {
        #expect(!GraphStateCardPolicy.isAutomatic)
        #expect(GraphStateCardPolicy.lineLimit == 6)
    }
}
