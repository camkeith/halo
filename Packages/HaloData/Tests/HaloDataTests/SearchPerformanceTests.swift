import Foundation
import Testing

@testable import HaloData

/// Opt-in budget (D19): `HALO_PERF_TESTS=1`. Never set in CI, because hosted runners vary.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct SearchPerformanceTests {
    static let seed = Seed(notes: 4_000, dictations: 4_000, meetings: 2_000, tags: 50, folders: 20)

    /// 200 fixed queries: terms, prefixes, phrases, OR, negation, `tag:`, `path:` and `after:`.
    static func queries() -> [String] {
        let words = Seed.vocabulary
        var queries: [String] = []
        for index in 0..<25 {
            let word = words[index % words.count]
            let next = words[(index + 7) % words.count]
            queries += [
                word,
                String(word.prefix(3)),
                "\"\(word) \(next)\"",
                "\(word) OR \(next)",
                "\(word) -\(next)",
                "tag:topic\(index % 10) \(word)",
                "path:\"Folder \(index % 5)\" \(next)",
                "after:2026-10-\(String(format: "%02d", index % 28 + 1)) \(word)",
            ]
        }
        return queries
    }

    @Test func p95IsUnderOneHundredMilliseconds() async throws {
        let (fixture, store) = try await seededStore(Self.seed)
        defer { fixture.remove() }
        let kinds: Set<SearchScope> = [.note, .meeting, .dictation]
        let calendar = Calendar(identifier: .gregorian)
        let queries = Self.queries()
        #expect(queries.count == 200)
        var durations: [Duration] = []
        for text in queries {
            let query = SearchQuery.parse(text, visibleKinds: kinds)
            let started = ContinuousClock.now
            _ = try await store.searchLibrary(query, kinds: kinds, calendar: calendar)
            durations.append(ContinuousClock.now - started)
        }
        durations.sort()
        let p95 = durations[Int(Double(durations.count) * 0.95) - 1]
        print("search p95 \(p95)")
        #expect(p95 < .milliseconds(100))
    }
}
