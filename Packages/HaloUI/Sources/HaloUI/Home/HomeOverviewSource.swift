import Foundation

/// What a part of the Overview can say about work Halo has not been asked for. `notTracked` is the honest answer
/// while the track that would count it has not shipped: no line is drawn, and no zero is claimed.
public enum HomeReport: Equatable, Sendable {
    case notTracked
    case lines([String])

    public var lines: [String] {
        switch self {
        case .notTracked: []
        case .lines(let lines): lines
        }
    }
}

/// The seam for the Overview's parts that later work fills (add-home-dashboard D8): the agent's organize work in
/// Since yesterday and always-on listening in Now. What today's data can answer is answered; the rest says
/// `notTracked`.
public protocol HomeOverviewSource: Sendable {
    /// Dictations Halo recovered in `interval`, newest first.
    func recovered(in items: [LibraryItem], during interval: DateInterval) -> [LibraryItem]
    /// Changes Halo made without being asked, one line each.
    func unattendedChanges(during interval: DateInterval) -> HomeReport
    /// What always-on listening is doing today.
    func listening(now: Date) -> HomeReport
}

/// Today's library: recovered dictations are real, and neither organize work nor always-on listening exists yet.
public struct LibraryHomeSource: HomeOverviewSource {
    public init() {}

    public func recovered(in items: [LibraryItem], during interval: DateInterval) -> [LibraryItem] {
        items.filter {
            $0.kind == .dictation && $0.recovered && $0.createdAt >= interval.start && $0.createdAt < interval.end
        }
        .sorted(by: LibraryViewState.newestFirst)
    }

    public func unattendedChanges(during interval: DateInterval) -> HomeReport { .notTracked }

    public func listening(now: Date) -> HomeReport { .notTracked }
}
