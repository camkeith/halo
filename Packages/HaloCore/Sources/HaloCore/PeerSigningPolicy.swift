import Foundation

/// Exact Developer ID Application peers. The team is configured at build time, never supplied by a peer.
public struct PeerSigningPolicy: Sendable {
    #if HALO_DISTRIBUTION
        public typealias Configuration = PeerSigningPolicy
    #else
        public typealias Configuration = PeerSigningPolicy?
    #endif

    private static let appIdentifier = "io.github.camkeith.halo"
    private let teamIdentifier: String

    #if HALO_DISTRIBUTION
        // App and service callers also require HaloCore to be built in the shipping lane.
        public static func distribution() -> Self? {
            guard let team = Bundle.main.object(forInfoDictionaryKey: "HaloXPCTeamIdentifier") as? String else {
                return nil
            }
            return Self(teamIdentifier: team)
        }
    #endif

    public init?(teamIdentifier: String) {
        let bytes = teamIdentifier.utf8
        guard bytes.count == 10, bytes.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else {
            return nil
        }
        self.teamIdentifier = teamIdentifier
    }

    var appRequirement: String { requirement(for: Self.appIdentifier) }

    func serviceRequirement(_ kind: ServiceKind) -> String {
        requirement(for: kind.serviceName(forMainBundleIdentifier: Self.appIdentifier))
    }

    static func authenticates(_ configuration: Configuration) -> Bool {
        let policy: Self? = configuration
        return policy != nil
    }

    private func requirement(for identifier: String) -> String {
        """
        identifier "\(identifier)" and anchor apple generic and \
        certificate 1[field.1.2.840.113635.100.6.2.6] exists and \
        certificate leaf[field.1.2.840.113635.100.6.1.13] exists and \
        certificate leaf[subject.OU] = "\(teamIdentifier)"
        """
    }
}
