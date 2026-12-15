import Foundation

/// The strict updater settings a Distribution build carries (add-release-pipeline D6). A build without every
/// key at its exact typed value has no updater: the plain Distribution lane ships no feed, so nothing can contact
/// GitHub until a release lane injects the owner's feed URL and public key.
public struct UpdateFeedSettings: Sendable, Equatable {
    public let feedURL: URL
    public let publicEDKey: String

    /// Keys whose presence alone would change Sparkle's trust or prompt behavior.
    static let forbiddenKeys = ["SUPublicDSAKey", "SUPublicDSAKeyFile"]

    /// Reads the built Info dictionary. Every check fails closed and returns nil.
    public init?(info: [String: Any]) {
        guard Self.isBool(info["SURequireSignedFeed"], true),
            Self.isBool(info["SUVerifyUpdateBeforeExtraction"], true),
            Self.isBool(info["SUAllowsAutomaticUpdates"], false),
            // Absent (the shipping lane) or false (the offline fixture lane): Halo asks the first-contact question
            // itself and sets Sparkle's preference before startup, so Sparkle never prompts. True is refused.
            info["SUEnableAutomaticChecks"] == nil || Self.isBool(info["SUEnableAutomaticChecks"], false),
            Self.isInteger(info["SUSignedFeedFailureExpirationInterval"], 0),
            Self.forbiddenKeys.allSatisfy({ info[$0] == nil }),
            let feed = info["SUFeedURL"] as? String, let url = Self.feedURL(feed),
            let key = info["SUPublicEDKey"] as? String, Self.isEd25519PublicKey(key)
        else { return nil }
        feedURL = url
        publicEDKey = key
    }

    /// HTTPS with a real host, no credentials, query or fragment, and not a reserved `.invalid` placeholder.
    static func feedURL(_ string: String) -> URL? {
        guard let components = URLComponents(string: string), components.scheme == "https",
            let host = components.host?.lowercased(), !host.isEmpty, host.contains("."),
            host != "invalid", !host.hasSuffix(".invalid"), !host.hasSuffix(".invalid."),
            components.user == nil, components.password == nil, components.query == nil,
            components.fragment == nil, components.port == nil, !components.path.isEmpty,
            string.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F })
        else { return nil }
        return components.url
    }

    /// Canonical base64 of exactly 32 bytes.
    static func isEd25519PublicKey(_ key: String) -> Bool {
        guard let data = Data(base64Encoded: key), data.count == 32 else { return false }
        return data.base64EncodedString() == key
    }

    private static func isBool(_ value: Any?, _ expected: Bool) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue == expected
    }

    private static func isInteger(_ value: Any?, _ expected: Int) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
            !CFNumberIsFloatType(number)
        else { return false }
        return number.intValue == expected
    }
}

/// The owner's answer to the first-contact question (OD7 default: an explicit choice before any request).
public enum UpdateChecksChoice: String, Sendable, Equatable, CaseIterable {
    /// Not asked yet: the updater does not start and makes no request.
    case undecided
    /// Halo checks GitHub on Sparkle's daily schedule; installing still needs the owner.
    case automatic
    /// No scheduled checks; Check for Updates still works while online.
    case manual
}

/// What started an update check.
public enum UpdateCheckKind: Sendable, Equatable {
    case scheduled
    case userInitiated
}

/// The pure update gate (add-release-pipeline D6, OD7 defaults). The adapter asks it before starting Sparkle and
/// before every check; Offline is the shared app-owned preference, never a second switch.
public struct UpdatePolicy: Sendable, Equatable {
    public var settings: UpdateFeedSettings?
    public var choice: UpdateChecksChoice
    public var isOffline: Bool

    public init(settings: UpdateFeedSettings?, choice: UpdateChecksChoice, isOffline: Bool) {
        self.settings = settings
        self.choice = choice
        self.isOffline = isOffline
    }

    /// Whether this build can update at all. A build without valid feed settings shows no update controls.
    public var isAvailable: Bool { settings != nil }

    /// The first-contact disclosure is due. It names GitHub before anything is sent.
    public var needsFirstContact: Bool { isAvailable && choice == .undecided }

    /// Sparkle starts only after the owner has answered, so nothing it schedules can run before the disclosure.
    public var startsUpdater: Bool { isAvailable && choice != .undecided }

    /// The value Halo gives Sparkle's own scheduling preference. Offline never changes it (D6).
    public var automaticallyChecks: Bool { choice == .automatic }

    /// Every check, scheduled or chosen, is refused while Offline or before the owner has answered.
    public func allows(_ kind: UpdateCheckKind) -> Bool {
        guard startsUpdater, !isOffline else { return false }
        switch kind {
        case .scheduled: return choice == .automatic
        case .userInitiated: return true
        }
    }

    /// Check for Updates is enabled while online. Before the first answer it opens the disclosure first.
    public var canCheckNow: Bool { isAvailable && !isOffline }
}
