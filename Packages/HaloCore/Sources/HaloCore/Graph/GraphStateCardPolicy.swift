/// How a state card may be used beside retrieved passages (add-knowledge-graph D7, O5).
public enum GraphStateCardPolicy {
    /// Off until the shared retrieval comparison shows that adding a card to an answer's context does not make answers
    /// worse. Until then a card is read only when someone asks for that person or company.
    public static let isAutomatic = false
    public static let lineLimit = 6
}
