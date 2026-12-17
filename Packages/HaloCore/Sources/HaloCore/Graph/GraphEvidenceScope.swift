/// The sources and relationships an explicit graph request may use.
public struct GraphEvidenceScope: Hashable, Sendable {
    public enum Sources: Hashable, Sendable {
        case all
        case only(Set<String>)

        public func contains(_ id: String) -> Bool {
            switch self {
            case .all: true
            case .only(let ids): ids.contains(id)
            }
        }
    }

    public let notes: Sources
    public let meetings: Sources
    public let relationScopes: Set<String>
    public let ownerIdentities: Bool

    public init(
        notes: Sources, meetings: Sources, relationScopes: Set<String> = [], ownerIdentities: Bool = false
    ) {
        self.notes = notes
        self.meetings = meetings
        self.relationScopes = relationScopes
        self.ownerIdentities = ownerIdentities
    }
}
