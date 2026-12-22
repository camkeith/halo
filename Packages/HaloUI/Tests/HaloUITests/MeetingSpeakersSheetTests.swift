import AppKit
import Foundation
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// The Speakers sheet's state (add-meeting-speakers task 1.11).
@Suite struct MeetingSpeakersSheetTests {
    typealias Speaker = MeetingSpeakerNames.Speaker
    typealias Sheet = MeetingSpeakersSheetState

    private func input(
        speakers: [Speaker] = [], segments: [MeetingSegmentInput] = [], inPerson: Bool = false,
        audioKept: Bool = true, model: MeetingEchoState = .notDownloaded, phase: MeetingPhase = .done,
        separable: Bool = true
    ) -> MeetingViewInput {
        MeetingViewInput(
            id: "m1", title: "Weekly sync", startedAt: Date(timeIntervalSince1970: 1_796_652_120),
            durationMilliseconds: 600_000, language: MeetingLanguageOption(id: "en", name: "English"), phase: phase,
            inPerson: inPerson, speakers: speakers, speakerModel: model, separableAudio: separable, segments: segments,
            audioKept: audioKept,
            timeZone: .gmt, locale: Locale(identifier: "en_US"))
    }

    private func line(
        _ id: String, _ speaker: String?, _ start: Int, _ end: Int, track: MeetingSpeaker = .others,
        final: Bool = true
    ) -> MeetingSegmentInput {
        MeetingSegmentInput(
            id: id, speaker: track, startMilliseconds: start, endMilliseconds: end, text: "words", isFinal: final,
            speakerID: speaker)
    }

    private func rows(_ sheet: Sheet) -> [Sheet.Row] {
        if case .speakers(let rows) = sheet.content { rows } else { [] }
    }

    /// Redo keeps a name only for a speaker it finds again (D8), so it asks first once any speaker has a name.
    @Test func redoAsksOnlyOnceASpeakerHasAName() {
        let lines = [line("1", "a", 0, 30_000), line("2", "b", 30_000, 60_000)]
        let unnamed = [Speaker(id: "a", track: .others, ordinal: 1), Speaker(id: "b", track: .others, ordinal: 2)]
        var named = unnamed
        named[1].name = "Jon"
        #expect(!MeetingViewState.make(input(speakers: unnamed, segments: lines)).redoAsks)
        #expect(MeetingViewState.make(input(speakers: named, segments: lines)).redoAsks)
        #expect(!MeetingViewState.make(input(segments: lines)).redoAsks)
        #expect(MeetingViewState.redoMessage.contains("removed"))
    }

    @Test func rowsCountTimeSpokenAndFindTheLongestLine() {
        let speakers = [
            Speaker(id: "a", track: .others, ordinal: 1, name: "Jon"), Speaker(id: "b", track: .others, ordinal: 2),
            Speaker(id: "c", track: .others, ordinal: 3, mergedInto: "b"),
        ]
        let sheet = Sheet.make(
            input(
                speakers: speakers,
                segments: [
                    line("1", "a", 0, 30_000), line("2", "b", 30_000, 150_000), line("3", "c", 150_000, 290_000),
                    line("4", "a", 290_000, 300_000), line("5", nil, 300_000, 400_000),
                    line("6", "a", 400_000, 900_000, final: false),
                ]))
        let result = rows(sheet)
        #expect(result.map(\.id) == ["a", "b"])
        #expect(result.map(\.timeSpoken) == ["1 minute", "4 minutes"])
        #expect(result.map(\.longestLineID) == ["1", "3"])
        #expect(result.map(\.name) == ["Jon", ""])
        #expect(result[1].accessibilityLabel == "Speaker 2, 4 minutes")
        #expect(result[1].playLabel == "Play \u{2068}Speaker 2\u{2069}")
        #expect(result[0].playLabel == "Play \u{2068}Jon\u{2069}")
    }

