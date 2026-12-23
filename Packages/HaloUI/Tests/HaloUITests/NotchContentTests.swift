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

    /// D1: beside a mark the dot sits outside it, 10 pt from the ribbon, inside the 72 pt wing; alone it is centred
    /// in the settled 24 pt wing. Shape coordinates, x from the axis, y down from the top.
    @Test func theMeetingDotSitsOutsideTheMarkOrCentredInTheSettledWing() throws {
        let half = metrics.n / 2
        let model = FloatingBarReducer.meeting(.hidden, .recording(elapsed: 0, level: -24), reduceMotion: false)
        var full = NotchContentState(metrics: metrics, shape: .meeting, leading: .live(model))
        #expect(full.meetingDotFrame == nil)
        full.meetingDot = .recording
        let beside = try #require(full.meetingDotFrame)
        #expect(beside.size == CGSize(width: 8, height: 8))
        // The ribbon's outer edge is 6 + 18 pt from the housing; the dot's inner edge 10 pt further out.
        #expect(abs(beside.maxX - -(half + 34)) < 0.001)
        #expect(abs(beside.midY - metrics.h / 2) < 0.001)
        let wing = NotchLayout.target(.meeting, metrics: metrics)
        #expect(-beside.minX < wing.w, "inside the full wing")

        var capture = full
        capture.shape = .meetingCapture(hovered: false)
        #expect(capture.meetingDotFrame == beside)

        var settled = NotchContentState(metrics: metrics, shape: .meetingSettled)
        settled.meetingDot = .recording
        let alone = try #require(settled.meetingDotFrame)
        #expect(alone.size == CGSize(width: 8, height: 8))
        #expect(abs(alone.midX - -(half + 12.5)) < 0.001)
        let badge = NotchLayout.target(.meetingSettled, metrics: metrics)
        #expect(-alone.minX < badge.w && alone.maxX < -half, "inside the settled wing, outside the housing")

        settled.meetingDot = .paused
        let pause = try #require(settled.meetingDotFrame)
        #expect(pause.size == CGSize(width: 10, height: 10))
        #expect(abs(pause.midX - alone.midX) < 0.001)
        full.meetingDot = .paused
        #expect(full.meetingDotFrame == beside, "paused beside the mark is the ink-3 dot, the same frame")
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

    @Test func hullAndMaskUseTheSameLinearKeyframesWithoutRetainingTheAnimation() throws {
        let start = NotchLayout.target(.aware(notice: false), metrics: metrics)
        let target = NotchLayout.target(.dial(withText: true), metrics: metrics)
        let layer = NotchHullLayer(metrics: metrics, at: 0)
        layer.apply(start, spring: nil, at: 0)
        layer.apply(target, spring: .unfold, at: 0)

        let hull = try #require(layer.hull.animation(forKey: "path") as? CAKeyframeAnimation)
        let mask = try #require(layer.mask.animation(forKey: "path") as? CAKeyframeAnimation)
        let hullPaths = try #require(hull.values as? [CGPath])
        let maskPaths = try #require(mask.values as? [CGPath])
        let times = try #require(hull.keyTimes?.map(\.doubleValue))
        #expect(times.count == hullPaths.count)
        #expect(times.count > 2)
        #expect(times.first == 0)
        #expect(times.last == 1)
        #expect(zip(times, times.dropFirst()).allSatisfy { pair in pair.0 < pair.1 })
        #expect(hull.calculationMode == .linear)
        #expect(mask.calculationMode == .linear)
        #expect(hull.fillMode == .removed)
        #expect(mask.fillMode == .removed)
        #expect(mask.isRemovedOnCompletion)
        #expect(mask.duration == hull.duration)
        #expect(mask.keyTimes == hull.keyTimes)
        #expect(maskPaths == hullPaths)
    }

    @Test func expiringHoverPreviewDoesNotOvershootTheShortDial() throws {
        let aware = NotchLayout.target(.aware(notice: false), metrics: metrics)
        let full = NotchLayout.target(.dial(withText: true), metrics: metrics)
        let short = NotchLayout.target(.shortDial, metrics: metrics)
        // The 120 s preview can expire while a newly hover-opened dial is still unfolding.
        let expiry = 0.080
        let layer = NotchHullLayer(metrics: metrics, at: 0)
        layer.apply(aware, spring: nil, at: 0)
        layer.apply(full, spring: .unfold, at: 0)
        layer.apply(short, spring: .morph, at: expiry)
        let animation = try #require(layer.hull.animation(forKey: "path") as? CAKeyframeAnimation)
        let paths = try #require(animation.values as? [CGPath])
        let depths = paths.map { $0.boundingBoxOfPath.maxY }
        let first = try #require(depths.first)
        let deepest = try #require(depths.max())
        #expect(first < short.d)
        #expect(deepest <= short.d)
        #expect(depths.last == short.d)

        var movement = NotchShapeMovement(at: aware)
        movement.retarget(to: full, spring: .unfold, at: 0)
        let step = 1e-6
        let atExpiry = movement.shape(at: expiry)
        let incoming = (atExpiry.d - movement.shape(at: expiry - step).d) / step
        movement.retarget(to: short, spring: .morph, at: expiry)
        #expect(movement.shape(at: expiry) == atExpiry)
        let outgoing = (movement.shape(at: expiry + step).d - atExpiry.d) / step
        #expect(incoming > 1)
        #expect(abs(incoming - outgoing) <= 0.01 * incoming)
    }

    @Test func toastCueFadesOnceWithoutChangingTheShapeOrMask() throws {
        let layer = NotchHullLayer(metrics: metrics, at: 0)
        let target = NotchLayout.target(.compactCapture(hovered: false), metrics: metrics)
        layer.apply(target, spring: nil)
        let hullPath = layer.hull.path
        let maskPath = layer.mask.path
        #expect(layer.cue.opacity == 0)
        #expect(layer.cue.path == hullPath)

        layer.playCue()
        let animation = try #require(
            layer.cue.animation(forKey: NotchHullLayer.cueAnimationKey) as? CAKeyframeAnimation)
        #expect(animation.keyPath == "opacity")
        #expect((animation.values as? [NSNumber])?.map(\.doubleValue) == [0, 1, 1, 0])
        #expect(animation.isRemovedOnCompletion)
        #expect(abs(animation.duration - NotchHullLayer.cueDuration) < 1e-9)
        #expect(NotchHullLayer.cueDuration < 1.5)
        // The model value stays clear, so the cue is gone once the one pass ends; no shape or mask change.
        #expect(layer.cue.opacity == 0)
        #expect(layer.hull.path == hullPath)
        #expect(layer.mask.path == maskPath)
        #expect(layer.hull.animation(forKey: "path") == nil)
        // A neutral stroke, never gold, and drawn only below the housing.
        let stroke = try #require(layer.cue.strokeColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) })
        let channels = [stroke.redComponent, stroke.greenComponent, stroke.blueComponent]
        #expect(try #require(channels.max()) - #require(channels.min()) < 0.05)
        let clip = try #require((layer.cue.mask as? CAShapeLayer)?.path?.boundingBoxOfPath)
        #expect(clip.minY == metrics.h)

        layer.playCue(highContrast: true)
        #expect(layer.cue.animationKeys() == [NotchHullLayer.cueAnimationKey])
    }

    @Test func toastCueFollowsTheHullWhileItMoves() throws {
        let layer = NotchHullLayer(metrics: metrics, at: 0)
        layer.apply(NotchLayout.target(.compactCapture(hovered: false), metrics: metrics), spring: nil, at: 0)
        layer.playCue()
        layer.apply(NotchLayout.target(.dial(withText: true), metrics: metrics), spring: .unfold, at: 0)
        let hull = try #require(layer.hull.animation(forKey: "path") as? CAKeyframeAnimation)
        let cue = try #require(layer.cue.animation(forKey: "path") as? CAKeyframeAnimation)
        #expect((cue.values as? [CGPath]) == (hull.values as? [CGPath]))
        #expect(layer.cue.path == layer.hull.path)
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

    /// The word takes the place of the destination in wings that are wide enough for it (add-voice-commands D14).
    @Test func theCommandWordFitsItsWing() throws {
        try HaloFonts.registerBundledFonts()
        let word = NotchContentState(
            metrics: metrics, shape: .compactCapture(hovered: false, command: true),
            trailing: .text(FloatingBarModel.commandLabel))
        let wing = NotchLayout.target(word.shape, metrics: metrics).w - metrics.n / 2
        #expect(word.readyWingClearance + HaloTokens.Spacing.sm <= wing)
        // A dictation's wings would leave the word no air.
        let narrow = NotchLayout.target(.compactCapture(hovered: false), metrics: metrics).w - metrics.n / 2
        #expect(word.readyWingClearance + HaloTokens.Spacing.sm > narrow)
        // The dial has room for it as it is.
        let dial = NotchLayout.target(.capturingDial, metrics: metrics).w - metrics.n / 2
        #expect(word.readyWingClearance + HaloTokens.Spacing.sm <= dial)
    }
}
