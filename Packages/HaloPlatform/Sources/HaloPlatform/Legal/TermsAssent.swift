import Foundation
import HaloCore

/// The terms version and date stored in preferences (update-legal-terms OD-15). A missing record, or one older than
/// `currentVersion`, means Halo has not accepted the bundled terms. `currentVersion` is an ISO date. Bump it whenever
/// Disputes and arbitration changes in any way, material or not, so the launch sheet asks again (OD-12).
public struct TermsAssent: Equatable, Sendable {
    public static let versionKey = "legal.termsVersion"
    public static let acceptedAtKey = "legal.termsAcceptedAt"
    /// The bundled terms. Matches the Disputes and arbitration text published on this date.
    public static let currentVersion = "2026-12-13"

    public var version: String?
    public var acceptedAt: Date?

    public init(defaults: UserDefaults) {
        version = defaults.string(forKey: Self.versionKey)
        acceptedAt = defaults.object(forKey: Self.acceptedAtKey) as? Date
    }

    /// True when nothing is recorded, the date is missing, or the stored version is older than `currentVersion`.
    /// Never in the store edition: App Review guideline 2.4.5(vi) allows no license screen at launch, so its Terms are
    /// a link (add-macos-testflight D5).
    public var needsAcceptance: Bool {
        if HaloEdition.isAppStore { return false }
        guard let version, acceptedAt != nil else { return true }
        return version < Self.currentVersion
    }

    public var acceptsCurrent: Bool { !needsAcceptance }

    /// Writes the current version and `date`. A repeat for the same version keeps the first date, which starts the
    /// 30-day arbitration opt-out.
    public func record(in defaults: UserDefaults, at date: Date) {
        guard needsAcceptance else { return }
        defaults.set(Self.currentVersion, forKey: Self.versionKey)
        defaults.set(date, forKey: Self.acceptedAtKey)
    }
}
