import HaloCore
import Testing

@testable import Halo

/// The in-memory word times of recently shown recordings (add-transcript-player D5).
@MainActor @Suite struct WordTimingCacheTests {
    static func words(_ text: String) -> [TranscriptWord] {
        [TranscriptWord(text: text, startMilliseconds: 0, endMilliseconds: 400)]
    }

    @Test func keepsSixtyFourEntriesAndDropsTheLeastRecentlyUsed() {
        var cache = WordTimingCache()
        for index in 0..<WordTimingCache.limit { cache.set(Self.words("w\(index)"), for: "r\(index)") }
        #expect(cache.count == 64)
        // Reading r0 makes it the most recently used, so r1 is the one to go.
        #expect(cache.words(for: "r0") == Self.words("w0"))
        cache.set(Self.words("new"), for: "r64")
        #expect(cache.count == 64)
        #expect(cache.contains("r0"))
        #expect(!cache.contains("r1"))
        #expect(cache.contains("r64"))
    }

    @Test func setReplacesAnEntryWithoutGrowing() {
        var cache = WordTimingCache()
        cache.set(Self.words("a"), for: "r")
        cache.set(Self.words("b"), for: "r")
        #expect(cache.count == 1)
        #expect(cache.words(for: "r") == Self.words("b"))
    }

    @Test func containsDoesNotChangeTheOrder() {
        var cache = WordTimingCache()
        for index in 0..<WordTimingCache.limit { cache.set(Self.words("w\(index)"), for: "r\(index)") }
        #expect(cache.contains("r0"))
        cache.set(Self.words("new"), for: "r64")
        #expect(!cache.contains("r0"))
    }

    @Test func removeAndRemoveAll() {
        var cache = WordTimingCache()
        cache.set(Self.words("a"), for: "r1")
        cache.set(Self.words("b"), for: "r2")
        cache.remove("r1")
        #expect(cache.words(for: "r1") == nil)
        #expect(cache.count == 1)
        cache.set(Self.words("c"), for: "r3")
        cache.keep(["r3", "r4"])
        #expect(cache.contains("r3") && cache.count == 1)
        cache.removeAll()
        #expect(cache.count == 0)
    }
}
