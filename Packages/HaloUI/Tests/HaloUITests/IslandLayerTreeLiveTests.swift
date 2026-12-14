import AppKit
import CoreGraphics
import HaloUI
import QuartzCore
import Testing

/// The live hull is drawn in the hull layer's own space whether or not it animated (QA F1).
@Suite @MainActor struct IslandLayerTreeLiveTests {
    @Test(arguments: [false, true]) func settledHullIsCentredInItsLayer(reduceMotion: Bool) throws {
        let geometry = try #require(Self.proGeometry)
        let tree = IslandLayerTree(size: CGSize(width: 400, height: 200))
        let shape = IslandLayerTree.LiveShape(wing: 0, peek: 0, bodyWidth: BodyWidth.dialNeed, bodyHeight: 124)
        tree.showLive(.dialRest, geometry: geometry, shape: shape, spring: nil, reduceMotion: reduceMotion)
        try Self.expectCentred(tree)
    }

    @Test func unchangedShapeAfterAnAnimationStaysCentred() throws {
        let geometry = try #require(Self.proGeometry)
        let tree = IslandLayerTree(size: CGSize(width: 400, height: 200))
        let wings = IslandLayerTree.LiveShape(
            wing: HaloTokens.Island.wingCapturing, peek: 0, bodyWidth: 0, bodyHeight: 0)
        tree.showLive(.listening, geometry: geometry, shape: wings, spring: .morph, reduceMotion: false)
        // The elapsed tick lays out the same shape again, which removes the animation and applies the path.
        tree.showLive(.listening, geometry: geometry, shape: wings, spring: .morph, reduceMotion: false)
        #expect(tree.hull.animation(forKey: "shape") == nil)
        try Self.expectCentred(tree)
    }

    private static func expectCentred(_ tree: IslandLayerTree) throws {
        let path = try #require(tree.hull.path)
        let box = path.boundingBoxOfPath
        let bounds = tree.hull.bounds
        #expect(abs(box.midX - bounds.midX) < 0.5, "hull midX \(box.midX) vs layer midX \(bounds.midX)")
        #expect(box.minY >= bounds.minY - 0.5)
        let mask = try #require(tree.contentMaskLayer.path)
        #expect(abs(mask.boundingBoxOfPath.midX - bounds.midX) < 0.5)
    }

    private static var proGeometry: NotchGeometry? {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1083)
        let left = CGRect(x: 0, y: 0, width: 771, height: 32)
        let right = CGRect(x: 956, y: 0, width: frame.width - 956, height: 32)
        return NotchGeometry.make(
            NotchScreenMetrics(
                frame: frame, visibleFrame: visible, safeAreaTop: 32, auxiliaryTopLeft: left,
                auxiliaryTopRight: right))
    }
}
