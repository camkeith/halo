import CoreGraphics
import CoreText
import Foundation
import Metal

/// Rasterized glyph coverage shared by the canvas and the diagnostic harness.
nonisolated struct GraphGlyphCache {
    struct Glyph: Equatable {
        let fontName: String
        let glyph: CGGlyph
        let position: CGPoint
        let pixelWidth: Int
        let pixelHeight: Int
        let hasInk: Bool
        let bearing: CGPoint
        let pixels: [UInt8]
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
        var bearing = CGPoint.zero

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
                        // Drop the whole batch at the limit. Shaped runs hold their own tile references.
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
                        pixelHeight: tile.height, hasInk: tile.hasInk, bearing: tile.bearing, pixels: tile.pixels))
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
        return Tile(
            width: width, height: height, pixels: bitmap, hasInk: bitmap.contains { $0 != 0 },
            bearing: CGPoint(x: pixels.minX, y: -pixels.maxY))
    }
}

/// Immutable per-scope texture. Changing label membership creates a fresh texture, never
/// overwriting coverage a previously submitted drawable might still sample.
nonisolated struct GraphLabelAtlas: @unchecked Sendable {
    struct Quad: Sendable {
        let frame: SIMD4<Float>
        let uv: SIMD4<Float>
    }

    struct Tile: Sendable {
        let width: Int
        let height: Int
        let pixels: [UInt8]
    }

    private static let width = 512
    private static let rowHeight = 64
    static let limit = 32
    let scope: UUID
    let scale: CGFloat
    let texture: any MTLTexture
    let rows: [Int]
    let tiles: [Int: Tile]

    static func candidates(ranked: [Int], priority: [Int?]) -> [Int] {
        var seen = Set<Int>()
        var result: [Int] = []
        for index in priority.compactMap({ $0 }) + ranked.prefix(limit) where seen.insert(index).inserted {
            result.append(index)
            if result.count == limit { break }
        }
        return result
    }

    static func title(_ text: String) -> String {
        // Limit pathological combining sequences before passing a title to Core Text.
        var result = ""
        for character in text {
            guard result.count < 18, character.utf8.count <= 16 else { return result + "…" }
            result.append(character.isWhitespace ? " " : character)
        }
        return result
    }

    static func raster(_ text: String, scale: CGFloat, cache: inout GraphGlyphCache) -> Tile {
        let font = CTFontCreateUIFontForLanguage(.system, 12, nil)!
        let glyphs = cache.shape(title(text), font: font, scale: scale).glyphs.filter(\.hasInk)
        let rects = glyphs.map { glyph in
            CGRect(
                x: (glyph.position.x * scale).rounded() + glyph.bearing.x,
                y: (-glyph.position.y * scale).rounded() + glyph.bearing.y,
                width: CGFloat(glyph.pixelWidth), height: CGFloat(glyph.pixelHeight))
        }
        let bounds = rects.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -2, dy: -2)
        guard !bounds.isNull, bounds.width <= CGFloat(width), bounds.height <= CGFloat(rowHeight) else {
            return Tile(width: 0, height: 0, pixels: [])
        }
        let w = Int(bounds.width)
        let h = Int(bounds.height)
        var pixels = [UInt8](repeating: 0, count: w * h)
        for (glyph, rect) in zip(glyphs, rects) {
            let start = Int(rect.minY - bounds.minY) * w + Int(rect.minX - bounds.minX)
            for y in 0..<glyph.pixelHeight {
                for x in 0..<glyph.pixelWidth {
                    let index = start + y * w + x
                    pixels[index] = max(pixels[index], glyph.pixels[y * glyph.pixelWidth + x])
                }
            }
        }
        return Tile(width: w, height: h, pixels: pixels)
    }

    static func prepare(
        scene: GraphCanvasScene, order: [Int], scale: CGFloat, device: any MTLDevice,
        previous: Self?
    ) throws -> Self {
        let warm = previous.flatMap { $0.scope == scene.presentationID && $0.scale == scale ? $0 : nil }
        if let warm, order.allSatisfy({ warm.tiles[$0] != nil }) { return warm }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: width, height: rowHeight * limit, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw GraphCanvasRenderer.Failure.unavailable
        }
        var tiles = [Int: Tile]()
        var cache = GraphGlyphCache(byteLimit: 1 << 20)
        for (row, index) in order.enumerated() {
            try Task.checkCancellation()
            let tile: Tile
            if let existing = warm?.tiles[index] {
                tile = existing
            } else {
                tile = raster(scene.nodes[index].title, scale: scale, cache: &cache)
            }
            tiles[index] = tile
            guard tile.width > 0 else { continue }
            texture.replace(
                region: MTLRegionMake2D(0, row * rowHeight, tile.width, tile.height), mipmapLevel: 0,
                withBytes: tile.pixels, bytesPerRow: tile.width)
        }
        return Self(
            scope: scene.presentationID, scale: scale, texture: texture, rows: order, tiles: tiles)
    }

    func quads(order: [Int], viewport: GraphCanvasViewport) -> [Quad] {
        let bounds = CGRect(origin: .zero, size: viewport.size)
        var occupied = order.map { CGRect(origin: viewport.point(at: $0), size: .zero).insetBy(dx: -10, dy: -10) }
        var result: [Quad] = []
        for index in order {
            guard let tile = tiles[index], tile.width > 0, let row = rows.firstIndex(of: index) else { continue }
            let point = viewport.point(at: index)
            let w = CGFloat(tile.width) / scale
            let h = CGFloat(tile.height) / scale
            let x = min(max(0, point.x - w / 2), bounds.width - w)
            let candidates = [
                CGPoint(x: point.x + 12, y: point.y - h / 2), CGPoint(x: point.x - 12 - w, y: point.y - h / 2),
                CGPoint(x: x, y: point.y + 12), CGPoint(x: x, y: point.y - h - 12),
            ]
            for origin in candidates {
                let rect = CGRect(
                    x: (origin.x * scale).rounded() / scale, y: (origin.y * scale).rounded() / scale,
                    width: w, height: h)
                guard bounds.contains(rect), !occupied.contains(where: { $0.intersects(rect) }) else { continue }
                occupied.append(rect.insetBy(dx: -2, dy: -2))
                result.append(
                    Quad(
                        frame: SIMD4(Float(rect.minX), Float(rect.minY), Float(w), Float(h)),
                        uv: SIMD4(0, Float(row * Self.rowHeight), Float(tile.width), Float(tile.height))))
                break
            }
        }
        return result
    }
}
