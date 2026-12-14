import HaloCore
import HaloUI
import Testing

@testable import Halo

/// A selected model that fails its check after onboarding gets one in-app notice (add-model-self-test D11).
@Suite @MainActor struct FailedChecksTests {
    private static let ultra = ModelRegistry.parakeetUltra.id
    private static let v2 = ModelRegistry.parakeetV2.id
    private static let cleanup = ModelRegistry.s1MiniQ4KM.id

    @Test("only selected models with a failed check, in the user's order") func idsAreSelectedFailures() {
        let checks: [String: ModelCheckPhase] = [
            Self.ultra: .failed(.transcriptMismatch), Self.v2: .failed(.loadFailed),
            Self.cleanup: .passed(milliseconds: 40, engine: nil),
        ]
        #expect(FailedChecks.ids(selected: [Self.ultra, Self.cleanup], checks: checks) == [Self.ultra])
        #expect(FailedChecks.ids(selected: [Self.cleanup], checks: checks).isEmpty)
    }

    @Test("one model is named, several are counted, and Settings is the action") func noticeCopy() throws {
        let one = try #require(FailedChecks.notice(for: [Self.ultra]))
        #expect(one == .modelCheckFailed(names: ["Parakeet Ultra"]))
        #expect(one.message == "Parakeet Ultra didn't pass its check on this Mac.")
        #expect(one.actionTitle == "Settings")
        #expect(one.status == .problem)
        let two = try #require(FailedChecks.notice(for: [Self.ultra, Self.cleanup]))
        #expect(two.message == "2 models didn't pass their check on this Mac.")
        #expect(FailedChecks.notice(for: []) == nil)
    }
}
