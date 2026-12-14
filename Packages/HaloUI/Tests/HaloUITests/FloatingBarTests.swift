import AppKit
import Foundation
import QuartzCore
import Testing

@testable import HaloUI

@MainActor private final class LevelBox {
    var value: Double
    init(_ value: Double) { self.value = value }
}

@Suite @MainActor struct FloatingBarTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func ribbonIsAnHourglass() {
        let metrics = HourglassPath.metrics()
        let box = HourglassPath.ribbon().boundingBox
        #expect(metrics.ribbonHeight > 17.5)
        #expect(box.height > 17.5)
        #expect(metrics.lobeWidth > metrics.waistWidth * 2)
        #expect(metrics.centerlineMinY < 2)
        #expect(metrics.centerlineMaxY > 16)
        #expect(metrics.centerlineLength > 40)
        #expect(!HourglassPath.centerline().isEmpty)
    }

    @Test func loudnessFillsFromTheBottom() {
        #expect(FloatingBarReducer.fillFraction(-100) == 0)
        #expect(FloatingBarReducer.fillFraction(-60) == 0)
        #expect(FloatingBarReducer.fillFraction(-30) == 0.5)
        #expect(FloatingBarReducer.fillFraction(0) == 1)
        #expect(FloatingBarReducer.fillFraction(6) == 1)
        #expect(FloatingBarReducer.fillFraction(.nan) == 0)
        let loud = FloatingBarReducer.fillFraction(-12)
        #expect(loud > FloatingBarMotion.lowerLobeFraction)
    }

    @Test func motionConstantsMatchTheOwnerRevision() {
        #expect(FloatingBarMotion.writingDelay == 0.15)
        #expect(FloatingBarMotion.streakLoop == 1.4)
        #expect(FloatingBarMotion.readyTurn == 0.24)
        #expect(FloatingBarMotion.readyTurnRadians == .pi)
        #expect(FloatingBarMotion.pausedSettle == 0.18)
        #expect(FloatingBarMotion.reduceMotion == HaloTokens.Motion.reduceMotionFade)
        #expect(FloatingBarMotion.ghostOpacity == 0.25)
        #expect(FloatingBarMotion.loudnessFloorDBFS == -60)
        #expect(FloatingBarMotion.stoppedLevelDBFS == -100)
        #expect(FloatingBarMotion.lowerLobeFraction == 0.5)
        #expect(FloatingBarMotion.streakWidths.0 > FloatingBarMotion.streakWidths.1)
        #expect(FloatingBarMotion.streakWidths.1 > FloatingBarMotion.streakWidths.2)
        #expect(HaloTokens.Motion.liveAttack == 0.015)
        #expect(HaloTokens.Motion.liveRelease == 0.12)
    }

    @Test func listeningLabelDependsOnTheMode() {
        let held = step(.listening(labeled: false), level: -24)
        #expect(held.kind == .listening(labeled: false))
        #expect(held.visibleLabel == nil)
        #expect(held.accessibilityLabel == "Listening")
        #expect(held.showsPause(hovering: false) == false)
        #expect(held.showsPause(hovering: true))
        #expect(held.size == CGSize(width: 112, height: 36))

        let locked = step(.listening(labeled: true), level: -24)
        #expect(locked.visibleLabel == "Listening")
        #expect(locked.showsPause(hovering: false))
        #expect(locked.size == CGSize(width: 236, height: 36))
        #expect(locked.showsTimer(at: t0))
        #expect(held.showsTimer(at: t0) == false)
        #expect(held.showsTimer(at: t0.addingTimeInterval(5)))
    }

    @Test func writingWaitsThenLoopsWithoutMotionReduction() {
        var model = step(.listening(labeled: true), level: -12)
        let fill = model.fill
        model = FloatingBarReducer.step(model, input(.finalizing, level: -40, at: t0))
        #expect(model.kind == .listening(labeled: true))
        #expect(model.showStreak == false)
        #expect(model.fill == fill)
        model = FloatingBarReducer.step(model, input(.finalizing, level: -40, at: t0.addingTimeInterval(0.149)))
        #expect(model.showStreak == false)
        model = FloatingBarReducer.step(model, input(.finalizing, level: -40, at: t0.addingTimeInterval(0.15)))
        #expect(model.kind == .writing(labeled: true))
        #expect(model.showStreak)
        #expect(model.visibleLabel == "Writing")
        #expect(model.accessibilityLabel == "Writing")
        #expect(model.fill == fill)

        var quiet = step(.listening(labeled: false), level: -12)
        quiet = FloatingBarReducer.step(quiet, input(.finalizing, level: -12, reduceMotion: true, at: t0))
        quiet = FloatingBarReducer.step(
            quiet, input(.finalizing, level: -12, reduceMotion: true, at: t0.addingTimeInterval(0.15)))
        #expect(quiet.kind == .writing(labeled: false))
        #expect(quiet.showStreak == false)
        #expect(quiet.visibleLabel == nil)
    }

    @Test func readyFillsTheLowerLobe() {
        var model = step(.listening(labeled: true), level: -18)
        model = FloatingBarReducer.step(model, input(.inserted, level: -18, at: t0.addingTimeInterval(1)))
        #expect(model.kind == .ready(labeled: true))
        #expect(model.showStreak == false)
        #expect(model.fill == 0.5)
        #expect(model.visibleLabel == nil)
        #expect(model.accessibilityLabel == "Text inserted")
        #expect(model.size.width == 236)
    }

    @Test func pausedFreezesTheMeter() {
        var model = step(.listening(labeled: true), level: -18, at: t0)
        let fill = model.fill
        model = FloatingBarReducer.step(model, input(.paused, level: -3, at: t0.addingTimeInterval(2)))
        #expect(model.kind == .paused(labeled: true))
        #expect(model.fill == fill)
        #expect(model.frozenElapsed == 2)
        #expect(model.visibleLabel == "Paused")
        #expect(model.accessibilityLabel == "Dictation paused")
        #expect(model.pauseAccessibilityLabel == "Resume dictation")
        #expect(model.size == CGSize(width: 236, height: 36))
        #expect(model.showsTimer(at: t0.addingTimeInterval(9)))
        #expect(model.timerText(at: t0.addingTimeInterval(9)) == "0:02")

        model = FloatingBarReducer.step(
            model, input(.listening(labeled: true), level: -40, at: t0.addingTimeInterval(4)))
        #expect(model.frozenElapsed == nil)
        #expect(model.elapsed(at: t0.addingTimeInterval(4)) == 2)
    }

    @Test func idleHidesAndNoticesUseWords() {
        var model = step(.listening(labeled: false), level: -20)
        model = FloatingBarReducer.step(model, input(.idle, level: -20, at: t0))
        #expect(model.kind == .hidden)
        #expect(model.showStreak == false)

        let named = FloatingBarNotice.copiedInstead(appName: "Notes")
        #expect(named.message == "Couldn't type into Notes. Copied instead.")
        #expect(named.detail == "Press \u{2318}V to paste.")
        let generic = FloatingBarNotice.copiedInstead(appName: nil)
        #expect(generic.message == "Copied. Press \u{2318}V to paste.")
        #expect(generic.detail == nil)
        #expect(FloatingBarNotice.microphoneUnavailable.message == "Microphone unavailable.")
        #expect(FloatingBarNotice.transcriptionFailed.status == .problem)
        #expect(FloatingBarNotice.noTextField(saved: true).status == .info)
        let notice = FloatingBarReducer.step(model, input(.failed(.microphoneUnavailable), level: -80, at: t0))
        #expect(notice.kind == .notice(.microphoneUnavailable))
        #expect(notice.size == CGSize(width: 320, height: 56))
        #expect(notice.accessibilityLabel == "Microphone unavailable.")
    }

    /// add-dictation-history D13: the no-field notice says where the words went, and offers Open only when the
    /// dictation was kept.
    @Test func noTextFieldNamesWhereTheWordsWent() {
        let saved = FloatingBarNotice.noTextField(saved: true)
        #expect(saved.message == "No text field. Saved to Dictations.")
        #expect(saved.actionTitle == "Open")
        #expect(saved.status == .info)
        let copied = FloatingBarNotice.noTextField(saved: false)
        #expect(copied.message == "No text field. Copied instead.")
        #expect(copied.actionTitle == nil)
        #expect(FloatingBarNotice.microphoneUnavailable.actionTitle == nil)
        let model = FloatingBarReducer.step(.hidden, input(.failed(saved), level: -80, at: t0))
        #expect(model.kind == .notice(saved))
        #expect(model.accessibilityLabel == "No text field. Saved to Dictations.")
    }

    /// add-dictation-history D4: launch recovery's one notice, singular and plural, with Open.
    @Test func recoveredNoticeCountsAndOpens() {
        let one = FloatingBarNotice.recovered(count: 1)
        #expect(one.message == "Recovered 1 dictation.")
        #expect(one.actionTitle == "Open")
        #expect(one.status == .info)
        let three = FloatingBarNotice.recovered(count: 3)
        #expect(three.message == "Recovered 3 dictations.")
        #expect(three.actionTitle == "Open")
        #expect(three.detail == nil)
        for notice in [one, three, .noTextField(saved: true), .noTextField(saved: false)] {
            #expect(!notice.message.contains("\u{2014}"))
        }
    }

    /// add-personalization D12, D13, D17: what learning and Teach Halo did, each an info notice; learned offers Undo,
    /// the clipboard confirmation offers Add and Cancel, and the three Teach Halo hints have no action.
    @Test func personalizationNoticesSayWhatHaloLearned() {
        let aliased = FloatingBarNotice.learned(term: "Siobhan", alias: "Shivon")
        #expect(aliased.message == "Halo will write \u{201C}Siobhan\u{201D} for \u{201C}Shivon\u{201D}.")
        #expect(aliased.actionTitle == "Undo")
        #expect(aliased.cancelTitle == nil)
        let added = FloatingBarNotice.learned(term: "pgvector", alias: nil)
        #expect(added.message == "Added \u{201C}pgvector\u{201D} to your dictionary.")
        #expect(added.actionTitle == "Undo")
        let confirm = FloatingBarNotice.teachHaloConfirm(text: "Siobhan")
        #expect(confirm.message == "Add \u{201C}Siobhan\u{201D} to your dictionary?")
        #expect(confirm.actionTitle == "Add")
        #expect(confirm.cancelTitle == "Cancel")
        #expect(FloatingBarNotice.teachHaloNeedsSelection.message == "Select a word, then use Teach Halo.")
        #expect(FloatingBarNotice.teachHaloNeedsCopy.message == "Copy the word, then use Teach Halo.")
        #expect(
            FloatingBarNotice.teachHaloTooLong.message == "Teach Halo works on a word or a name, up to three words.")
        #expect(
            FloatingBarNotice.teachHaloKnown(term: "Siobhan").message
                == "\u{201C}Siobhan\u{201D} is already in your dictionary.")
        #expect(
            FloatingBarNotice.teachHaloLocked.message == "Halo's library is locked, so it can't add words right now.")
        #expect(FloatingBarNotice.teachHaloFailed.message == "Couldn't add that word to your dictionary.")
        #expect(FloatingBarNotice.teachHaloLocked.status == .attention)
        #expect(FloatingBarNotice.teachHaloFailed.status == .problem)
        // QA RES-2: a dictation whose words could not be written says so, and how to get them.
        #expect(
            FloatingBarNotice.notSaved(outOfSpace: true).message == "Your Mac is out of space. Not saved to Dictations."
        )
        #expect(FloatingBarNotice.notSaved(outOfSpace: false).message == "Couldn't save to Dictations.")
        #expect(FloatingBarNotice.notSaved(outOfSpace: true).detail == "Use Paste Last Transcript.")
        #expect(FloatingBarNotice.notSaved(outOfSpace: true).status == .problem)
        #expect(FloatingBarNotice.notSaved(outOfSpace: true).actionTitle == nil)
        for notice in [FloatingBarNotice.teachHaloKnown(term: "Siobhan"), .teachHaloLocked, .teachHaloFailed] {
            #expect(notice.actionTitle == nil)
            #expect(notice.cancelTitle == nil)
        }
        let hints: [FloatingBarNotice] = [
            .teachHaloNeedsSelection, .teachHaloNeedsCopy, .teachHaloTooLong, .teachHaloKnown(term: "Siobhan"),
        ]
        for notice in hints {
            #expect(notice.actionTitle == nil)
            #expect(notice.cancelTitle == nil)
        }
        for notice in hints + [aliased, added, confirm] {
            #expect(notice.status == .info)
            #expect(notice.detail == nil)
            #expect(!notice.message.contains("\u{2014}"))
        }
        #expect(aliased.actionHint != nil)
        #expect(confirm.actionHint != nil)
        let model = FloatingBarReducer.step(.hidden, input(.failed(aliased), level: -80, at: t0))
        #expect(model.kind == .notice(aliased))
        #expect(model.size == CGSize(width: 320, height: 56))
        #expect(model.accessibilityLabel == aliased.message)
    }

    @Test func hideLastsUntilTheNextSession() {
        var hide = FloatingBarHide()
        let first = UUID()
        let second = UUID()
        hide.hide(session: first)
        let stillFirst = hide.note(session: first)
        let stillIdle = hide.note(session: nil)
        let nextSession = hide.note(session: second)
        let staysShown = hide.note(session: second)
        #expect(stillFirst)
        #expect(stillIdle)
        #expect(nextSession == false)
        #expect(staysShown == false)

        hide.hide(session: nil)
        let hiddenIdle = hide.note(session: nil)
        let shownAgain = hide.note(session: second)
        #expect(hiddenIdle)
        #expect(shownAgain == false)
    }

    @Test func placementStaysInsideAndClearsAField() {
        let usable = CGRect(x: 0, y: 100, width: 1000, height: 800)
        let size = CGSize(width: 112, height: 36)
        let resting = FloatingBarFrame.frame(usable: usable, size: size, avoiding: nil)
        #expect(resting.minY == 112)
        #expect(resting.midX == 500)
        #expect(usable.contains(resting))

        let field = CGRect(x: 400, y: 100, width: 200, height: 80)
        let moved = FloatingBarFrame.frame(usable: usable, size: size, avoiding: field)
        #expect(moved.intersects(field) == false)
        #expect(moved.minY >= field.maxY)
        #expect(usable.contains(moved))

        let wall = CGRect(x: 0, y: 100, width: 1000, height: 700)
        let topped = FloatingBarFrame.frame(usable: usable, size: size, avoiding: wall)
        #expect(usable.contains(topped))
        #expect(topped.maxY <= usable.maxY)
        #expect(FloatingBarFrame.edgeMargin == 12)
    }

    @Test func timerTextPadsSeconds() {
        #expect(FloatingBarReducer.timerText(0) == "0:00")
        #expect(FloatingBarReducer.timerText(5) == "0:05")
        #expect(FloatingBarReducer.timerText(65) == "1:05")
    }

    @Test func writingHoldKeepsTheRibbonWhenCaptureStops() {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        let level = LevelBox(-12)
        view.level = { level.value }
        var model = FloatingBarReducer.step(
            .hidden,
            FloatingBarInput(kind: .listening(labeled: true), levelDBFS: level.value, reduceMotion: false, at: t0))
        view.apply(model)
        view.layout()
        let loud = ribbonFill(of: view)
        let full = FloatingBarReducer.fillFraction(-12)
        #expect(abs(loud - full) < 0.001)
        #expect(loud > FloatingBarMotion.lowerLobeFraction)

        level.value = -80
        view.layout()
        #expect(ribbonFill(of: view) == 0)

        level.value = -12
        view.layout()
        #expect(abs(ribbonFill(of: view) - full) < 0.001)

        level.value = FloatingBarMotion.stoppedLevelDBFS
        view.layout()
        #expect(abs(ribbonFill(of: view) - full) < 0.001)

        model = FloatingBarReducer.step(model, input(.finalizing, level: level.value, at: t0))
        #expect(model.kind == .listening(labeled: true))
        #expect(model.finalizingSince != nil)
        #expect(model.fill == full)
        view.apply(model)
        view.layout()
        #expect(abs(ribbonFill(of: view) - full) < 0.001)
    }

    @Test func pausedViewKeepsTheFrozenFill() {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        let level = LevelBox(-18)
        view.level = { level.value }
        var model = FloatingBarReducer.step(
            .hidden,
            FloatingBarInput(kind: .listening(labeled: true), levelDBFS: -18, reduceMotion: false, at: t0))
        view.apply(model)
        view.layout()
        let fill = ribbonFill(of: view)
        model = FloatingBarReducer.step(model, input(.paused, level: -3, at: t0.addingTimeInterval(1)))
        level.value = -3
        view.apply(model)
        view.layout()
        #expect(abs(ribbonFill(of: view) - fill) < 0.001)
        #expect(model.fill == fill)
    }

    @Test func readyTurnsTheRibbonWithoutTheFillMask() {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        view.level = { -12 }
        view.apply(
            FloatingBarModel(kind: .ready(labeled: true), fill: FloatingBarMotion.lowerLobeFraction, startedAt: t0))
        view.layout()
        let spinning = layers(in: view) { !CATransform3DIsIdentity($0.transform) }
        #expect(spinning.count == 2)
        for layer in spinning {
            let anim = layer.animation(forKey: "turn") as? CABasicAnimation
            #expect(anim?.keyPath == "transform")
            #expect(abs(atan2(layer.transform.m12, layer.transform.m11) - .pi) < 0.01)
        }
        let masked = layers(in: view) { $0.mask?.backgroundColor != nil }
        #expect(masked.count == 1)
        #expect(CATransform3DIsIdentity(masked[0].transform))
        #expect(rotatingAncestor(of: masked[0]) == false)
        #expect(abs(ribbonFill(of: view) - FloatingBarMotion.lowerLobeFraction) < 0.01)
    }

    @Test func liveRibbonUsesTheMatteTwoStop() {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        view.level = { -12 }
        view.apply(FloatingBarModel(kind: .listening(labeled: true), fill: 0.5, startedAt: t0))
        let gradients = layers(in: view).compactMap { $0 as? CAGradientLayer }
        #expect(gradients.count == 2)
        for gradient in gradients {
            #expect(gradient.startPoint == CGPoint(x: 0.5, y: 1))
            #expect(gradient.endPoint == CGPoint(x: 0.5, y: 0))
            let colors = gradient.colors as? [CGColor]
            #expect(colors?.count == 2)
            #expect(colors?.first?.components != colors?.last?.components)
        }
    }

    @Test func writingStreakAppearsAtFullWeight() {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        view.level = { -12 }
        var model = FloatingBarReducer.step(
            .hidden,
            FloatingBarInput(kind: .listening(labeled: true), levelDBFS: -12, reduceMotion: false, at: t0))
        model = FloatingBarReducer.step(model, input(.finalizing, level: -12, at: t0))
        model = FloatingBarReducer.step(model, input(.finalizing, level: -12, at: t0.addingTimeInterval(0.15)))
        #expect(model.showStreak)
        view.apply(model)
        let strokes = layers(in: view).compactMap { $0 as? CAShapeLayer }.filter { $0.animation(forKey: "dash") != nil }
        #expect(strokes.count == 3)
        #expect(strokes.allSatisfy { $0.opacity == 1 })
        #expect(strokes.map(\.lineWidth) == [2.4, 1.4, 0.7])
        for stroke in strokes {
            #expect(stroke.animation(forKey: "opacity") == nil)
            #expect(stroke.animation(forKey: "lineWidth") == nil)
        }
    }

    @Test func rehearsalDrawsGraphiteBorderAndOnGraphiteWithoutGold() {
        let rehearsal = HourglassPalette.rehearsal
        #expect(rehearsal.fill == [HaloTokens.Color.graphite, HaloTokens.Color.graphite])
        #expect(rehearsal.body == HaloTokens.Color.border)
        #expect(rehearsal.streak == HaloTokens.Color.onGraphite)
        let gold = [
            HaloTokens.Color.markLight, HaloTokens.Color.markShadow,
            HaloTokens.Color.goldInk, HaloTokens.Color.goldWash,
        ]
        #expect(!(rehearsal.fill + [rehearsal.body, rehearsal.streak]).contains { gold.contains($0) })
        #expect(HourglassPalette.of(rehearsal: true) == rehearsal)
        #expect(rehearsal.stillTint(for: .listening(labeled: false)) == HaloTokens.Color.graphite)
        #expect(rehearsal.stillTint(for: .ready(labeled: false)) == HaloTokens.Color.graphite)
        #expect(rehearsal.stillTint(for: .writing(labeled: false)) == HaloTokens.Color.border)
        #expect(rehearsal.stillTint(for: .paused(labeled: false)) == nil)
    }

    @Test func liveStyleIsUnchanged() {
        let live = HourglassPalette.live
        #expect(HourglassPalette.of(rehearsal: false) == live)
        #expect(live.fill == [HaloTokens.Color.markLight, HaloTokens.Color.markShadow])
        #expect(live.body == HaloTokens.Color.ink3)
        #expect(live.streak == HaloTokens.Color.markLight)
        #expect(live.stillTint(for: .listening(labeled: true)) == nil)
        #expect(live.stillTint(for: .writing(labeled: true)) == nil)
        #expect(HourglassMarkView(frame: .zero).rehearsal == false)
    }

    @Test func rehearsalViewTakesTheRehearsalColors() {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        view.appearance = NSAppearance(named: .aqua)
        view.level = { -12 }
        view.rehearsal = true
        view.apply(FloatingBarModel(kind: .listening(labeled: true), fill: 0.5, startedAt: t0))
        let gradients = layers(in: view).compactMap { $0 as? CAGradientLayer }
        #expect(gradients.count == 2)
        for gradient in gradients {
            let colors = (gradient.colors as? [CGColor]) ?? []
            #expect(colors.map(rgb) == [HaloTokens.Color.graphite.light, HaloTokens.Color.graphite.light])
        }
        view.apply(FloatingBarModel(kind: .writing(labeled: true), fill: 0.5, showStreak: true, startedAt: t0))
        let shapes = layers(in: view).compactMap { $0 as? CAShapeLayer }
        let body = shapes.compactMap(\.fillColor)
        #expect(body.map(rgb) == [HaloTokens.Color.border.light])
        let strokes = shapes.filter { $0.animation(forKey: "dash") != nil }
        #expect(strokes.count == 3)
        #expect(strokes.compactMap(\.strokeColor).allSatisfy { rgb($0) == HaloTokens.Color.onGraphite.light })
    }

    @Test(arguments: [
        NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ])
    func rehearsalStreakMeetsNonTextContrast(appearance: NSAppearance.Name) {
        let streak = IslandContrast.channels(HaloTokens.Color.onGraphite.value(for: appearance))
        let border = IslandContrast.channels(HaloTokens.Color.border.value(for: appearance))
        #expect(IslandContrast.ratio(streak, border) >= 3)
    }

    @Test(arguments: [
        (FloatingBarKind.listening(labeled: true), true),
        (.writing(labeled: false), false),
        (.paused(labeled: true), true),
        (.ready(labeled: true), true),
    ])
    func glyphsLoad(kind: FloatingBarKind, dark: Bool) throws {
        let image = try #require(FloatingBarGlyph.image(for: kind, dark: dark))
        #expect(image.representations.contains { String(describing: type(of: $0)).contains("SVG") })
        let other = try #require(FloatingBarGlyph.image(for: kind, dark: !dark))
        #expect(FloatingBarGlyph.name(for: kind, dark: dark) != FloatingBarGlyph.name(for: kind, dark: !dark))
        #expect(other.size.width > 0)
        #expect(FloatingBarGlyph.name(for: .notice(.microphoneUnavailable), dark: true) == nil)
    }

    private func rgb(_ color: CGColor) -> UInt32 {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
            let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil),
            let parts = converted.components, parts.count >= 3
        else { return .max }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((value * 255).rounded()) }
        return byte(parts[0]) << 16 | byte(parts[1]) << 8 | byte(parts[2])
    }

    private func ribbonFill(of view: NSView) -> CGFloat {
        guard let mask = layers(in: view, where: { $0.mask?.backgroundColor != nil }).first?.mask else { return -1 }
        return mask.bounds.height / HourglassSamples.canvas
    }

    private func rotatingAncestor(of layer: CALayer) -> Bool {
        var current = layer.superlayer
        while let next = current {
            if !CATransform3DIsIdentity(next.transform) { return true }
            current = next.superlayer
        }
        return false
    }

    private func layers(in view: NSView, where match: (CALayer) -> Bool = { _ in true }) -> [CALayer] {
        var found: [CALayer] = []
        func walk(_ layer: CALayer) {
            if match(layer) { found.append(layer) }
            layer.sublayers?.forEach(walk)
        }
        if let root = view.layer { walk(root) }
        return found
    }

    // MARK: Meeting mode (add-meeting-capture D15)

    @Test func meetingTimerReadsHoursMinutesAndSeconds() {
        let state = MeetingBarState.recording(elapsed: 3_723.6, level: -30)
        #expect(state.timerText == "1:02:03")
        #expect(MeetingBarState.paused(elapsed: 724).timerText == "0:12:04")
        let model = FloatingBarReducer.meeting(.hidden, state, reduceMotion: false)
        #expect(model.size == CGSize(width: 300, height: 36))
        #expect(model.visibleLabel == "Recording")
        #expect(model.accessibilityLabel == "Recording meeting")
        #expect(model.pauseAccessibilityLabel == "Pause recording")
        #expect(MeetingBarState.stopAccessibilityLabel == "Stop recording")
        #expect(!model.showsTimer(at: t0))
        #expect(!model.showsHide(hovering: true))
    }

    @Test func meetingFillIsTheDictationFillForTheSameLevel() {
        // -24 dBFS fills 0.6 of the ribbon.
        let meeting = FloatingBarReducer.meeting(.hidden, .recording(elapsed: 5, level: -24), reduceMotion: false)
        let dictation = step(.listening(labeled: true), level: -24)
        #expect(abs(meeting.fill - 0.6) < 0.000_001)
        #expect(meeting.fill == dictation.fill)
        #expect(meeting.kind.glyphKind == dictation.kind)
        #expect(FloatingBarGlyph.name(for: meeting.kind, dark: true) == "halo-listening")

        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        let level = LevelBox(-24)
        view.level = { level.value }
        view.apply(meeting)
        view.layout()
        #expect(abs(ribbonFill(of: view) - 0.6) < 0.001)
        level.value = -12
        view.layout()
        #expect(abs(ribbonFill(of: view) - FloatingBarReducer.fillFraction(-12)) < 0.001)
    }

    @Test func pausedMeetingFreezesTheGlyphInInkThree() {
        let view = HourglassMarkView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        let level = LevelBox(-24)
        view.level = { level.value }
        var model = FloatingBarReducer.meeting(.hidden, .recording(elapsed: 60, level: -24), reduceMotion: false)
        view.apply(model)
        view.layout()
        let fill = ribbonFill(of: view)
        model = FloatingBarReducer.meeting(model, .paused(elapsed: 61), reduceMotion: false)
        level.value = -3
        view.apply(model)
        view.layout()
        #expect(abs(ribbonFill(of: view) - fill) < 0.001)
        #expect(model.fill == fill)
        #expect(model.visibleLabel == "Paused")
        #expect(model.accessibilityLabel == "Meeting paused")
        #expect(model.pauseAccessibilityLabel == "Resume recording")
        #expect(MeetingBarState.paused(elapsed: 61).dotToken == HaloTokens.Color.ink3)
        #expect(model.kind.glyphKind == .paused(labeled: true))
        #expect(FloatingBarGlyph.name(for: model.kind, dark: false) == "halo-paused-on-light")
    }

    @Test func recordingDotIsTheGoldListeningTokenAndNeverMoves() {
        let tokens = [
            MeetingBarState.recording(elapsed: 0, level: -60), .recording(elapsed: 1, level: -6),
            .recording(elapsed: 3_600, level: 0),
        ].map(\.dotToken)
        #expect(tokens.allSatisfy { $0 == HaloTokens.Color.goldInk })
        #expect(MeetingBarState.dotSize == 8)
        // No dot state depends on time or level, so nothing about it can pulse.
        #expect(Set(tokens.map(\.light)).count == 1)
    }

    @Test func everyMeetingNoticeHasItsTextAndButtons() {
        let cases: [(MeetingNotice, String, [MeetingNoticeAction])] = [
            (.offer(appName: "Zoom"), "Zoom is using your mic.", [.record, .notNow]),
            (.stopped(.callEnded, nobodySpoke: false), "Recording stopped: the call ended.", [.resume]),
            (
                .stopped(.calendarEnded, nobodySpoke: false), "Recording stopped: the calendar event ended.",
                [.resume]
            ),
            (.stopped(.silence, nobodySpoke: false), "Recording stopped: 15 minutes without speech.", [.resume]),
            (.stopped(.silence, nobodySpoke: true), "Recording stopped: no one spoke.", [.resume, .delete]),
            (.stopped(.sleep, nobodySpoke: false), "Recording stopped: your Mac went to sleep.", [.resume]),
            (.stopped(.diskFull, nobodySpoke: false), "Recording stopped: your Mac is almost out of space.", [.open]),
            (.stopped(.saveFailed, nobodySpoke: false), "Recording stopped: Halo couldn't save the audio.", [.open]),
            (.othersSilent, "Halo can't hear the call.", [.openSettings]),
            (.othersUnavailable, "Halo lost the call audio. Your side is still recording.", []),
            (.consentReminder, "Let everyone know you're recording.", [.copyMessage]),
            (.recovered(count: 1), "Recovered 1 meeting.", [.open]),
            (.recovered(count: 2), "Recovered 2 meetings.", [.open]),
            (.diskLow(freeBytes: 1_560_000_000), "Only 1.5 GB free. Halo stops recording at 1 GB.", []),
            (.diskTooLow, "Not enough space to record. Free up space and try again.", []),
            (.presentingHint(chord: "\u{2325}\u{2318}H"), "Presenting? \u{2325}\u{2318}H hides this bar.", []),
            (.presentingHint(chord: nil), "Presenting? Hide this bar from the Halo menu.", []),
        ]
        for (notice, text, actions) in cases {
            #expect(notice.message == text)
            #expect(notice.actions == actions)
            let model = FloatingBarModel(kind: .notice(.meeting(notice)))
            #expect(model.size == FloatingBarFrame.meetingNoticeSize)
            #expect(FloatingBarNotice.meeting(notice).message == text)
            #expect(FloatingBarNotice.meeting(notice).actionTitle == nil)
            #expect(!text.contains("\u{2014}"))
            #expect(notice.showsRecordingDot == (notice == .consentReminder))
        }
        let all: [MeetingNoticeAction] = [.record, .notNow, .resume, .delete, .open, .openSettings, .copyMessage]
        #expect(
            all.map(\.rawValue) == ["Record", "Not now", "Resume", "Delete", "Open", "Open Settings", "Copy Message"])
        #expect(MeetingNotice.offer(appName: "Zoom").duration == 20)
        #expect(MeetingNotice.consentReminder.duration == 6)
        #expect(MeetingNotice.stopped(.callEnded, nobodySpoke: false).duration == 120)
        #expect(MeetingNotice.othersSilent.status == .problem)
    }

    @Test func consentReminderCarriesTheDotAndRecording() {
        let notice = MeetingNotice.consentReminder
        #expect(notice.showsRecordingDot)
        #expect(notice.accessibilityLabel == "Recording. Let everyone know you're recording.")
        #expect(MeetingNotice.consentMessage == "I'm recording this call on my Mac for my notes.")
        #expect(!MeetingNotice.offer(appName: "Zoom").showsRecordingDot)
        #expect(MeetingNotice.offer(appName: "Zoom").accessibilityLabel == "Zoom is using your mic.")
    }

    private func step(
        _ kind: FloatingBarInput.Kind, level: Double, at date: Date? = nil, reduceMotion: Bool = false
    ) -> FloatingBarModel {
        FloatingBarReducer.step(.hidden, input(kind, level: level, reduceMotion: reduceMotion, at: date ?? t0))
    }

    private func input(
        _ kind: FloatingBarInput.Kind, level: Double, reduceMotion: Bool = false, at date: Date
    ) -> FloatingBarInput {
        FloatingBarInput(kind: kind, levelDBFS: level, reduceMotion: reduceMotion, at: date)
    }
}
