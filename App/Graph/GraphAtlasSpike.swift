#if DEBUG
    import CoreGraphics
    import CoreText
    import Foundation

    /// CPU-side label spike. A resident entry is a monochrome tile, not a Metal texture.
    struct GraphAtlasSpike {
        struct Glyph: Equatable {
            let fontName: String
            let glyph: CGGlyph
            let position: CGPoint
            let pixelWidth: Int
            let pixelHeight: Int
            let hasInk: Bool
        }

        struct ShapedLabel {
            var glyphs: [Glyph] = []
            var hits = 0
            var misses = 0
        }

        private struct Key: Hashable {
            let font: CTFont
            let glyph: CGGlyph
            let scale: CGFloat
        }

        private struct Tile {
            var width = 0
            var height = 0
            var pixels: [UInt8] = []
            var hasInk = false

            // Account for empty glyphs and bound the number of resident keys too.
            var cost: Int { max(1, pixels.count) }
        }

        private let byteLimit: Int
        private var tiles: [Key: Tile] = [:]
        private(set) var residentBytes = 0

        init(byteLimit: Int) {
            self.byteLimit = max(0, byteLimit)
        }

        mutating func shape(_ text: String, font: CTFont, scale: CGFloat) -> ShapedLabel {
            var result = ShapedLabel()
            guard scale.isFinite, scale > 0 else { return result }
            let attributed = NSAttributedString(
                string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let line = CTLineCreateWithAttributedString(attributed)
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                // Core Text supplies this key for every run, including resolved fallback runs.
                let runFont = attributes[kCTFontAttributeName] as! CTFont
                let fontName = CTFontCopyPostScriptName(runFont) as String
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                var glyphs = Array(repeating: CGGlyph(0), count: count)
                var positions = Array(repeating: CGPoint.zero, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                for (glyph, position) in zip(glyphs, positions) {
                    let key = Key(font: runFont, glyph: glyph, scale: scale)
                    let tile: Tile
                    if let cached = tiles[key] {
                        tile = cached
                        result.hits += 1
                    } else {
                        tile = Self.rasterize(key)
                        result.misses += 1
                        if tile.cost <= byteLimit {
                            // Whole-cache turnover keeps this spike independent of an eviction policy.
                            if tile.cost > byteLimit - residentBytes {
                                tiles.removeAll()
                                residentBytes = 0
                            }
                            tiles[key] = tile
                            residentBytes += tile.cost
                        }
                    }
                    result.glyphs.append(
                        Glyph(
                            fontName: fontName, glyph: glyph, position: position, pixelWidth: tile.width,
                            pixelHeight: tile.height, hasInk: tile.hasInk))
                }
            }
            return result
        }

        private static func rasterize(_ key: Key) -> Tile {
            var glyph = key.glyph
            let bounds = CTFontGetBoundingRectsForGlyphs(key.font, .default, &glyph, nil, 1)
            let scale = key.scale
            let pixels = CGRect(
                x: bounds.minX * scale, y: bounds.minY * scale, width: bounds.width * scale,
                height: bounds.height * scale
            ).integral
            guard pixels.width > 0, pixels.height > 0, pixels.width <= 512, pixels.height <= 512 else { return Tile() }
            let width = Int(pixels.width)
            let height = Int(pixels.height)
            // Core Graphics draws black by default. Invert the white-backed tile into coverage.
            var bitmap = Array(repeating: UInt8.max, count: width * height)
            bitmap.withUnsafeMutableBytes { bytes in
                guard
                    let context = CGContext(
                        data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
                    )
                else { return }
                context.translateBy(x: -pixels.minX, y: -pixels.minY)
                context.scaleBy(x: scale, y: scale)
                var origin = CGPoint.zero
                CTFontDrawGlyphs(key.font, &glyph, &origin, 1, context)
            }
            for index in bitmap.indices { bitmap[index] = ~bitmap[index] }
            return Tile(width: width, height: height, pixels: bitmap, hasInk: bitmap.contains { $0 != 0 })
        }
    }
#endif