    @Test func inPersonListsTheRoomFirstAndACallListsOnlyOthers() {
        let speakers = [Speaker(id: "o", track: .others, ordinal: 1), Speaker(id: "m", track: .me, ordinal: 1)]
        #expect(rows(Sheet.make(input(speakers: speakers, inPerson: true))).map(\.id) == ["m", "o"])
        #expect(rows(Sheet.make(input(speakers: speakers))).map(\.id) == ["o"])
    }

    @Test func withoutSpeakersTheSheetSaysWhatIsMissing() {
        #expect(Sheet.make(input()).content == .needsModel(downloading: false))
        #expect(Sheet.make(input(model: .downloading)).content == .needsModel(downloading: true))
        #expect(Sheet.make(input(model: .downloaded)).content == .tellApart)
        #expect(Sheet.make(input(audioKept: false, model: .downloaded)).content == .audioDeleted)
        #expect(Sheet.make(input(audioKept: false)).content == .audioDeleted)
        // Speakers stay nameable after the audio went; Play is off.
        let kept = Sheet.make(input(speakers: [Speaker(id: "a", track: .others, ordinal: 1)], audioKept: false))
        #expect(rows(kept).count == 1 && !kept.audioKept)
    }

    /// A rerun could find no one: a call whose audio of the other side is gone or was never recorded, or a meeting
    /// separated in person and then marked not in person. Nothing is offered, not even the download (audit).
    @Test func withoutAudioToTellApartNothingIsOffered() {
        for model in [MeetingEchoState.notDownloaded, .downloading, .downloaded] {
            let sheet = Sheet.make(input(model: model, separable: false))
            #expect(sheet.content == .unavailable)
            #expect(!MeetingViewState.make(input(model: model, separable: false)).speakersShown)
        }
        let markedNotInPerson = input(
            speakers: [Speaker(id: "a", track: .me, ordinal: 1), Speaker(id: "b", track: .me, ordinal: 2)],
            model: .downloaded, separable: false)
        #expect(Sheet.make(markedNotInPerson).content == .unavailable)
        // Deleted audio still says so, and speakers already told apart stay nameable.
        #expect(Sheet.make(input(audioKept: false, separable: false)).content == .audioDeleted)
        let named = input(speakers: [Speaker(id: "a", track: .others, ordinal: 1)], separable: false)
        #expect(rows(Sheet.make(named)).count == 1)
        #expect(MeetingViewState.make(named).speakersShown)
    }

    @Test func speakersOnlyInAFinishedMeeting() {
        #expect(MeetingViewState.make(input()).speakersShown)
        #expect(!MeetingViewState.make(input(phase: .recording)).speakersShown)
        #expect(!MeetingViewState.make(input(phase: .writing)).speakersShown)
    }

    @Test func reservedWordsAndEmptyFieldsStoreNoName() {
        for text in ["", "   ", "Me", "me", " ME ", "Others", "OTHERS", "Speaker 2", "speaker2", "Speaker  14", "Ｍｅ"] {
            #expect(Sheet.storedName(text) == nil, "\(text)")
        }
        #expect(Sheet.storedName("  Jon ") == "Jon")
        #expect(Sheet.storedName("Speaker Jon") == "Speaker Jon")
        #expect(Sheet.storedName("Speakers") == "Speakers")
        #expect(Sheet.storedName("Mel") == "Mel")
        #expect(Sheet.storedName("Speaker") == "Speaker")
    }

