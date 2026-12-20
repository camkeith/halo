import Foundation
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite @MainActor struct GraphNamedViewSettingsTests {
    @Test func savedSettingsPreserveRelativeRangeAndClearQuery() {
        let asOf = Date(timeIntervalSince1970: 1_800_000_000)
        let graph = GraphWindowSettings()
        graph.asOf = asOf
        graph.layout = .web
        graph.showsCanvas = false
        var lens = Lens(tagPaths: ["Research/Interviews"], query: "private draft")
        lens.rangePreset = .last7Days

        let saved = GraphNamedViewSettings(name: "Research", lens: lens, window: graph)

        #expect(saved.range == .relative(.last7Days))
        #expect(saved.asOf == asOf)
        #expect(saved.layout == .web)
        #expect(saved.mode == .list)
        #expect(saved.lens.tagPaths == lens.tagPaths)
        #expect(saved.lens.rangePreset == .last7Days)
        #expect(saved.lens.range == nil)
        #expect(saved.lens.query.isEmpty)
    }

    @Test func fixedDatesKeepTheirExclusiveEnd() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let range = DateInterval(start: start, duration: 86400)
        let view = GraphNamedViewSettings(
            name: "Day", lens: Lens(range: range), window: GraphWindowSettings())

        #expect(view.range == .fixed(start: range.start, endExclusive: range.end))
        #expect(view.lens.range == range)
        #expect(view.lens.rangePreset == nil)
    }
}
