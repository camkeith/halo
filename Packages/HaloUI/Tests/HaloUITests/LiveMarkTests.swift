import AppKit
import QuartzCore
import SwiftUI
import Testing

@testable import HaloUI

/// The shared live mark at the plate's ribbon height: scaling, the failed still, the Reduce Motion stills,
/// sampling only while listening, plate alignment and the forced colour scheme.
@Suite @MainActor struct LiveMarkTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let plate = HaloBrand.plateMarkRibbonHeight

    // MARK: Ribbon height (task 2.1)

    @Test func plateBoxIsCentred() {
        let view = plateView()
        #expect(close(view.host.frame, CGRect(x: 10.5, y: 10.5, width: 75, height: 75)))
    }

    @Test func ribbonPathScales() throws {
        let view = plateView()
        let path = try #require(view.ink.path)
        let expected = 75 * HourglassPath.metrics().ribbonHeight / 18
        #expect(abs(path.boundingBoxOfPath.height - expected) < 0.5)
    }

    @Test func listeningMaskSpansThePlateRibbon() {
        let view = plateView(level: -12)
        defer { view.apply(.hidden) }
        view.apply(model(.listening(labeled: false), level: -12))
        #expect(view.levelMask.bounds == CGRect(x: 0, y: 0, width: 75, height: 75))
        #expect(abs(view.fillHeight - FloatingBarReducer.fillFraction(-12) * 75) < 0.01)
    }

    @Test func thickSilhouetteNeedsAWiderStreak() {
        #expect(FloatingBarMotion.streakWidths.0 > HourglassPath.ribbonCoverWidth)
        #expect(HourglassPath.silhouetteCoverWidth > FloatingBarMotion.streakWidths.0)
        #expect(HourglassPath.writingStreakGrowth > 1)
    }

    @Test func plateStreakCoversTheLobeAndTapers() {
        let view = plateView()
        view.apply(FloatingBarModel(kind: .writing(labeled: false), showStreak: true, startedAt: t0))
        let k: CGFloat = 75 / 18
        let growth = HourglassPath.writingStreakGrowth
        let widths = view.streaks.map(\.lineWidth)
        let head = 2.4 * k * growth
        let tail = 0.7 * k * growth
        #expect(widths.count > 3)
        #expect(abs((widths.first ?? 0) - head) < 0.01)
        #expect(abs((widths.last ?? 0) - tail) < 0.01)
        #expect((widths.first ?? 0) > HourglassPath.silhouetteCoverWidth * k)
        #expect((widths.last ?? 0) < HourglassPath.silhouetteCoverWidth * k)
        for pair in zip(widths, widths.dropFirst()) {
            #expect(pair.0 > pair.1)
            #expect(pair.0 - pair.1 <= 1.001)
        }
        let length = HourglassPath.metrics().centerlineLength * k
        #expect(abs((view.streaks.first?.lineDashPhase ?? -1) - 0) < 0.001)
        #expect(abs((view.streaks.last?.lineDashPhase ?? 0) - length * 0.16 * 0.55) < 0.01)
        let mark = color(HaloTokens.Color.markLight, for: view)
        for stroke in view.streaks {
            #expect(stroke.shadowOpacity == 0)
            #expect(stroke.shadowRadius == 0)
            #expect(stroke.lineCap == .round)
            #expect(stroke.strokeColor == mark)
            #expect(stroke.animation(forKey: "dash") != nil)
        }
    }

    @Test func streakStaysThinAt32Points() {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 48, height: 48))
        view.ribbonHeight = HourglassMarkView.silhouetteAbove
        view.apply(FloatingBarModel(kind: .writing(labeled: false), showStreak: true, startedAt: t0))
        let k = HourglassMarkView.silhouetteAbove / 18
        #expect(view.streaks.count == 3)
        #expect(abs(view.streaks[0].lineWidth - 2.4 * k) < 0.0001)
        #expect(abs(view.streaks[1].lineWidth - 1.4 * k) < 0.0001)
        #expect(abs(view.streaks[2].lineWidth - 0.7 * k) < 0.0001)
    }

    @Test func defaultHeightKeepsTheBarsNumbers() throws {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        view.level = { -12 }
        #expect(view.ribbonHeight == 18)
        #expect(try #require(view.ink.path).boundingBox == HourglassPath.ribbon().boundingBox)
        view.apply(model(.listening(labeled: true), level: -12))
        #expect(close(view.host.frame, CGRect(x: 5, y: 5, width: 18, height: 18)))
        #expect(view.levelMask.bounds == CGRect(x: 0, y: 0, width: 18, height: 18))
        #expect(abs(view.fillHeight - FloatingBarReducer.fillFraction(-12) * 18) < 0.0001)
        view.apply(FloatingBarModel(kind: .writing(labeled: true), showStreak: true, startedAt: t0))
        #expect(view.streaks.map(\.lineWidth) == [2.4, 1.4, 0.7])
    }

    // MARK: The failed still (task 2.2)

    @Test func failedAttemptShowsNoGold() {
        let view = plateView(level: -12)
        view.apply(model(.listening(labeled: false), level: -12))
        view.apply(FloatingBarModel(kind: .notice(NoticeCatalog.d11())))
        #expect(view.ghost.opacity == 0)
        #expect(view.gold.opacity == 0)
        #expect(view.ink.opacity == 1)
        #expect(view.streaks.allSatisfy { $0.animation(forKey: "dash") == nil })
        #expect(view.isSampling == false)
    }

    // MARK: Reduce Motion and the one-turn rule (task 2.3)

    @Test func reducedListeningStepsWithoutAnimation() {
        let level = LevelBox(-24)
        let view = plateView(level: level)
        defer { view.apply(.hidden) }
        view.apply(model(.listening(labeled: false), level: -24, reduceMotion: true))
        view.layout()
        #expect(abs(view.fillHeight - FloatingBarReducer.fillFraction(-24) * 75) < 0.01)
        level.value = -8
        view.layout()
        #expect(abs(view.fillHeight - FloatingBarReducer.fillFraction(-8) * 75) < 0.01)
        #expect((view.levelMask.animationKeys() ?? []).isEmpty)
        #expect(view.isSampling)
    }

    @Test func reducedFinalizingHoldsTheSampledFill() {
        let level = LevelBox(-24)
        let view = plateView(level: level)
        var listening = model(.listening(labeled: false), level: -24, reduceMotion: true)
        view.apply(listening)
        view.layout()
        level.value = FloatingBarMotion.stoppedLevelDBFS
        listening.finalizingSince = t0
        view.apply(listening)
        view.layout()
        #expect(abs(view.fillHeight - FloatingBarReducer.fillFraction(-24) * 75) < 0.01)
    }

    @Test func reducedWritingIsTheGoldRibbon() {
        let view = plateView(level: -12)
        view.apply(model(.listening(labeled: false), level: -12, reduceMotion: true))
        view.apply(FloatingBarModel(kind: .writing(labeled: false), reduceMotion: true, startedAt: t0))
        #expect(view.gold.opacity == 1)
        #expect(view.fillHeight == 75)
        #expect(view.ghost.opacity == 0)
        #expect(view.ink.opacity == 0)
        #expect(view.streaks.allSatisfy { $0.animation(forKey: "dash") == nil })
        #expect(view.isSampling == false)
    }

    @Test func reducedWritingDiffersFromFailed() {
        let writing = plateView()
        writing.apply(FloatingBarModel(kind: .writing(labeled: false), reduceMotion: true, startedAt: t0))
        let failed = plateView()
        failed.apply(FloatingBarModel(kind: .notice(NoticeCatalog.d11()), reduceMotion: true))
        #expect(writing.gold.opacity == 1)
        #expect(failed.gold.opacity == 0)
    }

    @Test func reducedReadyDoesNotTurn() {
        let view = plateView(level: -12)
        view.apply(model(.listening(labeled: false), level: -12, reduceMotion: true))
        view.apply(
            FloatingBarModel(
                kind: .ready(labeled: false), fill: FloatingBarMotion.lowerLobeFraction, reduceMotion: true,
                startedAt: t0))
        #expect(layers(in: view).allSatisfy { $0.animation(forKey: "turn") == nil })
        #expect(layers(in: view).allSatisfy { CATransform3DIsIdentity($0.transform) })
        #expect(abs(view.fillHeight - FloatingBarMotion.lowerLobeFraction * 75) < 0.01)
    }

    @Test func reducedPausedHasNoFade() {
        let view = plateView(level: -18)
        view.apply(model(.listening(labeled: false), level: -18, reduceMotion: true))
        view.apply(FloatingBarModel(kind: .paused(labeled: false), reduceMotion: true, startedAt: t0))
        for gradient in [view.ghost, view.gold] {
            #expect(gradient.animation(forKey: "colors") == nil)
            #expect(gradient.animation(forKey: "opacity") == nil)
        }
        let ink = inkColor(for: view)
        #expect((view.gold.colors as? [CGColor]) == [ink, ink])
        #expect(abs(view.fillHeight - FloatingBarReducer.fillFraction(-18) * 75) < 0.01)
    }

    /// A view built while paused (a Reduce Motion change mid-pause, the family window) shows the frozen meter.
    @Test(arguments: [false, true])
    func newPausedViewShowsTheFrozenFill(reduceMotion: Bool) {
        let view = plateView()
        view.apply(
            FloatingBarModel(kind: .paused(labeled: false), fill: 0.4, reduceMotion: reduceMotion, startedAt: t0))
        #expect(abs(view.fillHeight - 0.4 * 75) < 0.01)
    }

    @Test(arguments: [false, true])
    func onlyListeningSamples(reduceMotion: Bool) {
        let others: [FloatingBarModel] = [
            FloatingBarModel(
                kind: .writing(labeled: false), showStreak: true, reduceMotion: reduceMotion, startedAt: t0),
            FloatingBarModel(
                kind: .ready(labeled: false), fill: FloatingBarMotion.lowerLobeFraction, reduceMotion: reduceMotion,
                startedAt: t0),
            FloatingBarModel(kind: .paused(labeled: false), reduceMotion: reduceMotion, startedAt: t0),
            FloatingBarModel(kind: .notice(NoticeCatalog.d11()), reduceMotion: reduceMotion),
        ]
        for other in others {
            let view = plateView(level: -12)
            view.apply(model(.listening(labeled: false), level: -12, reduceMotion: reduceMotion))
            #expect(view.isSampling)
            view.apply(other)
            #expect(view.isSampling == false, "\(other.kind)")
        }
    }

    @Test func readyTwiceTurnsOnce() throws {
        let view = plateView(level: -12)
        let ready = FloatingBarModel(
            kind: .ready(labeled: false), fill: FloatingBarMotion.lowerLobeFraction, startedAt: t0)
        view.apply(ready)
        let first = try #require(view.turn.animation(forKey: "turn"))
        view.apply(ready)
        let second = try #require(view.turn.animation(forKey: "turn"))
        #expect(first === second)
        #expect((view.turn.animationKeys() ?? []).filter { $0 == "turn" }.count == 1)
    }

    @Test(arguments: [false, true])
    func rerenderingThePlateResultDoesNotTurnAgain(reduceMotion: Bool) throws {
        var state = OnboardingViewState(
            currentStep: .tryIt, numberedSteps: [.tryIt], typingListName: "Accessibility", appName: "Halo")
        state.tryPhase = .result(text: "Hello", hallmark: "h", caption: nil)
        state.level = -24
        let actions = OnboardingActions()
        // SwiftUI's public Reduce Motion value is read-only. Set its backing value only in this fixture's view tree
        // so the same test exercises both renditions independently of the runner's accessibility preferences.
        func plateRoot(_ state: OnboardingViewState) -> some View {
            PlateView(state: state, actions: actions)
                .environment(\._accessibilityReduceMotion, reduceMotion)
        }
        let hosting = NSHostingView(rootView: plateRoot(state))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 640), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        let mark = try #require(find(HourglassMarkView.self, in: hosting))
        #expect(mark.level?() == -24)
        #expect(abs(mark.fillHeight - FloatingBarMotion.lowerLobeFraction * plate) < 0.01)
        // The turn animation is retained on completion, so comparing it needs no timing control.
        let turn = mark.turn.animation(forKey: "turn")
        if reduceMotion {
            #expect(turn == nil)
            #expect(CATransform3DIsIdentity(mark.turn.transform))
        } else {
            try #require(turn != nil)
        }

        state.level = -18
        hosting.rootView = plateRoot(state)
        hosting.layoutSubtreeIfNeeded()
        let updated = try #require(find(HourglassMarkView.self, in: hosting))
        #expect(updated.level?() == -18, "The representable received the new input")
        #expect(updated === mark)
        #expect(updated.turn.animation(forKey: "turn") === turn)
    }

    // MARK: Plate alignment (task 2.4)

    @Test func liveRibbonCoversTheGlossyRibbon() throws {
        let glossy = try #require(glossyInkBox())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 96, height: 96), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 96, height: 96))
        window.contentView = container
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 96, height: 96))
        view.ribbonHeight = plate
        container.addSubview(view)
        container.layoutSubtreeIfNeeded()
        view.layout()
        let root = try #require(view.layer)
        let path = try #require(view.ink.path)
        let box = view.ink.convert(path.boundingBoxOfPath, to: root)
        let live = CGRect(x: box.minX, y: root.bounds.height - box.maxY, width: box.width, height: box.height)
        #expect(abs(live.minX - glossy.minX) <= 1, "left \(live.minX) vs \(glossy.minX)")
        #expect(abs(live.maxX - glossy.maxX) <= 1, "right \(live.maxX) vs \(glossy.maxX)")
        #expect(abs(live.minY - glossy.minY) <= 1, "top \(live.minY) vs \(glossy.minY)")
        #expect(abs(live.maxY - glossy.maxY) <= 1, "bottom \(live.maxY) vs \(glossy.maxY)")
    }

    /// The plate's live ribbon has the glossy mark's weight, not only its box: the two cover the same pixels.
    @Test func liveRibbonHasTheGlossyWeight() throws {
        let image = try #require(HaloBrand.glossyMark)
        let glossy = try #require(coverage { _ in image.draw(in: NSRect(x: 0, y: 0, width: 96, height: 96)) })
        let view = plateView()
        let path = try #require(view.ink.path)
        let origin = view.host.frame.origin
        let live = try #require(
            coverage { context in
                context.translateBy(x: origin.x, y: origin.y)
                context.addPath(path)
                context.fillPath()
            })
        let both = zip(glossy, live).filter { $0 && $1 }.count
        let either = zip(glossy, live).filter { $0 || $1 }.count
        let overlap = Double(both) / Double(max(either, 1))
        #expect(overlap > 0.95, "overlap \(overlap)")
    }

    @Test func barHeightKeepsTheSampledRibbon() throws {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        #expect(try #require(view.ink.path) == HourglassPath.ribbon())
        let silhouette = try #require(HourglassPath.silhouette())
        #expect(abs(silhouette.boundingBoxOfPath.height - 18) < 0.001)
        #expect(abs(silhouette.boundingBoxOfPath.midX - 9) < 0.001)
    }

    @Test func silhouetteReusesTheParsedPath() throws {
        let first = try #require(HourglassPath.silhouette())
        let second = try #require(HourglassPath.silhouette())
        #expect(first === second)
    }

    // MARK: Rendition and colour scheme (task 2.5)

    @Test func renditionChoosesByHeight() {
        #expect(LiveMarkView.rendition(ribbonHeight: 18, reduceMotion: true) == .glyphStills)
        #expect(LiveMarkView.rendition(ribbonHeight: 24, reduceMotion: true) == .reduced)
        #expect(LiveMarkView.rendition(ribbonHeight: 75, reduceMotion: true) == .reduced)
        for height: CGFloat in [18, 24, 75] {
            #expect(LiveMarkView.rendition(ribbonHeight: height, reduceMotion: false) == .live)
        }
    }

    @Test func forcedDarkUsesLyditeColours() throws {
        let ready = FloatingBarModel(kind: .ready(labeled: false), startedAt: t0)
        let hosting = NSHostingView(
            rootView: LiveMarkView(
                model: ready, level: { FloatingBarMotion.stoppedLevelDBFS }, ribbonHeight: plate
            )
            .frame(width: 96, height: 96)
            .environment(\.colorScheme, .dark))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 96, height: 96), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 96, height: 96)
        hosting.layoutSubtreeIfNeeded()
        let mark = try #require(find(HourglassMarkView.self, in: hosting))
        let dark = resolved(HaloTokens.Color.ink3, in: .darkAqua)
        let light = resolved(HaloTokens.Color.ink3, in: .aqua)
        #expect(dark != light)
        #expect(mark.ink.fillColor == dark)
        let goldTokens = [HaloTokens.Color.markLight, HaloTokens.Color.markShadow]
        let darkGold = try goldTokens.map { try #require(resolved($0, in: .darkAqua)) }
        let lightGold = try goldTokens.map { try #require(resolved($0, in: .aqua)) }
        #expect(darkGold != lightGold)
        #expect(mark.gold.opacity == 1)
        #expect((mark.gold.colors as? [CGColor]) == darkGold)
    }

    // MARK: Helpers

    private func plateView(level: Double = -12) -> HourglassMarkView {
        plateView(level: LevelBox(level))
    }

    private func plateView(level: LevelBox) -> HourglassMarkView {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 96, height: 96))
        view.ribbonHeight = plate
        view.level = { level.value }
        return view
    }

    private func model(
        _ kind: FloatingBarInput.Kind, level: Double, reduceMotion: Bool = false
    ) -> FloatingBarModel {
        FloatingBarReducer.step(
            .hidden, FloatingBarInput(kind: kind, levelDBFS: level, reduceMotion: reduceMotion, at: t0))
    }

    private func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.001 && abs(a.minY - b.minY) < 0.001 && abs(a.width - b.width) < 0.001
            && abs(a.height - b.height) < 0.001
    }

    private func inkColor(for view: NSView) -> CGColor {
        color(HaloTokens.Color.ink3, for: view)
    }

    private func color(_ token: ColorToken, for view: NSView) -> CGColor {
        var color = token.nsColor.cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            color = token.nsColor.cgColor
        }
        return color
    }

    private func resolved(_ token: ColorToken, in name: NSAppearance.Name) -> CGColor? {
        guard let appearance = NSAppearance(named: name) else { return nil }
        var color: CGColor?
        appearance.performAsCurrentDrawingAppearance {
            color = token.nsColor.cgColor
        }
        return color
    }

    private func layers(in view: NSView) -> [CALayer] {
        var found: [CALayer] = []
        func walk(_ layer: CALayer) {
            found.append(layer)
            layer.sublayers?.forEach(walk)
        }
        if let root = view.layer { walk(root) }
        return found
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = find(type, in: child) { return match }
        }
        return nil
    }

    /// Which pixels have alpha above one half after `draw` paints a 96 pt frame at 4x.
    private func coverage(_ draw: (CGContext) -> Void) -> [Bool]? {
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 384, pixelsHigh: 384, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = NSSize(width: 96, height: 96)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw(context.cgContext)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.bitmapData else { return nil }
        let row = rep.bytesPerRow
        return (0..<(384 * 384)).map { data[($0 / 384) * row + ($0 % 384) * 4 + 3] > 127 }
    }

    /// The glossy mark's ink box in a 96 pt frame drawn at 4x, top-left origin, in points.
    private func glossyInkBox() -> CGRect? {
        guard let image = HaloBrand.glossyMark,
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 384, pixelsHigh: 384, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = NSSize(width: 96, height: 96)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 96, height: 96))
        NSGraphicsContext.restoreGraphicsState()
        var minX = Int.max
        var minY = Int.max
        var maxX = -1
        var maxY = -1
        for y in 0..<384 {
            for x in 0..<384 where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(
            x: CGFloat(minX) / 4, y: CGFloat(minY) / 4, width: CGFloat(maxX - minX + 1) / 4,
            height: CGFloat(maxY - minY + 1) / 4)
    }
}

@MainActor private final class LevelBox {
    var value: Double
    init(_ value: Double) { self.value = value }
}