    /// A refused field keeps the sheet open with the reason under it; an empty field clears the name.
    @Test func aRefusedNameSaysWhy() {
        let state = Sheet(
            content: .speakers([
                .init(id: "a", placeholder: "Speaker 1", name: "", timeSpoken: "1 minute", longestLineID: nil),
                .init(id: "b", placeholder: "Speaker 2", name: "Jon", timeSpoken: "1 minute", longestLineID: nil),
                .init(
                    id: "c", placeholder: "Speaker 3", name: "Cameron", isEditable: false, timeSpoken: "1 minute",
                    longestLineID: nil),
            ]), audioKept: true)
        #expect(
            state.problems(["a": " me ", "b": "\u{200D}", "c": "Others"])
                == [
                    "a":
                        "\u{201C}\u{2068}me\u{2069}\u{201D} is one of the transcript\u{2019}s own labels. Type another name.",
                    "b": Sheet.invisibleProblem,
                ])
        #expect(state.problems(["a": "Speaker 4", "b": ""]).keys.sorted() == ["a"])
        #expect(state.problems(["a": "M\u{1EB9}", "b": ""]).isEmpty)
        let expected: [String: String?] = ["a": "M\u{1EB9}", "b": nil]
        #expect(state.changes(["a": "M\u{1EB9}", "b": ""]) == expected)
        #expect(Sheet.problem("In the Room") != nil)
        #expect(Sheet.problem("   ") == nil)
        // A name refused for its right-to-left number is "Speaker" with numbers, not called a label: "٢ Speaker"
        // draws as typed.
        #expect(
            Sheet.problem("\u{0662} Speaker")
                == "\u{201C}\u{2068}\u{0662} Speaker\u{2069}\u{201D} mixes \u{201C}Speaker\u{201D} with numbers, which the "
                + "transcript keeps for its own labels. Type another name.")
        #expect(Sheet(content: .tellApart, audioKept: true).problems(["a": "Me"]).isEmpty)
    }

    /// DESIGN.md `sheet`: the hairline is `rule`, and `border` under Increase Contrast.
    @Test func theSheetEdgeFollowsIncreaseContrast() {
        #expect(MeetingSpeakersSheet.edgeColor(.standard) == HaloTokens.Color.rule)
        #expect(MeetingSpeakersSheet.edgeColor(.increased) == HaloTokens.Color.border)
    }

    @Test func hostileFieldsStoreOneVisibleLine() {
        for text in [
            "\u{200B}", "\u{200B}\u{2060}\u{FEFF}", "\u{202E}\u{202C}", "\t\n\r", "M\u{200B}e", "Speaker\u{00A0}2",
            "Speaker\n2", "\u{0000}", "\u{200D}", " \u{200C}\u{200D} ",
        ] {
            #expect(Sheet.storedName(text) == nil, "\(text.unicodeScalars.map { $0.value })")
        }
        #expect(Sheet.storedName("Jon\nfrom\r\n  Berlin") == "Jon from Berlin")
        #expect(Sheet.storedName("Cam\u{200B}eron\u{202E}") == "Cameron")
        #expect(Sheet.storedName("Jon\u{0007}") == "Jon")
        #expect(Sheet.storedName("José") == "José")
        #expect(Sheet.storedName("\u{0645}\u{06CC}\u{200C}\u{0631}") == "\u{0645}\u{06CC}\u{200C}\u{0631}")
        #expect(Sheet.storedName("👩🏽‍💻 Cameron") == "👩🏽‍💻 Cameron")
        #expect(Sheet.storedName("Jon <script>alert(1)</script>") == "Jon <script>alert(1)</script>")
        #expect(
            Sheet.storedName("Robert'); DROP TABLE meeting_speaker;--") == "Robert'); DROP TABLE meeting_speaker;--")
        let long = String(repeating: "Jon ", count: 2_000)
        #expect(Sheet.storedName(long) == String(long.dropLast()))
    }

    @Test func aNameThatOnlyLooksChangedSendsNothing() {
        let sheet = Sheet.make(
            input(speakers: [
                Speaker(id: "a", track: .others, ordinal: 1, name: "Jon"), Speaker(id: "b", track: .others, ordinal: 2),
            ]))
        #expect(sheet.changes(["a": "Jon\u{200B}", "b": "\u{200B}", "z": "Cameron"]).isEmpty)
        #expect(sheet.changes(["a": "\u{FEFF}"]) == ["a": String?.none])
    }

    @Test func saveSendsOnlyTheChangedNames() {
        let sheet = Sheet.make(
            input(speakers: [
                Speaker(id: "a", track: .others, ordinal: 1, name: "Jon"), Speaker(id: "b", track: .others, ordinal: 2),
                Speaker(id: "c", track: .others, ordinal: 3, name: "Cameron"),
                Speaker(id: "p", track: .others, ordinal: 4, personName: "Jon Rivera"),
            ]))
        #expect(rows(sheet).first { $0.id == "p" }?.isEditable == false)
        let changes = sheet.changes(["a": " Jon ", "b": "Cameron", "c": "Speaker 3", "p": "Someone"])
        #expect(changes == ["b": "Cameron", "c": String?.none])
        #expect(sheet.changes(["a": "Jon", "b": "", "c": "Cameron"]).isEmpty)
        #expect(Sheet.make(input()).changes(["a": "Jon"]).isEmpty)
    }

    @Test func timeSpokenReadsInWords() {
        #expect(Sheet.timeSpoken(0) == "Less than a minute")
        #expect(Sheet.timeSpoken(29_999) == "Less than a minute")
        #expect(Sheet.timeSpoken(30_000) == "1 minute")
        #expect(Sheet.timeSpoken(-5) == "Less than a minute")
        #expect(Sheet.timeSpoken(3_600_000) == "1 hour")
        #expect(Sheet.timeSpoken(7_500_000) == "2 hours 5 minutes")
        #expect(Sheet.timeSpoken(Int.max).hasSuffix("minutes"))
    }

    @Test func renameCallAudioAndSpeakersTogether() {
        let state = MeetingViewState.make(input(speakers: [Speaker(id: "a", track: .others, ordinal: 1)]))
        #expect(!state.renameShown && state.speakersShown)
    }
}

