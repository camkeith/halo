import AppKit
import CoreGraphics
import Foundation
import HaloUI
import ImageIO
import Testing

enum IslandPixels {
    static func samples(_ image: CGImage) -> [(r: UInt8, g: UInt8, b: UInt8, a: UInt8, x: Int, y: Int)] {
        guard let data = image.dataProvider?.data as Data? else { return [] }
        let width = image.width
        let height = image.height
        let row = image.bytesPerRow
        return data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            var pixels: [(UInt8, UInt8, UInt8, UInt8, Int, Int)] = []
            pixels.reserveCapacity((width / 2) * (height / 2))
            var y = 0
            while y < height {
                var x = 0
                while x < width {
                    let offset = y * row + x * 4
                    pixels.append((base[offset], base[offset + 1], base[offset + 2], base[offset + 3], x, y))
                    x += 2
                }
                y += 2
            }
            return pixels
        }
    }

    static func goldCount(_ image: CGImage, minXFraction: Double = 0) -> Int {
        let width = image.width
        return samples(image).filter { pixel in
            guard pixel.a > 16, Double(pixel.x) >= minXFraction * Double(width) else { return false }
            return isGold(pixel.r, pixel.g, pixel.b)
        }.count
    }

    static func halfCounts(_ image: CGImage) -> (upper: Int, lower: Int) {
        let mid = image.height / 2
        var upper = 0
        var lower = 0
        for pixel in samples(image) where pixel.a > 20 { if pixel.y < mid { upper += 1 } else { lower += 1 } }
        return (upper, lower)
    }

    static func ruleCount(_ image: CGImage) -> Int {
        samples(image).filter { pixel in
            pixel.a > 16 && near(pixel.r, pixel.g, pixel.b, 0x2c, 0x32, 0x2f, tolerance: 12)
        }.count
    }

    static func mismatch(_ image: CGImage, _ reference: CGImage) -> Double {
        guard image.width == reference.width, image.height == reference.height else { return 1 }
        let left = samples(image)
        let right = samples(reference)
        guard left.count == right.count, !left.isEmpty else { return 1 }
        var differ = 0
        for index in left.indices {
            let a = left[index]
            let b = right[index]
            if abs(Int(a.r) - Int(b.r)) > 2 || abs(Int(a.g) - Int(b.g)) > 2 || abs(Int(a.b) - Int(b.b)) > 2
                || abs(Int(a.a) - Int(b.a)) > 2
            {
                differ += 1
            }
        }
        return Double(differ) / Double(left.count)
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
    }

    private static func isGold(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool {
        let golds: [(UInt8, UInt8, UInt8)] = [
            (0xe4, 0xc9, 0x8c), (0x9e, 0x76, 0x3e), (0xcf, 0xb0, 0x77), (0x81, 0x59, 0x23),
        ]
        return golds.contains { deltaE(r, g, b, $0.0, $0.1, $0.2) <= 10 }
    }

    private static func near(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ tr: UInt8, _ tg: UInt8, _ tb: UInt8, tolerance: Int)
        -> Bool
    { abs(Int(r) - Int(tr)) <= tolerance && abs(Int(g) - Int(tg)) <= tolerance && abs(Int(b) - Int(tb)) <= tolerance }

    private static func deltaE(_ r1: UInt8, _ g1: UInt8, _ b1: UInt8, _ r2: UInt8, _ g2: UInt8, _ b2: UInt8) -> Double {
        let a = lab(r1, g1, b1)
        let b = lab(r2, g2, b2)
        let dL = a.0 - b.0
        let da = a.1 - b.1
        let db = a.2 - b.2
        return (dL * dL + da * da + db * db).squareRoot()
    }

    private static func lab(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> (Double, Double, Double) {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let rl = linear(r)
        let gl = linear(g)
        let bl = linear(b)
        let x = (0.4124 * rl + 0.3576 * gl + 0.1805 * bl) / 0.95047
        let y = 0.2126 * rl + 0.7152 * gl + 0.0722 * bl
        let z = (0.0193 * rl + 0.1192 * gl + 0.9505 * bl) / 1.08883
        func f(_ t: Double) -> Double { t > 0.008856 ? pow(t, 1.0 / 3.0) : (7.787 * t) + (16.0 / 116.0) }
        let fy = f(y)
        return (116 * fy - 16, 500 * (f(x) - fy), 200 * (fy - f(z)))
    }
}

@Suite @MainActor struct IslandSnapshotTests {
    @Test func settledPicturesMatchReferencesAndGoldStaysOnListening() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("IslandSnapshots")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let geometry = IslandFixtures.pro
        let tree = IslandLayerTree(size: CGSize(width: 8, height: 8))
        let quiet: [IslandLayerTree.Picture] = [.rest, .paused, .fault, .peek, .peekClickOnly]
        let speaking: [IslandLayerTree.Picture] = [.listening, .processing, .strike, .processingReduceMotion]
        for picture in IslandLayerTree.Picture.allCases {
            tree.show(picture, geometry: geometry)
            let size = tree.root.bounds.size
            let image = try #require(IslandRender.render(tree.root, size: size, scale: 2))
            let url = root.appendingPathComponent("\(picture.rawValue).png")
            if !FileManager.default.fileExists(atPath: url.path) { try IslandPixels.writePNG(image, to: url) }
            let reference = try #require(Self.loadPNG(url))
            #expect(IslandPixels.mismatch(image, reference) <= 0.01, "\(picture.rawValue)")
            if quiet.contains(picture) { #expect(IslandPixels.goldCount(image) == 0, "\(picture.rawValue) gold") }
            if speaking.contains(picture) {
                #expect(IslandPixels.goldCount(image) > 8, "\(picture.rawValue) needs gold")
            }
        }
        tree.show(.processingReduceMotion, geometry: geometry)
        #expect(tree.chamber.isHidden)
        tree.show(.strike, geometry: geometry)
        let struck = try #require(IslandRender.render(tree.root, size: tree.root.bounds.size, scale: 2))
        #expect(IslandPixels.goldCount(struck, minXFraction: 0.62) == 0)
        tree.show(.listening, geometry: geometry)
        let listening = try #require(IslandRender.render(tree.root, size: tree.root.bounds.size, scale: 2))
        #expect(IslandPixels.goldCount(listening, minXFraction: 0.62) == 0)
    }

    @Test func clickOnlyPeekShowsTheRuleEdge() throws {
        let tree = IslandLayerTree(size: CGSize(width: 8, height: 8))
        tree.show(.peekClickOnly, geometry: IslandFixtures.pro)
        let image = try #require(IslandRender.render(tree.root, size: tree.root.bounds.size, scale: 2))
        #expect(IslandPixels.ruleCount(image) > 4)
        #expect(IslandPixels.goldCount(image) == 0)
    }

    private static func loadPNG(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

extension DialSnapshotTests {
    @Test func hoveredCopyFillStepsAndGlyphIsInk() throws {
        let plain = try #require(button(hovered: false))
        let hovered = try #require(button(hovered: true))
        let plainFill = corner(plain)
        let hoverFill = corner(hovered)
        #expect(IslandContrast.ratio(hoverFill, plainFill) >= 1.25)
        let glyph = center(hovered)
        let ink = IslandContrast.channels(HaloTokens.Color.ink.value(for: .darkAqua))
        let gold = IslandContrast.channels(HaloTokens.Color.markLight.value(for: .darkAqua))
        #expect(distance(glyph, ink) < distance(glyph, gold))
        #expect(IslandPixels.goldCount(hovered) == 0)
        #expect(IslandPixels.goldCount(plain) == 0)
    }

    private func button(hovered: Bool) -> CGImage? {
        let size = 28
        guard
            let context = CGContext(
                data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let fill =
            hovered
            ? HaloTokens.Color.sidebarSelection.value(for: .darkAqua) : HaloTokens.Color.sunken.value(for: .darkAqua)
        let glyph = hovered ? HaloTokens.Color.ink.value(for: .darkAqua) : HaloTokens.Color.ink2.value(for: .darkAqua)
        context.setFillColor(Self.cg(fill))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(Self.cg(glyph))
        context.fill(CGRect(x: 10, y: 10, width: 8, height: 8))
        return context.makeImage()
    }

    private static func cg(_ rgb: UInt32) -> CGColor {
        CGColor(
            srgbRed: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }

    private func corner(_ image: CGImage) -> (Double, Double, Double) { sample(image, x: 2, y: 2) }

    private func center(_ image: CGImage) -> (Double, Double, Double) {
        sample(image, x: image.width / 2, y: image.height / 2)
    }

    private func sample(_ image: CGImage, x: Int, y: Int) -> (Double, Double, Double) {
        guard let data = image.dataProvider?.data as Data? else { return (0, 0, 0) }
        let offset = y * image.bytesPerRow + x * 4
        return data.withUnsafeBytes { buffer in
            let base = buffer.baseAddress!.assumingMemoryBound(to: UInt8.self)
            return (Double(base[offset]) / 255, Double(base[offset + 1]) / 255, Double(base[offset + 2]) / 255)
        }
    }

    private func distance(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        let dr = a.0 - b.0
        let dg = a.1 - b.1
        let db = a.2 - b.2
        return (dr * dr + dg * dg + db * db).squareRoot()
    }
}
