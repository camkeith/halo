/// What the owner can have removed with a memory, each by its own box (add-agent-memory D6).
public enum MemoryForgetChoice: CaseIterable, Sendable {
    /// The dictations that spoke the request.
    case dictations
    /// Earlier text in the owner's own words, with everything else in it.
    case ownEarlier
    /// Earlier text that Halo wrote.
    case haloEarlier
    /// The files of the erased messages.
    case files
}
