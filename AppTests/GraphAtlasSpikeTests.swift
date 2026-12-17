#if DEBUG
    import CoreText
    import Testing

    @testable import Halo

    @Suite @MainActor struct GraphAtlasSpikeTests {
        @Test func canvasPrioritizesFocusAndHoverAndBoundsText() {
            let order = GraphLabelAtlas.candidates(ranked: Array(0..<200), priority: [190, 191, 192])
            #expect(order == [190, 191, 192] + Array(0..<29))
            #expect(GraphLabelAtlas.candidates(ranked: [1, 2], priority: [1, nil, 1]) == [1, 2])
            let prefix = String(repeating: "e\u{301}", count: 18)
            #expect(GraphLabelAtlas.title(prefix + "X") == prefix + "…")
            var cache = GraphGlyphCache(byteLimit: 65_536)
            for title in ["日本語", "مرحبا", "e\u{301}", "שלום 123", "Ágj"] {
                let tile = GraphLabelAtlas.raster(title, scale: 2, cache: &cache)
                #expect(tile.pixels.contains { $0 > 0 })
                #expect(tile.pixels.count == tile.width * tile.height)
                #expect(tile.width <= 512 && tile.height <= 64)
            }
        }

        @Test func usesShapedRunsAndReusesWarmGlyphs() throws {
            let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
            var atlas = GraphGlyphCache(byteLimit: 65_536)
            let cold = atlas.shape("Halo e\u{301} 日本", font: font, scale: 2)
            #expect(!cold.glyphs.isEmpty)
            #expect(cold.glyphs.contains { $0.fontName != "Helvetica" && $0.hasInk })
            #expect(cold.glyphs.allSatisfy { $0.glyph != 0 })
            #expect(cold.misses > 0)
            #expect(atlas.residentBytes > 0)
            let warm = atlas.shape("Halo e\u{301} 日本", font: font, scale: 2)
            #expect(warm.glyphs == cold.glyphs)
            #expect(warm.misses == 0)
            #expect(warm.hits == warm.glyphs.count)
            let composed = atlas.shape("é", font: font, scale: 2)
            let combining = atlas.shape("e\u{301}", font: font, scale: 2)
            #expect(composed.glyphs == combining.glyphs)
        }

        @Test func separatesScaleAndFontSizeWithoutChangingPointPositions() throws {
            let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
            var atlas = GraphGlyphCache(byteLimit: 65_536)
            let standard = atlas.shape("HA", font: font, scale: 1)
            let retina = atlas.shape("HA", font: font, scale: 2)
            #expect(retina.misses == 2)
            #expect(retina.glyphs.map(\.position) == standard.glyphs.map(\.position))
            let small = try #require(standard.glyphs.first)
            let dense = try #require(retina.glyphs.first)
            #expect(dense.pixelWidth > small.pixelWidth)
            #expect(dense.pixelHeight > small.pixelHeight)
            #expect(dense.hasInk)
            let larger = CTFontCreateWithName("Helvetica" as CFString, 20, nil)
            #expect(atlas.shape("HA", font: larger, scale: 2).misses == 2)
        }

        @Test func boundsCacheAndDoesNotRetainOversizedGlyphs() {
            let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
            var atlas = GraphGlyphCache(byteLimit: 200)
            let cold = atlas.shape("W", font: font, scale: 1)
            #expect(cold.misses == 1)
            #expect(atlas.shape("W", font: font, scale: 1).hits == 1)
            _ = atlas.shape("ABCDEFGHIJ", font: font, scale: 1)
            #expect(atlas.residentBytes <= 200)
            #expect(atlas.shape("W", font: font, scale: 1).misses == 1)
            let oversized = atlas.shape("W", font: font, scale: 3)
            #expect(oversized.glyphs.first?.hasInk == true)
            #expect(atlas.shape("W", font: font, scale: 3).misses == 1)
            #expect(atlas.residentBytes <= 200)
        }
    }
#endif
