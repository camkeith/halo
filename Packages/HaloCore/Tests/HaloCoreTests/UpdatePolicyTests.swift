import Foundation
import Testing

@testable import HaloCore

/// The strict feed settings and the first-contact and Offline gate (add-release-pipeline D6, 4.1, OD7 defaults).
struct UpdatePolicyTests {
    // RFC 8032 test vector 2's public key: a valid shape, never a Halo trust root.
    static let key = "PUAXw+hDiVqStwqnTRt+vJyYLM8uxJaMwM1V8Sr0Zgw="

    static func info(_ overrides: [String: Any?] = [:]) -> [String: Any] {
        var info: [String: Any] = [
            "SUFeedURL": "https://camkeith.github.io/halo/appcast.xml",
            "SUPublicEDKey": key,
            "SURequireSignedFeed": true,
            "SUVerifyUpdateBeforeExtraction": true,
            "SUSignedFeedFailureExpirationInterval": 0,
            "SUAllowsAutomaticUpdates": false,
        ]
        for (name, value) in overrides { info[name] = value }
        return info
    }

    @Test func strictSettingsAreAccepted() throws {
        let settings = try #require(UpdateFeedSettings(info: Self.info()))
        #expect(settings.feedURL.absoluteString == "https://camkeith.github.io/halo/appcast.xml")
        #expect(settings.publicEDKey == Self.key)
    }

    @Test func plainDistributionHasNoUpdater() {
        #expect(UpdateFeedSettings(info: [:]) == nil)
        #expect(UpdateFeedSettings(info: ["CFBundleIdentifier": "io.github.camkeith.halo"]) == nil)
    }

    @Test(arguments: [
        "SUFeedURL", "SUPublicEDKey", "SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction",
        "SUSignedFeedFailureExpirationInterval", "SUAllowsAutomaticUpdates",
    ])
    func everyStrictKeyIsRequired(_ name: String) {
        #expect(UpdateFeedSettings(info: Self.info([name: nil])) == nil)
    }

    /// The shipping lane omits the key and the offline fixture lane sets it false; Sparkle's own prompt never runs.
    @Test func automaticChecksKeyIsAbsentOrFalse() {
        #expect(UpdateFeedSettings(info: Self.info()) != nil)
        #expect(UpdateFeedSettings(info: Self.info(["SUEnableAutomaticChecks": false])) != nil)
    }

    @Test func weakenedValuesAreRefused() {
        let weakened: [[String: Any?]] = [
            ["SURequireSignedFeed": false],
            ["SUVerifyUpdateBeforeExtraction": false],
            ["SUAllowsAutomaticUpdates": true],
            ["SUEnableAutomaticChecks": true],
            ["SUSignedFeedFailureExpirationInterval": 1_728_000],
            // Typed values only: a number where a boolean belongs, or a string, is not accepted.
            ["SURequireSignedFeed": 1],
            ["SURequireSignedFeed": "YES"],
            ["SUSignedFeedFailureExpirationInterval": false],
            ["SUSignedFeedFailureExpirationInterval": 0.0],
            ["SUPublicDSAKey": "legacy"],
            ["SUPublicDSAKeyFile": "dsa_pub.pem"],
        ]
        for overrides in weakened {
            #expect(UpdateFeedSettings(info: Self.info(overrides)) == nil, "\(overrides)")
        }
    }

    @Test(arguments: [
        "", "http://camkeith.github.io/halo/appcast.xml", "https://example.invalid/halo-offline/appcast.xml",
        "https://user:pass@camkeith.github.io/appcast.xml", "https://camkeith.github.io/appcast.xml?x=1",
        "https://camkeith.github.io/appcast.xml#top", "https://camkeith.github.io:8443/appcast.xml",
        "https://localhost/appcast.xml", "https://camkeith.github.io", "https://camkeith.github.io/a b.xml",
    ])
    func unsafeFeedURLsAreRefused(_ url: String) {
        #expect(UpdateFeedSettings(info: Self.info(["SUFeedURL": url])) == nil)
    }

    @Test(arguments: [
        "", "not base64", "AAAA", Data(count: 31).base64EncodedString(), Data(count: 33).base64EncodedString(),
        "PUAXw+hDiVqStwqnTRt+vJyYLM8uxJaMwM1V8Sr0Zgw",
    ])
    func malformedPublicKeysAreRefused(_ key: String) {
        #expect(UpdateFeedSettings(info: Self.info(["SUPublicEDKey": key])) == nil)
    }

    @Test func noRequestBeforeTheFirstAnswer() throws {
        let settings = try #require(UpdateFeedSettings(info: Self.info()))
        let policy = UpdatePolicy(settings: settings, choice: .undecided, isOffline: false)
        #expect(policy.isAvailable)
        #expect(policy.needsFirstContact)
        #expect(!policy.startsUpdater)
        #expect(!policy.allows(.scheduled))
        #expect(!policy.allows(.userInitiated))
        // The menu stays usable: choosing it asks the question first.
        #expect(policy.canCheckNow)
    }

    @Test func automaticChecksAfterContinue() throws {
        let settings = try #require(UpdateFeedSettings(info: Self.info()))
        let policy = UpdatePolicy(settings: settings, choice: .automatic, isOffline: false)
        #expect(!policy.needsFirstContact)
        #expect(policy.startsUpdater)
        #expect(policy.automaticallyChecks)
        #expect(policy.allows(.scheduled))
        #expect(policy.allows(.userInitiated))
    }

    @Test func turnedOffKeepsLabeledManualChecks() throws {
        let settings = try #require(UpdateFeedSettings(info: Self.info()))
        let policy = UpdatePolicy(settings: settings, choice: .manual, isOffline: false)
        #expect(policy.startsUpdater)
        #expect(!policy.automaticallyChecks)
        #expect(!policy.allows(.scheduled))
        #expect(policy.allows(.userInitiated))
    }

    @Test(arguments: UpdateChecksChoice.allCases)
    func offlineRefusesEveryCheckWithoutChangingTheChoice(_ choice: UpdateChecksChoice) throws {
        let settings = try #require(UpdateFeedSettings(info: Self.info()))
        let online = UpdatePolicy(settings: settings, choice: choice, isOffline: false)
        let offline = UpdatePolicy(settings: settings, choice: choice, isOffline: true)
        #expect(!offline.allows(.scheduled))
        #expect(!offline.allows(.userInitiated))
        #expect(!offline.canCheckNow)
        // Offline is a gate, not a preference change: Sparkle's schedule value stays the owner's.
        #expect(offline.automaticallyChecks == online.automaticallyChecks)
        #expect(offline.startsUpdater == online.startsUpdater)
    }

    @Test(arguments: UpdateChecksChoice.allCases)
    func aBuildWithoutSettingsNeverContactsAnything(_ choice: UpdateChecksChoice) {
        let policy = UpdatePolicy(settings: nil, choice: choice, isOffline: false)
        #expect(!policy.isAvailable)
        #expect(!policy.needsFirstContact)
        #expect(!policy.startsUpdater)
        #expect(!policy.canCheckNow)
        #expect(!policy.allows(.scheduled))
        #expect(!policy.allows(.userInitiated))
    }
}
