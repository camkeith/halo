import AppKit
import QuartzCore
import SwiftUI
import Testing

@testable import HaloUI

/// The content's layout inputs and the hull's one transform (improve-notch-island D5, D9, D12; tasks 7.3, 7.4).
@Suite @MainActor struct NotchContentTests {
    private let metrics = NotchMetrics.thisMac

    @Test func panelIsTheDesignedSize() {
        let size = IslandPanelSpec.panelSize(metrics: metrics)
        #expect(size == CGSize(width: 458, height: 288))
        #expect(IslandPanelSpec.panelFrame(metrics: metrics).origin == CGPoint(x: 634.5, y: 829))
        #expect(IslandPanelSpec.sensorRect(metrics: metrics) == metrics.housing)
    }

    @Test func dialColumnIsTheContentWidthOnTheAxis() {
        let state = NotchContentState(
            metrics: metrics, shape: .dial(withText: true), body: .dial(.init(slots: [], meta: .text(""))))
        #expect(state.column.width == 296)
        #expect(abs(state.column.x - (458 / 2 - 160 + 12)) < 0.001)
        let wide = NotchContentState(metrics: metrics, shape: .notice(width: 400), body: .notice(NoticeCatalog.d12()))
        #expect(wide.column.width == 376)
    }

    @Test func captionIsTheHoveredThenTheFocusedSlot() {
        let slots = DialCatalog.slots(
            for: DialInputs(
                lastDictation: LastDictationInput(status: .pasteable(prefix: nil), time: "14:02", endedAt: 0),
                frontmostApp: "Safari", chords: DialInputs.Chords(pasteLast: "\u{2303}\u{2318}V")))
        var state = NotchContentState(
            metrics: metrics, shape: .dial(withText: false), body: .dial(.init(slots: slots, meta: .text("x"))))
        #expect(state.captionSlot == nil)
        state.hoveredControl = .paste
        #expect(state.captionSlot?.caption == "Paste into Safari \u{2303}\u{2318}V")
        state.hoveredControl = nil
        state.focus = .slot(2)
        #expect(state.captionSlot?.id == .copy)
    }

    @Test func theInitialFocusCaptionDoesNotReplaceThePresentingHint() {
        let slots = DialCatalog.slots(for: DialInputs())
        var state = NotchContentState(
            metrics: metrics, shape: .dial(withText: false),
            body: .dial(.init(slots: slots, meta: .presentingHint(chord: "⌃⇧⌘H"))), focus: .slot(0))
        #expect(state.captionSlot == nil)
        state.hoveredControl = .more
        #expect(state.captionSlot?.id == .more)
        state.hoveredControl = nil
        #expect(state.captionSlot == nil)
    }

    @Test func noticeKeepsItsActionAndCloseInSlotsSevenAndEight() {
        let state = NotchContentState(
            metrics: metrics, shape: .notice(width: 320), body: .notice(NoticeCatalog.d5(app: "Figma")))
        #expect(state.noticeSlots[6]?.id == .noticeAction)
        #expect(state.noticeSlots[7]?.id == .close)
        let hint = NotchContentState.Meta.presentingHint(chord: "\u{2303}\u{21E7}\u{2318}H").text
        #expect(hint == "Presenting? \u{2303}\u{21E7}\u{2318}H hides Halo")
    }

    @Test func hullModelPathIsTheTargetAndTheAnimationEndsThere() throws {
        let layer = NotchHullLayer(metrics: metrics, at: 0)
        let target = NotchLayout.target(.dial(withText: true), metrics: metrics)
        layer.apply(target, spring: .unfold, at: 0)
        let expected = NotchHullLayer.path(target, metrics: metrics, panelSize: layer.panelSize)
        #expect(layer.hull.path == expected)
        #expect(layer.mask.path == expected)
        let animation = try #require(layer.hull.animation(forKey: "path") as? CAKeyframeAnimation)
        #expect(animation.isRemovedOnCompletion)
        let last = try #require(animation.values?.last)
        #expect((last as! CGPath) == expected)
        // Centred on the notch axis, which is the panel's middle.
        #expect(abs(expected.boundingBoxOfPath.midX - layer.panelSize.width / 2) < 0.5)
        #expect(expected.boundingBoxOfPath.minY == 0)
    }

    @Test func settleAddsTheShadowOnlyBelowT() {
        let layer = NotchHullLayer(metrics: metrics, at: 0)
        layer.apply(NotchLayout.target(.compactCapture(hovered: false), metrics: metrics), spring: nil)
        layer.settle()
        #expect(layer.shadow.isHidden)
        layer.apply(NotchLayout.target(.notice(width: 320), metrics: metrics), spring: nil)
        layer.settle()
        #expect(!layer.shadow.isHidden)
        #expect((layer.shadow.shadowPath?.boundingBoxOfPath.minY ?? 0) >= metrics.t - 0.001)
    }
}