/// The Speakers sheet in a key window (snapshot review at 5250f27c6): a refused field keeps its reason once it takes
/// the focus, which writes its text back unchanged, so the line is drawn and the sheet is sized for it.
@MainActor @Suite struct MeetingSpeakersSheetWindowTests {
    private let state = MeetingSpeakersSheetState(
        content: .speakers([
            .init(id: "a", placeholder: "Speaker 1", name: "", timeSpoken: "1 minute", longestLineID: nil),
            .init(id: "b", placeholder: "Speaker 2", name: "Jon", timeSpoken: "1 minute", longestLineID: nil),
        ]), audioKept: true)

    private func settledHeight(typed: String?) async throws -> CGFloat {
        let host = NSHostingView(rootView: MeetingSpeakersSheet(state: state, focus: "b", typed: typed) { _ in })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .seconds(1))
        return host.fittingSize.height
    }

    @Test func aFocusedRefusedFieldKeepsItsReason() async throws {
        let plain = try await settledHeight(typed: nil)
        let refused = try await settledHeight(typed: "Me")
        #expect(refused > plain, "the reason line is gone: \(plain) and \(refused)")
    }
}

/// The sheet as a page presents it (round 4, U5 and U6). `swift test` runs no application, so AppTests'
/// `MeetingSpeakersSheetPresentationTests` checks the same in Halo, with three reasons and the fill.
/// The notes chore: VoiceOver strings carry no isolates, the gutter and its help tag are isolated, and the sheet's
/// window stops at the bottom of its screen.
@Suite struct MeetingSpeakersNotesChoreTests {
    @Test func voiceOverStringsCarryNoIsolates() {
        let row = MeetingSpeakersSheetState.Row(
            id: "a", placeholder: "Speaker 1", name: "\u{05D3}\u{05D5}\u{05D3} 2", timeSpoken: "1 minute",
            longestLineID: nil)
        #expect(row.playLabel == "Play \u{2068}\u{05D3}\u{05D5}\u{05D3} 2\u{2069}")
        #expect(row.playAccessibilityLabel == "Play \u{05D3}\u{05D5}\u{05D3} 2")
        let citation = MeetingSummaryAnchor(
            id: "c", segmentIDs: ["s"], startMilliseconds: 0, quote: "\u{2068}Jon\u{2069}: ship it")
        #expect(citation.help == "\u{2068}Jon\u{2069}: ship it")
        #expect(!citation.accessibilityLabel.unicodeScalars.contains { (0x2066...0x2069).contains($0.value) })
        #expect(citation.accessibilityLabel.hasSuffix("Jon: ship it"))
    }

