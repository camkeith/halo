import CryptoKit
import Foundation
import HaloPlatform
import Testing

/// The acceptance record and the dictation gate it closes (update-legal-terms OD-15, task 6.1).
@MainActor
struct TermsAssentTests {
    private final class Suite {
        let name = "io.github.camkeith.halo.tests.terms.\(UUID().uuidString)"
        let defaults: UserDefaults

        init() { defaults = UserDefaults(suiteName: name)! }

        deinit { defaults.removePersistentDomain(forName: name) }
    }

    /// SHA-256 of `## Disputes and arbitration` through the next heading, as published with `TermsAssent.currentVersion`.
    /// A change to that section, material or not, fails this test until `currentVersion` is bumped to a later date and
    /// this pin is updated with it (OD-12).
    private static let disputesSHA256 = "3287dda912c952998639e6314490f55488ffbe0575630b61cc0bd4cd0433bc50"

    @Test func missingRecordNeedsAcceptance() {
        let suite = Suite()
        let assent = TermsAssent(defaults: suite.defaults)
        #expect(assent.version == nil)
        #expect(assent.acceptedAt == nil)
        #expect(assent.needsAcceptance)
    }

    @Test func olderVersionNeedsAcceptanceAndARepeatKeepsTheFirstDate() {
        let suite = Suite()
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        suite.defaults.set("2026-01-01", forKey: TermsAssent.versionKey)
        suite.defaults.set(first, forKey: TermsAssent.acceptedAtKey)
        let older = TermsAssent(defaults: suite.defaults)
        #expect(older.needsAcceptance)

        older.record(in: suite.defaults, at: first)
        let accepted = TermsAssent(defaults: suite.defaults)
        #expect(accepted.version == TermsAssent.currentVersion)
        #expect(accepted.acceptedAt == first)
        #expect(accepted.acceptsCurrent)

        accepted.record(in: suite.defaults, at: first.addingTimeInterval(86_400))
        #expect(TermsAssent(defaults: suite.defaults).acceptedAt == first)
    }

    @Test func currentVersionDoesNotNeedAcceptance() {
        let suite = Suite()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        suite.defaults.set(TermsAssent.currentVersion, forKey: TermsAssent.versionKey)
        suite.defaults.set(date, forKey: TermsAssent.acceptedAtKey)
        #expect(!TermsAssent(defaults: suite.defaults).needsAcceptance)
    }

    @Test func disputesSectionMatchesTheAcceptedVersion() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let terms = try String(contentsOf: root.appending(path: "docs/legal/terms.md"), encoding: .utf8)
        let start = try #require(terms.range(of: "## Disputes and arbitration"))
        let end = try #require(terms.range(of: "## Governing law and courts"))
        let section = terms[start.lowerBound..<end.lowerBound]
        let digest = SHA256.hash(data: Data(section.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(digest == Self.disputesSHA256)
        #expect(TermsAssent.currentVersion == "2026-12-13")
    }

    /// The flow a dispute would rely on: with no acceptance, the hotkey listener does not start and a menu start
    /// does not begin a session. After the record is written, the listener starts.
    @Test func dictationCannotStartBeforeAcceptance() {
        let suite = Suite()
        let rig = DictationRig(termsAccepted: { TermsAssent(defaults: suite.defaults).acceptsCurrent })
        #expect(TermsAssent(defaults: suite.defaults).needsAcceptance)

        rig.controller.startListening()
        rig.controller.startFromMenu()
        #expect(rig.source.counts.starts == 0)
        #expect(rig.controller.listener == .off)
        #expect(rig.controller.state == .idle)
        #expect(rig.microphone.starts == 0)

        let acceptedAt = Date(timeIntervalSince1970: 1_700_000_000)
        TermsAssent(defaults: suite.defaults).record(in: suite.defaults, at: acceptedAt)
        rig.controller.startListening()
        #expect(rig.source.counts.starts == 1)
        #expect(rig.controller.listener == .listening)
        #expect(TermsAssent(defaults: suite.defaults).acceptedAt == acceptedAt)
    }
}
