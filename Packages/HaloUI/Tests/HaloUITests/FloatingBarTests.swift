import AppKit
import Foundation
import HaloCore
import QuartzCore
import SwiftUI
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
        #expect(held.size == CGSize(width: 124, height: 36))

        let locked = step(.listening(labeled: true), level: -24)
        #expect(locked.visibleLabel == "Listening")
        #expect(locked.showsPause(hovering: false))
        #expect(locked.size == CGSize(width: 248, height: 36))
        #expect(locked.showsTimer(at: t0))
        #expect(held.showsTimer(at: t0) == false)
        #expect(held.showsTimer(at: t0.addingTimeInterval(5)))
    }

    /// A voice command says its one word in a bar that fits it, and cannot pause (add-voice-commands D14).
    @Test func aCommandIsNamedWhileListeningAndWriting() throws {
        try HaloFonts.registerBundledFonts()
        func step(_ model: FloatingBarModel, _ kind: FloatingBarInput.Kind, after: TimeInterval, command: Bool = true)
            -> FloatingBarModel
        {
            FloatingBarReducer.step(
                model,
                FloatingBarInput(
                    kind: kind, levelDBFS: -24, reduceMotion: false, at: t0.addingTimeInterval(after), command: command)
            )
        }
        let dictation = step(.hidden, .listening(labeled: false), after: 0, command: false)
        #expect(dictation.visibleLabel == nil && dictation.size.width == 124)
        // Control joins.
        let listening = step(dictation, .listening(labeled: false), after: 0.4)
        #expect(listening.visibleLabel == "Command")
        #expect(listening.accessibilityLabel == "Listening for a command")
        #expect(listening.size == CGSize(width: 180, height: 36))
        #expect(!listening.showsPause(hovering: true) && listening.showsHide(hovering: true))
        var writing = step(listening, .finalizing, after: 2)
        #expect(writing.visibleLabel == "Command" && writing.size == listening.size)
        writing = step(writing, .finalizing, after: 2.2)
        #expect(writing.kind == .writing(labeled: false) && writing.visibleLabel == "Command")
        #expect(writing.accessibilityLabel == "Recognizing your command")
        // The panel is the surface now.
        let idle = step(writing, .idle, after: 3, command: false)
        #expect(idle.kind == .hidden && !idle.command)
        // The mark, the word, the timer and their gaps fit.
        let word = HaloFonts.nsFont(HaloTokens.Typography.label, size: HaloTokens.Typography.label.size)
        let timer = HaloFonts.nsFont(HaloTokens.Typography.monoTimer, size: HaloTokens.Typography.monoTimer.size)
        let width =
            FloatingBarFrame.wellSize.width + ("Command" as NSString).size(withAttributes: [.font: word]).width
            + max(28, ("12:34" as NSString).size(withAttributes: [.font: timer]).width + HaloTokens.Spacing.xs)
        #expect(width + 3 * HaloTokens.Spacing.sm + 2 * HaloTokens.Spacing.xs <= FloatingBarFrame.commandWidth)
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

    @Test func writingSaysWhyAfterAMacOSUpdateOnlyAfterOneSecond() {
        var model = step(.listening(labeled: false), level: -12)
        model = FloatingBarReducer.step(model, input(.finalizing, level: -40, at: t0, gettingReady: true))
        model = FloatingBarReducer.step(
            model, input(.finalizing, level: -40, at: t0.addingTimeInterval(0.5), gettingReady: true))
        #expect(model.kind == .writing(labeled: false))
        #expect(model.writingNote == nil)
        #expect(model.visibleLabel == nil)
        #expect(model.size.width == FloatingBarFrame.narrowWidth)
        model = FloatingBarReducer.step(
            model, input(.finalizing, level: -40, at: t0.addingTimeInterval(1), gettingReady: true))
        #expect(model.writingNote == .afterMacOSUpdate)
        #expect(model.visibleLabel == "Getting ready after the macOS update")
        #expect(model.accessibilityLabel == "Writing. Getting ready after the macOS update")
        #expect(model.size == CGSize(width: FloatingBarFrame.noticeSize.width, height: FloatingBarFrame.barHeight))
        #expect(!model.usesNarrowWidth)
        model = FloatingBarReducer.step(model, input(.inserted, level: -40, at: t0.addingTimeInterval(1.2)))
        #expect(model.writingNote == nil)
        #expect(model.accessibilityLabel == "Text inserted")
    }

    @Test func writingStaysQuietWithoutTheRecompile() {
        var model = step(.listening(labeled: true), level: -12)
        model = FloatingBarReducer.step(model, input(.finalizing, level: -40, at: t0))
        model = FloatingBarReducer.step(model, input(.finalizing, level: -40, at: t0.addingTimeInterval(3)))
        #expect(model.writingNote == nil)
        #expect(model.visibleLabel == "Writing")
        #expect(model.accessibilityLabel == "Writing")
    }

    @Test func readyFillsTheLowerLobe() {
        var model = step(.listening(labeled: true), level: -18)
        model = FloatingBarReducer.step(model, input(.inserted, level: -18, at: t0.addingTimeInterval(1)))
        #expect(model.kind == .ready(labeled: true))
        #expect(model.showStreak == false)
        #expect(model.fill == 0.5)
        #expect(model.visibleLabel == nil)
        #expect(model.accessibilityLabel == "Text inserted")
        #expect(model.size.width == 248)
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
        #expect(model.size == CGSize(width: 248, height: 36))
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

        let microphone = NoticeCatalog.b2(device: "MacBook Pro Microphone")
        let notice = FloatingBarReducer.step(model, input(.notice(microphone), level: -80, at: t0))
        #expect(notice.kind == .notice(microphone))
        #expect(notice.notice == microphone)
        #expect(notice.size.width == 320)
        #expect((56...96).contains(notice.size.height))
        #expect(notice.accessibilityLabel == "Microphone unavailable. MacBook Pro Microphone stopped.")
    }

    /// improve-notch-island D16: the bar draws the catalog's notice with the notch's words.
    @Test func heardNothingUsesTheNotchWords() {
        let heardNothing = NoticeCatalog.d12()
        let model = FloatingBarReducer.step(.hidden, input(.notice(heardNothing), level: -80, at: t0))
        #expect(model.notice?.title == "Halo heard nothing.")
        #expect(model.accessibilityLabel.hasPrefix("Halo heard nothing."))
        #expect(model.notice == heardNothing)
    }

    /// The shadow (DESIGN.md: 0 6 20) fades out inside its panel, so it never ends in a line, and it leaves the bar's
    /// own frame clear, where the bar's panel draws.
    @Test func theShadowPanelHoldsTheWholeShadowAndNoBar() throws {
        #expect(FloatingBarFrame.shadowMargin >= 6 + 20)
        let bar = CGRect(x: 0, y: 0, width: 248, height: 36)
        let frame = FloatingBarFrame.shadowFrame(around: bar)
        #expect(frame.insetBy(dx: 26, dy: 26).contains(bar))
        for hovering in [false, true] {
            let renderer = ImageRenderer(
                content: FloatingBarShadow(hovering: hovering).frame(width: frame.width, height: frame.height))
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            /// The opacity at a point measured from the bar's top left corner, down.
            func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                let margin = FloatingBarFrame.shadowMargin
                return bitmap.colorAt(x: Int((x + margin) * 2), y: Int((y + margin) * 2))?.alphaComponent ?? 1
            }
            for (x, y) in [(1, 1), (2, 18), (124, 18), (124, 35), (246, 18), (247, 35)] as [(CGFloat, CGFloat)] {
                #expect(alpha(x, y) == 0, "\(alpha(x, y)) at \(x), \(y)")
            }
            let under = alpha(124, 37)
            #expect(under > 0.1 && under < 0.5, "\(under)")
            #expect(alpha(124, 48) < under && alpha(124, 48) > alpha(124, -12), "it falls downward")
            for (x, y) in [(124, 63.4), (124, -27.4), (-27.4, 18), (275.4, 18)] as [(CGFloat, CGFloat)] {
                #expect(alpha(x, y) < 0.01, "\(alpha(x, y)) at \(x), \(y)")
            }
        }
    }

    /// improve-notch-island D16: the long app name is never cut; the card grows instead (at most two lines each).
    @Test func longAppNoticeIsNotTruncated() {
        let notice = NoticeCatalog.d5(app: "Microsoft Word")
        let lines = FloatingBarFrame.noticeLines(for: notice)
        #expect(lines.title <= 2)
        #expect(lines.detail <= 2)
        let height = FloatingBarFrame.noticeHeight(for: notice)
        let needed = CGFloat(lines.title) * 16 + 2 + CGFloat(lines.detail) * 15 + 2 + 14 + 16
        #expect(height >= needed)
        #expect(height <= FloatingBarFrame.noticeMaxHeight)
        #expect(FloatingBarModel(kind: .notice(notice)).size == CGSize(width: 320, height: height))
    }

    /// add-dictation-history D13: the no-field notice says where the words went, and offers Open in Dictations
    /// only when the dictation was kept.
    @Test func noTextFieldNamesWhereTheWordsWent() {
        let saved = NoticeCatalog.d2()
        #expect(saved.title == "No text field.")
        #expect(saved.detail == "Saved to Dictations.")
        #expect(saved.action?.verb == "Open in Dictations")
        let copied = NoticeCatalog.d3()
        #expect(copied.detail == "Copied. Press \u{2318}V to paste.")
        #expect(copied.action == nil)
        let model = FloatingBarReducer.step(.hidden, input(.notice(saved), level: -80, at: t0))
        #expect(model.kind == .notice(saved))
        #expect(model.accessibilityLabel == "No text field. Saved to Dictations.")
    }

    /// add-dictation-history D4: launch recovery's one notice, singular and plural, with Open in Dictations.
    @Test func recoveredNoticeCountsAndOpens() {
        let one = NoticeCatalog.l1(count: 1)
        #expect(one.title == "Recovered 1 dictation.")
        #expect(one.action?.verb == "Open in Dictations")
        let three = NoticeCatalog.l1(count: 3)
        #expect(three.title == "Recovered 3 dictations.")
        #expect(three.detail == nil)
        for notice in [one, three, NoticeCatalog.d2(), NoticeCatalog.d3()] {
            #expect(!notice.title.contains("\u{2014}"))
        }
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
        let size = CGSize(width: 124, height: 36)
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

    /// Icon-only bar controls carry a tag naming the action and its shortcut (QA F12).
    @Test func iconButtonTagsNameTheActionAndShortcut() {
        let listening = FloatingBarModel(kind: .listening(labeled: true))
        #expect(listening.pauseHelp(shortcut: "⌃⇧Space") == "Pause dictation (⌃⇧Space)")
        #expect(listening.pauseHelp(shortcut: nil) == "Pause dictation")
        let paused = FloatingBarModel(kind: .paused(labeled: true))
        #expect(paused.pauseHelp(shortcut: "⌃⇧Space") == "Resume dictation (⌃⇧Space)")
        #expect(!listening.hideHelp.isEmpty)
    }

    /// A labeled bar widens when its timer reads h:mm:ss, so neither the label nor the timer is cut (QA F14).
    @Test func labeledBarWidensPastAnHour() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let model = FloatingBarModel(kind: .listening(labeled: true), startedAt: start)
        #expect(model.size(at: start.addingTimeInterval(3_599)).width == FloatingBarFrame.labeledWidth)
        #expect(model.size(at: start.addingTimeInterval(3_600)).width == FloatingBarFrame.labeledHourWidth)
        let paused = FloatingBarModel(kind: .paused(labeled: true), startedAt: start, frozenElapsed: 3_725)
        #expect(paused.size(at: start).width == FloatingBarFrame.labeledHourWidth)
        let narrow = FloatingBarModel(kind: .listening(labeled: false), startedAt: start)
        #expect(narrow.size(at: start.addingTimeInterval(4_000)).width == FloatingBarFrame.narrowWidth)
    }

    // MARK: Language (add-writing-styles-and-languages D7)

    private static let spanish = ShownLanguage(code: "ES", name: "Spanish")

    /// The states of one dictation in order, as the reducer steps them.
    private func dictation(labeled: Bool, language: ShownLanguage?, markOnly: Bool = false) -> [FloatingBarModel] {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let steps: [(FloatingBarInput.Kind, TimeInterval)] = [
            (.listening(labeled: labeled), 0), (.paused, 1), (.finalizing, 2), (.finalizing, 3), (.inserted, 4),
        ]
        var model = FloatingBarModel.hidden
        return steps.map { kind, at in
            model = FloatingBarReducer.step(
                model,
                FloatingBarInput(
                    kind: kind, levelDBFS: -20, reduceMotion: false, at: start.addingTimeInterval(at),
                    markOnly: markOnly, language: language))
            return model
        }
    }

    @Test(arguments: [true, false])
    func theLanguageCodeWidensEveryStateOfADictation(labeled: Bool) {
        let plain = dictation(labeled: labeled, language: nil)
        let coded = dictation(labeled: labeled, language: Self.spanish)
        #expect(coded.map(\.languageCode) == Array(repeating: "ES", count: 5))
        #expect(plain.map(\.languageCode) == Array(repeating: nil, count: 5))
        for (one, several) in zip(plain, coded) {
            #expect(one.kind == several.kind)
            #expect(several.size.width == one.size.width + FloatingBarFrame.languageWidth)
            #expect(several.size.height == one.size.height)
        }
        #expect(coded.contains { if case .writing = $0.kind { true } else { false } })
    }

    @Test func theCodeFitsTheRoomItGets() {
        let style = HaloTokens.Typography.monoMeta
        let widest =
            DictationLanguage.allCases.map {
                NSAttributedString(string: $0.code, attributes: [.font: HaloFonts.nsFont(style, size: style.size)])
                    .size().width
            }.max() ?? 0
        #expect(widest > 0)
        #expect(widest + HaloTokens.Spacing.sm <= FloatingBarFrame.languageWidth)
    }

    @Test func voiceOverHearsTheLanguageWhileListening() {
        let coded = dictation(labeled: true, language: Self.spanish)
        #expect(coded[0].accessibilityLabel == "Listening, Spanish")
        #expect(coded[1].accessibilityLabel == "Dictation paused")
        #expect(dictation(labeled: true, language: nil)[0].accessibilityLabel == "Listening")
    }

    @Test func theMarkAloneShowsNoCode() {
        let mark = dictation(labeled: false, language: Self.spanish, markOnly: true)
        #expect(mark[0].languageCode == nil)
        #expect(mark[0].size.width == FloatingBarFrame.narrowWidth)
    }

    @Test func theCodeEndsWithTheDictation() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var model = dictation(labeled: true, language: Self.spanish)[0]
        model = FloatingBarReducer.step(
            model, FloatingBarInput(kind: .idle, levelDBFS: -100, reduceMotion: false, at: start))
        #expect(model.language == nil && model.languageCode == nil)
        let meeting = FloatingBarReducer.meeting(
            dictation(labeled: true, language: Self.spanish)[0], .recording(elapsed: 5, level: -20),
            reduceMotion: false)
        #expect(meeting.languageCode == nil)
        #expect(meeting.size == FloatingBarFrame.meetingSize)
    }

    @Test func aVoiceCommandKeepsItsOwnWordAndWidth() {
        let model = FloatingBarModel(kind: .listening(labeled: false), command: true, language: Self.spanish)
        #expect(model.languageCode == nil)
        #expect(model.size.width == FloatingBarFrame.commandWidth)
        #expect(model.accessibilityLabel == "Listening for a command")
    }

    @Test func aWritingNoteTakesTheWholeBar() {
        let model = FloatingBarModel(
            kind: .writing(labeled: false), writingNote: .afterMacOSUpdate, language: Self.spanish)
        #expect(model.languageCode == nil)
        #expect(model.size.width == FloatingBarFrame.noticeSize.width)
    }

    @Test func timerTextPadsSeconds() {
        #expect(FloatingBarReducer.timerText(0) == "0:00")
        #expect(FloatingBarReducer.timerText(5) == "0:05")
        #expect(FloatingBarReducer.timerText(65) == "1:05")
        #expect(FloatingBarReducer.timerText(3_599) == "59:59")
        #expect(FloatingBarReducer.timerText(62 * 60 + 10) == "1:02:10")
        #expect(FloatingBarReducer.timerText(3_600 + 5) == "1:00:05")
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
        let masked = layers(in: view) { $0.mask === view.levelMask }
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
        #expect(FloatingBarGlyph.name(for: .notice(NoticeCatalog.d12()), dark: true) == nil)
    }

    private func rgb(_ color: CGColor) -> UInt32 {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
            let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil),
            let parts = converted.components, parts.count >= 3
        else { return .max }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((value * 255).rounded()) }
        return byte(parts[0]) << 16 | byte(parts[1]) << 8 | byte(parts[2])
    }

    private func ribbonFill(of view: HourglassMarkView) -> CGFloat {
        view.fillHeight / HourglassSamples.canvas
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
        #expect(model.size == CGSize(width: 312, height: 36))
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
            (.consentReminder(tellsSpeakersApart: false), "Let everyone know you're recording.", [.copyMessage]),
            (
                .consentReminder(tellsSpeakersApart: true),
                "Let everyone know you're recording and that Halo tells speakers apart by their voices.",
                [.copyMessage]
            ),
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
            let model = FloatingBarModel(kind: .meetingNotice(notice))
            #expect(model.size == FloatingBarFrame.meetingNoticeSize)
            #expect(model.accessibilityLabel == notice.accessibilityLabel)
            #expect(model.notice == nil)
            #expect(!text.contains("\u{2014}"))
            let isReminder = if case .consentReminder = notice { true } else { false }
            #expect(notice.showsRecordingDot == isReminder)
        }
        let all: [MeetingNoticeAction] = [.record, .notNow, .resume, .delete, .open, .openSettings, .copyMessage]
        #expect(
            all.map(\.rawValue) == ["Record", "Not now", "Resume", "Delete", "Open", "Open Settings", "Copy Message"])
        #expect(MeetingNotice.offer(appName: "Zoom").duration == 20)
        #expect(MeetingNotice.consentReminder(tellsSpeakersApart: false).duration == 6)
        #expect(MeetingNotice.stopped(.callEnded, nobodySpoke: false).duration == 120)
        #expect(MeetingNotice.othersSilent.status == .problem)
    }

    @Test func consentReminderCarriesTheDotAndRecording() {
        let notice = MeetingNotice.consentReminder(tellsSpeakersApart: false)
        #expect(notice.showsRecordingDot)
        #expect(notice.accessibilityLabel == "Recording. Let everyone know you're recording.")
        #expect(MeetingNotice.consentMessage == "I'm recording this call on my Mac for my notes.")
        #expect(MeetingNotice.consentMessage(tellsSpeakersApart: false) == MeetingNotice.consentMessage)
        #expect(
            MeetingNotice.consentMessage(tellsSpeakersApart: true)
                == "I'm recording this call on my Mac for my notes. The app tells speakers apart by their voices.")
        #expect(MeetingNotice.consentReminder(tellsSpeakersApart: true).showsRecordingDot)
        #expect(!MeetingNotice.offer(appName: "Zoom").showsRecordingDot)
        #expect(MeetingNotice.offer(appName: "Zoom").accessibilityLabel == "Zoom is using your mic.")
    }

    private func step(
        _ kind: FloatingBarInput.Kind, level: Double, at date: Date? = nil, reduceMotion: Bool = false
    ) -> FloatingBarModel {
        FloatingBarReducer.step(.hidden, input(kind, level: level, reduceMotion: reduceMotion, at: date ?? t0))
    }

    private func input(
        _ kind: FloatingBarInput.Kind, level: Double, reduceMotion: Bool = false, at date: Date,
        gettingReady: Bool = false
    ) -> FloatingBarInput {
        FloatingBarInput(
            kind: kind, levelDBFS: level, reduceMotion: reduceMotion, at: date, gettingReady: gettingReady)
    }
}