    /// U13 and U14: the gutter draws the name isolated, and its help tag too, for a separated speaker.
    @Test func theGutterAndItsHelpTagAreIsolated() {
        var row = MeetingRow(
            id: "r", speaker: .others, time: "0:01", speakerName: "\u{05D3}\u{05D5}\u{05D3} 2", speakerID: "s",
            showsSpeaker: true, text: "Hi", textToken: HaloTokens.Color.ink2, speakerHint: nil)
        #expect(row.gutterName == "\u{2068}\u{05D3}\u{05D5}\u{05D3} 2\u{2069}")
        #expect(row.gutterHelp == "\u{2068}\u{05D3}\u{05D5}\u{05D3} 2\u{2069}")
        row.speakerHint = "The call"
        #expect(row.gutterHelp == "The call")
        row.speakerHint = nil
        row.speakerID = nil
        #expect(row.gutterHelp == "")
    }

    /// The window grows to what the content needs, and no lower than the bottom of its screen.
    @Test func theSheetStopsAtTheScreensBottom() {
        #expect(SheetWindowGrowth.height(needed: 300, chrome: 0, top: 900, screenBottom: 40) == 300)
        #expect(SheetWindowGrowth.height(needed: 1200, chrome: 0, top: 900, screenBottom: 40) == 860)
        #expect(SheetWindowGrowth.height(needed: 1200, chrome: 28, top: 900, screenBottom: 40) == 832)
        #expect(SheetWindowGrowth.height(needed: 1200, chrome: 0, top: 900, screenBottom: nil) == 1200)
    }
}

@MainActor @Suite(.serialized) struct MeetingSpeakersSheetPresentedTests {
    private let state = MeetingSpeakersSheetState(
        content: .speakers([
            .init(id: "a", placeholder: "Speaker 1", name: "", timeSpoken: "1 minute", longestLineID: nil),
            .init(id: "b", placeholder: "Speaker 2", name: "Jon", timeSpoken: "1 minute", longestLineID: nil),
        ]), audioKept: true)

    private struct Page: View {
        let sheet: MeetingSpeakersSheet
        @State var shown = true
        var body: some View {
            Color.clear.frame(width: 640, height: 560).sheet(isPresented: $shown) { sheet }
        }
    }

    /// Runs the main run loop, which lays out windows; a task sleep alone leaves it idle under `swift test`.
    private func settle(_ seconds: Double = 0.5) async throws {
        spin(seconds)
        try await Task.sleep(for: .milliseconds(10))
    }

    private func spin(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

    private func window(_ size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private func firstField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        let fields = view.subviews.compactMap(firstField)
        return fields.max { $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY }
    }

    /// The colour drawn at the middle of `view`'s bottom band, 8 points inside its edge.
    private func bottomBand(_ view: NSView) throws -> NSColor {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / view.bounds.height
        let pixel = rep.colorAt(x: Int(view.bounds.midX * scale), y: rep.pixelsHigh - 1 - Int(8 * scale))
        return try #require(pixel?.usingColorSpace(.sRGB))
    }

    private func isSurface(_ color: NSColor, in appearance: NSAppearance) -> Bool {
        var expected: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            expected = NSColor(HaloTokens.Color.surface.color).usingColorSpace(.sRGB)
        }
        guard let expected else { return false }
        return abs(color.redComponent - expected.redComponent) < 0.02
            && abs(color.greenComponent - expected.greenComponent) < 0.02
            && abs(color.blueComponent - expected.blueComponent) < 0.02
    }

    /// Fitted sizing (U5): after Save refuses a name, the sheet asks its window for its whole height, reason line
    /// included, and grows the window to it instead of clipping the line.
    @Test func aRefusedNameGrowsThePresentedSheet() async throws {
        let window = window(NSSize(width: 640, height: 560))
        defer { window.orderOut(nil) }
        window.contentView = NSHostingView(
            rootView: Page(sheet: MeetingSpeakersSheet(state: state, focus: "a") { _ in }))
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<20 where window.attachedSheet == nil { try await settle(0.2) }
        let sheet = try #require(window.attachedSheet, "no sheet presented")
        let content = try #require(sheet.contentView)
        try await settle()
        let plain = content.fittingSize.height
        // The notes chore: the sheet opens at its content's height, with no spare band under the buttons.
        #expect(
            abs(sheet.contentLayoutRect.height - plain) < 1,
            "opened at \(sheet.contentLayoutRect) for \(content.fittingSize)")
        let field = try #require(firstField(in: content), "no name field")
        sheet.makeFirstResponder(field)
        try await settle(0.2)
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertText("Me", replacementRange: editor.selectedRange())
            editor.insertNewline(nil)
        } else {
            // Another test's window has the focus: type as AppKit reports a keystroke, then press Return.
            field.stringValue = "Me"
            field.delegate?.controlTextDidChange?(
                Notification(name: NSControl.textDidChangeNotification, object: field))
            field.sendAction(field.action, to: field.target)
        }
        try await settle(1)
        #expect(window.attachedSheet === sheet, "Save closed the sheet with a refused name")
        #expect(content.fittingSize.height > plain, "no reason line: \(plain) and \(content.fittingSize.height)")
        // The sheet grows its window to it (`SheetWindowGrowth`); its minimum alone would not, and since the notes chore
        // the minimum is the scrolling rows', which a screen too short for them needs.
        #expect(
            sheet.contentLayoutRect.height >= content.fittingSize.height - 0.5,
            "the reason is clipped: \(content.fittingSize) in \(sheet.contentLayoutRect)")
    }

    /// The notes chore: in a window too short for them the rows scroll and the buttons stay in view; in one tall
    /// enough nothing scrolls.
    @Test func rowsScrollOnlyInAWindowTooShortForThem() async throws {
        let many = MeetingSpeakersSheetState(
            content: .speakers(
                (1...8).map {
                    .init(
                        id: "\($0)", placeholder: "Speaker \($0)", name: "", timeSpoken: "1 minute",
                        longestLineID: nil)
                }), audioKept: true)
        func scrolls(_ height: CGFloat) async throws -> Bool {
            let window = window(NSSize(width: 440, height: height))
            defer { window.orderOut(nil) }
            let host = NSHostingView(rootView: MeetingSpeakersSheet(state: many) { _ in })
            host.sizingOptions = []
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            try await settle()
            func find(_ view: NSView) -> Bool { view is NSScrollView || view.subviews.contains(where: find) }
            return find(host)
        }
        #expect(try await scrolls(240))
        #expect(try await !scrolls(700))
    }

    /// The fill and edge are the window's own (U6): while a sheet window is taller than the sheet, as it is for a
    /// moment while its size catches up, the bottom band is still `surface`.
    @Test func theFillReachesTheBottomOfATallerWindow() async throws {
        let window = window(NSSize(width: 440, height: 420))
        defer { window.orderOut(nil) }
        let host = NSHostingView(rootView: MeetingSpeakersSheet(state: state, focus: "a") { _ in })
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        try await settle()
        #expect(host.fittingSize.height < host.bounds.height - 40, "the window is not taller: \(host.bounds)")
        let band = try bottomBand(host)
        #expect(isSurface(band, in: host.effectiveAppearance), "bottom band: \(band)")
    }
}
