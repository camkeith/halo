import AppKit
import ApplicationServices
import HaloCore
import HaloUI
import SwiftUI
import Testing

/// The date picker popover in a hosted window (add-date-picker D6, D7, D14, D20, K1, K9, K10): opening by click and
/// keys with focus on the typed line, the Tab order, every way of closing and where focus goes, the fixed size while
/// open, live updates, the nested picker and the accessibility elements. Key events go through the `Key` helper of
/// `LibraryFocusTests`; clicks go through the event queue so a transient popover sees them as real ones. Every date
/// comes from `DatePickerContext.fixed` (Monday, December 7, 2026, 6:44 PM in New York, en_US).
@Suite(.serialized) @MainActor struct DatePickerPopoverTests {
    private typealias D = PickerRig

    // MARK: Opening (D6 "Focus in", D7)

    @Test(arguments: ["click", "space", "return", "down"])
    func openingFocusesTheTypedLine(_ opener: String) async throws {
        let host = PickerHost()
        host.focusStartOnOpen = opener != "click"
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        if opener != "click" {
            try await requirePickerCondition("initial Start focus with no picker open") {
                rig.window.isKeyWindow && host.startIsFocused && rig.pickerWindow == nil
            }
        }
        switch opener {
        case "click": try await rig.click("start")
        case "space": try await rig.press(.space)
        case "return": try await rig.press(.returnKey)
        default: try await rig.press(.down)
        }
        try await rig.waitForTypedLine()
        #expect(rig.pickerWindow?.isKeyWindow == true, "\(rig.report)")
        #expect(rig.editedText == "")
    }

    @Test(arguments: [("tomorrow", 0), ("tomorrow 3:07pm", 7)])
    func returnOpensStartAndTypingTomorrowCommitsWithItsTime(_ text: String, _ minute: Int) async throws {
        let host = PickerHost()
        host.focusStartOnOpen = true
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        try await requirePickerCondition { rig.window.isKeyWindow && host.startIsFocused && rig.pickerWindow == nil }
        try await rig.press(.returnKey)
        try await requirePickerCondition("a native editor in the key picker (\(rig.report))") {
            rig.pickerWindow?.isKeyWindow == true && rig.pickerWindow?.firstResponder is NSTextView
        }
        let picker = try #require(rig.pickerWindow)
        let field = try #require(editedField(picker))
        #expect(field.currentEditor() === picker.firstResponder)
        #expect(field.accessibilityLabel() == "Type a date")
        #expect(field.accessibilityIdentifier() == DatePickerIdentifier.typedLine)
        for character in text {
            picker.sendEvent(Key.character(String(character)).event(in: picker))
        }
        try #require((field.currentEditor() as? NSTextView)?.string == text)
        #expect(host.startWrites == 0)
        picker.sendEvent(Key.returnKey.event(in: picker))
        try await rig.waitForCommit { host.start == D.date(2026, 12, 8, 15, minute) }
        #expect(host.startWrites == 1)
    }

    @Test func gridStartsOnTheSelectedDay() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        // Move one week from the initial grid focus. Applying the opening value must not satisfy this test.
        try await rig.leaveTypedLineWithDownArrow()
        try await rig.press(.up)
        try await rig.press(.space)
        try await requirePickerCondition {
            rig.pickerItems.contains {
                $0.id == DatePickerIdentifier.apply && $0.label == "Apply Fri, Dec 4, 3:00 PM"
            }
        }
        try await rig.press(.returnKey)
        try await rig.waitForCommit { rig.host.start == D.date(2026, 12, 4, 15, 0) }
    }

    @Test func typingOnTheFieldOpensWithTheCharacter() async throws {
        let host = PickerHost()
        host.focusStartOnOpen = true
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        try await requirePickerCondition("initial Start focus with no picker open") {
            rig.window.isKeyWindow && host.startIsFocused && rig.pickerWindow == nil
        }
        try await rig.press(.character("t"))
        try await rig.waitForTypedLine()
        #expect(rig.editedText == "t", "\(rig.report)")
        // The caret is after the character, so typing goes on rather than replacing it.
        try await rig.type("omorrow")
        #expect(rig.editedText == "tomorrow")
    }

    @Test func clickTargetsTheNativeDateFieldAnchor() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        let reported = try rig.point("start")
        let anchors = allViews(in: rig.hosting).filter {
            String(describing: type(of: $0)) == "DatePickerAnchorView"
        }
        let native = try #require(anchors.map { $0.convert($0.bounds, to: nil) }.max { $0.midY < $1.midY })
        #expect(native.contains(reported), "click \(reported), native Start anchor \(native)")
    }

    @Test func appHostedPickerExposesTheApplyButton() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("day")
        try await rig.waitForTypedLine()
        let window = try #require(rig.pickerWindow)
        let process = AXItem.picker(in: window)
        let items = rig.pickerItems(in: window, processItems: process.items)
        let apply = try #require(
            items.first { $0.id == DatePickerIdentifier.apply },
            "\(rig.applyLookupReport(in: window, process: process))")
        #expect(apply.role == "AXButton")
        #expect(apply.label == "Apply Today")
        #expect(!apply.frame.isEmpty && window.frame.contains(apply.frame))
    }

    @Test func clickThenTypingPreviewsTheDay() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("day")
        try await rig.waitForTypedLine()
        try await rig.type("tomorrow")
        try await requirePickerCondition { rig.pickerItems.contains { $0.label == "Tomorrow, Tue, Dec 8" } }
        try await requirePickerCondition {
            rig.pickerItems.contains { $0.id == DatePickerIdentifier.apply && $0.label == "Apply Tomorrow" }
        }
        #expect(rig.host.day == D.date(2026, 12, 7))
        let picker = try #require(rig.pickerWindow)
        NSApp.postEvent(Key.returnKey.event(in: picker), atStart: false)
        try await rig.waitForCommit { rig.host.day == D.date(2026, 12, 8) }
        try await requirePickerCondition("the host window and its Undo action") {
            rig.window.isKeyWindow && rig.window.undoManager?.undoActionName == "Change Date"
        }
        try await rig.press(.commandZ)
        try await requirePickerCondition("Undo to restore the opening day") { rig.host.day == D.date(2026, 12, 7) }
        let undo = try #require(rig.window.undoManager)
        try #require(undo.redoActionName == "Change Date")
        undo.redo()
        #expect(rig.host.day == D.date(2026, 12, 8))
    }

    @Test func seededCharacterSettlesWithoutAnotherKey() async throws {
        let host = PickerHost()
        host.focusStartOnOpen = true
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        try await requirePickerCondition("initial Start focus with no picker open") {
            rig.window.isKeyWindow && host.startIsFocused && rig.pickerWindow == nil
        }
        try await rig.press(.character("b"))
        try await rig.waitForTypedLine()
        try #require(rig.editedText == "b")
        let message = DatePickerState.unreadableDate
        try await requirePickerCondition("the seeded draft to settle without another key") {
            rig.pickerItems.contains { $0.label == message }
        }
        try await requirePickerCondition("one announcement for the seeded draft") {
            rig.host.announcements == [message]
        }
        try await rig.press(.returnKey)
        #expect(rig.host.announcements == [DatePickerState.unreadableDate])
        #expect(rig.pickerWindow?.isKeyWindow == true)
    }

    @Test func unreadableBurstPostsOnceEvenAfterRepeatedReturn() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("day")
        try await rig.waitForTypedLine()
        try await rig.type("blue")
        #expect(rig.host.announcements.isEmpty)
        try await rig.press(.returnKey)
        #expect(rig.host.announcements == [DatePickerState.unreadableDate])
        try await rig.press(.returnKey)
        try await Task.sleep(for: .milliseconds(500))
        #expect(rig.host.announcements == [DatePickerState.unreadableDate])
        #expect(rig.host.day == D.date(2026, 12, 7))
        #expect(rig.pickerWindow?.isKeyWindow == true)
    }

    @Test func editingAfterASettledDateErrorHidesTheMessageUntilTheNextPause() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("day")
        try await rig.waitForTypedLine()
        try await rig.type("tomorrow")
        try await requirePickerCondition { rig.pickerItems.contains { $0.label == "Tomorrow, Tue, Dec 8" } }
        try await rig.type(" blue")
        let message = DatePickerState.unreadableDate
        try await requirePickerCondition { rig.pickerItems.contains { $0.label == message } }

        try await rig.type("s")
        #expect(rig.editedText == "tomorrow blues")
        #expect(!rig.pickerItems.contains { $0.label == message })

        try await requirePickerCondition { rig.pickerItems.contains { $0.label == message } }
        #expect(rig.host.day == D.date(2026, 12, 7))
    }

    @Test func downArrowFromTheTypedLineFocusesTheGrid() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        try await rig.type("Mar 18 2027 3:07pm")
        try await requirePickerCondition { rig.pickerItems.contains { $0.label == "Apply Thu, Mar 18, 2027, 3:07 PM" } }
        try await rig.leaveTypedLineWithDownArrow()
        // Move one week from the typed day to prove the grid, not another control, received focus.
        try await rig.press(.up)
        try await rig.press(.space)
        try await requirePickerCondition { rig.pickerItems.contains { $0.label == "Apply Thu, Mar 11, 2027, 3:07 PM" } }
        try await rig.press(.returnKey)
        try await rig.waitForCommit { rig.host.start == D.date(2027, 3, 11, 15, 7) }
        try await rig.press(.commandZ)
        try await requirePickerCondition { rig.host.start == D.date(2026, 12, 11, 15) }
    }

    // MARK: Time field (D9)

    @Test(arguments: ["return", "tab", "restore"])
    func editingTheTimeFieldAppliesTheTimeItNames(_ action: String) async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        try await rig.clickItem(DatePickerIdentifier.time)
        try await requirePickerCondition { rig.focusedIdentifier == DatePickerIdentifier.time && rig.editedText != nil }

        #expect(!rig.typedLineIsEditing, "Editing the native time field must not satisfy the typed-line check.")
        if action == "restore" {
            try await rig.replaceEditedText(with: "25:99")
            try await rig.press(.returnKey)
            try await requirePickerCondition { rig.pickerItems.contains { $0.label == "Type a time like 2:30 PM." } }
            #expect(rig.host.start == D.date(2026, 12, 11, 15))
            try await rig.clickItem(DatePickerIdentifier.time)
            try await requirePickerCondition {
                rig.focusedIdentifier == DatePickerIdentifier.time && rig.editedText != nil
            }
            try await rig.replaceEditedText(with: "3:00 PM")
        } else {
            try await rig.replaceEditedText(with: action == "tab" ? "3:07p" : "3:07 PM")
        }

        if action == "tab" {
            let timeField = try #require(rig.pickerWindow.flatMap(editedField))
            try await rig.press(.tab)
            try await requirePickerCondition {
                rig.focusedIdentifier != nil && rig.focusedIdentifier != DatePickerIdentifier.time
            }
            // Apply reparses the draft itself. Verify the visible field normalized on blur, before applying.
            try await requirePickerCondition { timeField.stringValue == "3:07 PM" }
            #expect(rig.host.start == D.date(2026, 12, 11, 15))
        }
        let minute = action == "restore" ? 0 : 7
        let time = action == "restore" ? "3:00 PM" : "3:07 PM"
        try await requirePickerCondition {
            rig.pickerItems.contains {
                $0.id == DatePickerIdentifier.apply && $0.label == "Apply Fri, Dec 11, \(time)"
            }
        }
        if action == "tab" || action == "restore" {
            try await rig.clickItem(DatePickerIdentifier.apply)
        } else {
            try await rig.press(.returnKey)
        }
        try await rig.waitForCommit { rig.host.start == D.date(2026, 12, 11, 15, minute) }
        if action == "return" {
            try await requirePickerCondition("the host window and its Undo action") {
                rig.window.isKeyWindow && rig.host.startIsFocused
                    && rig.window.undoManager?.undoActionName == "Change Date"
            }
            try await rig.press(.commandZ)
            try await requirePickerCondition { rig.host.start == D.date(2026, 12, 11, 15) }
        }
    }

    @Test(arguments: ["3:07p", "25:99"])
    func typingADayAfterLeavingTheTimeFieldKeepsTheTimeDraft(_ draft: String) async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        try await rig.clickItem(DatePickerIdentifier.time)
        try await requirePickerCondition { rig.focusedIdentifier == DatePickerIdentifier.time && rig.editedText != nil }
        try await rig.replaceEditedText(with: draft)
        try await rig.clickItem(DatePickerIdentifier.typedLine)
        try await rig.waitForTypedLine()

        let error = "Type a time like 2:30 PM."
        if draft == "25:99" {
            try await requirePickerCondition { rig.pickerItems.contains { $0.label == error } }
        }
        try await rig.type("tomorrow")
        try await requirePickerCondition { rig.editedText == "tomorrow" }
        if draft == "25:99" {
            try await rig.press(.returnKey)
            #expect(rig.typedLineIsEditing)
            #expect(rig.pickerItems.contains { $0.label == error })
            #expect(rig.host.start == D.date(2026, 12, 11, 15))
        } else {
            try await requirePickerCondition { rig.pickerItems.contains { $0.label == "Apply Tomorrow, 3:07 PM" } }
            try await rig.press(.returnKey)
            try await rig.waitForCommit { rig.host.start == D.date(2026, 12, 8, 15, 7) }
        }
    }

    @Test func openingAndChoosingADayPreserveTheFieldsTime() async throws {
        let host = PickerHost()
        let today = D.date(2027, 3, 13, 1, 30)
        host.start = today
        host.context = .fixed(now: today, calendar: D.calendar, reduceMotion: true)
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        try await rig.click("start")
        try await requirePickerCondition {
            rig.typedLineIsEditing
                && rig.pickerItems.contains { $0.id == DatePickerIdentifier.time && $0.value == "1:30 AM" }
                && rig.pickerItems.contains {
                    $0.id == DatePickerIdentifier.apply && $0.label == "Apply Today, 1:30 AM"
                }
        }
        let picker = try #require(rig.pickerWindow)
        try await rig.click(at: rig.pickerDayPoint("Sunday, March 14"), in: picker)
        try await requirePickerCondition {
            rig.pickerItems.contains { $0.id == DatePickerIdentifier.time && $0.value == "1:30 AM" }
                && rig.pickerItems.contains {
                    $0.id == DatePickerIdentifier.apply && $0.label == "Apply Tomorrow, 1:30 AM"
                }
        }
        #expect(host.start == today)
        try await rig.clickItem(DatePickerIdentifier.apply)
        try await rig.waitForCommit { host.start == D.date(2027, 3, 14, 1, 30) }
    }

    @Test(arguments: ["typed", "day", "chip"])
    func choosingADayAfterAnInvalidTimeKeepsTheCorrectionAcrossTheSpringGap(_ method: String) async throws {
        let host = PickerHost()
        host.start = D.date(2027, 3, 13, 1, 30)
        host.context = .fixed(now: host.start, calendar: D.calendar)
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        try await rig.clickItem(DatePickerIdentifier.time)
        try await requirePickerCondition { rig.focusedIdentifier == DatePickerIdentifier.time && rig.editedText != nil }
        try await rig.replaceEditedText(with: "25:99")

        func chooseDay() async throws {
            switch method {
            case "typed":
                try await rig.clickItem(DatePickerIdentifier.typedLine)
                try await rig.waitForTypedLine()
                try await rig.replaceEditedText(with: "tomorrow")
            case "day":
                let picker = try #require(rig.pickerWindow)
                try await rig.click(at: rig.pickerDayPoint("Sunday, March 14"), in: picker)
            default:
                try await rig.clickItem(DatePickerIdentifier.chip(.day(.tomorrow)))
            }
        }

        try await chooseDay()
        let error = "Type a time like 2:30 PM."
        try await requirePickerCondition { rig.pickerItems.contains { $0.label == error } }
        try await rig.press(.returnKey)
        #expect(rig.pickerWindow != nil)
        #expect(host.start == D.date(2027, 3, 13, 1, 30))

        try await rig.clickItem(DatePickerIdentifier.time)
        try await requirePickerCondition { rig.focusedIdentifier == DatePickerIdentifier.time && rig.editedText != nil }
        try await rig.replaceEditedText(with: "2:37 AM")
        try await chooseDay()
        try await requirePickerCondition {
            rig.pickerItems.contains { $0.label == "Apply Tomorrow, 3:37 AM" }
                && !rig.pickerItems.contains { $0.label == error }
        }
        try await rig.clickItem(DatePickerIdentifier.apply)
        try await rig.waitForCommit { host.start == D.date(2027, 3, 14, 3, 37) }
    }

    @Test(
        arguments: [
            (.up, "3:10 PM", 15, 10),
            (.down, "3:05 PM", 15, 5),
            (.shiftUp, "4:07 PM", 16, 7),
            (.shiftDown, "2:07 PM", 14, 7),
        ] as [(Key, String, Int, Int)])
    func timeArrowKeysStepTheDraft(_ key: Key, _ time: String, _ hour: Int, _ minute: Int) async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        try await rig.clickItem(DatePickerIdentifier.time)
        try await requirePickerCondition { rig.focusedIdentifier == DatePickerIdentifier.time && rig.editedText != nil }
        try await rig.replaceEditedText(with: "3:07 PM")

        try await rig.press(key)
        try await requirePickerCondition {
            rig.pickerItems.contains {
                $0.id == DatePickerIdentifier.apply && $0.label == "Apply Fri, Dec 11, \(time)"
            }
        }
        #expect(rig.focusedIdentifier == DatePickerIdentifier.time)
        #expect(rig.host.start == D.date(2026, 12, 11, 15))

        try await rig.press(.returnKey)
        try await rig.waitForCommit { rig.host.start == D.date(2026, 12, 11, hour, minute) }
    }

    // MARK: Tab order (D7)

    @Test(arguments: ["start", "range", "due"])
    func tabOrderFollowsFullKeyboardAccess(_ field: String) async throws {
        let host = PickerHost()
        host.context = .fixed(now: D.now, calendar: D.calendar, reduceMotion: true)
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled

        let isRange = field == "range"
        if isRange { host.rangeOpen = true } else { try await rig.click(field) }
        try await rig.waitForTypedLine()
        // The presenter reasserts opening focus on the next run-loop turn after making the popover key.
        await Task.yield()
        var expected = [DatePickerIdentifier.typedLine]
        if fullKeyboardAccess {
            let chips =
                isRange
                ? ["today", "this-week", "last-7-days", "this-month", "last-30-days"]
                : ["today", "tomorrow", "next-monday", "in-a-week"]
            expected += chips.map { "date-picker-chip-\($0)" }
            expected += [DatePickerIdentifier.previousMonth, DatePickerIdentifier.nextMonth]
        }
        expected.append(DatePickerIdentifier.grid)
        if !isRange { expected.append(DatePickerIdentifier.time) }
        if fullKeyboardAccess {
            if field == "due" { expected.append(DatePickerIdentifier.removeDate) }
            expected += [DatePickerIdentifier.cancel, DatePickerIdentifier.apply]
        }
        let actual = try await rig.tabCycle()
        #expect(actual == expected, "\(field); Full Keyboard Access: \(fullKeyboardAccess); \(rig.report)")
    }

    // MARK: Closing and focus back (D6, K9)

    @Test(arguments: ["escape", "cancel", "return"])
    func closingReturnsFocusToTheField(_ closer: String) async throws {
        try await checkClosingReturnsFocusToTheField(closer, reopenRoute: .application)
    }

    @Test func closingWithReturnReopensFromAKeySentToTheOwnedHost() async throws {
        try await checkClosingReturnsFocusToTheField("return", reopenRoute: .ownedWindow)
    }

    private func checkClosingReturnsFocusToTheField(_ closer: String, reopenRoute: PickerKeyRoute) async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        try await rig.typeDifferentStartDraft()
        #expect(rig.host.start == D.date(2026, 12, 11, 15))
        // The window can hide before AppKit finishes closing the popover. Wait for this picker's
        // close notification so the next synthetic key isn't sent during its dismissal.
        let content = try #require(rig.pickerContent)
        let closeObserver = NotificationCenter.default.addObserver(
            forName: NSPopover.didCloseNotification, object: nil, queue: .main
        ) { notification in
            let popover = notification.object as? NSPopover
            MainActor.assumeIsolated {
                if popover?.contentViewController?.view === content { rig.host.didClosePicker = true }
            }
        }
        defer { NotificationCenter.default.removeObserver(closeObserver) }
        switch closer {
        case "escape": try await rig.press(.escape)
        case "cancel": try await rig.clickItem(DatePickerIdentifier.cancel)
        default: try await rig.press(.returnKey)
        }
        if closer == "return" {
            try await rig.waitForCommit { rig.host.start == D.date(2026, 12, 10, 15) }
        }
        try await requirePickerCondition("the picker to close and restore Start focus") {
            rig.host.didClosePicker && rig.pickerWindow == nil && rig.window.isKeyWindow
                && rig.focusedIdentifier == "field-start"
        }
        if closer != "return" {
            #expect(rig.host.start == D.date(2026, 12, 11, 15))
        }
        // The restored field must receive a printable key without another focus request from the fixture.
        // A fresh draft also proves the canceled phrase isn't carried over into the next editing session.
        if closer == "return" {
            print("Date Picker focus original content \(ObjectIdentifier(content))")
            try await rig.pressFocusKey(.character("t"), owner: rig.window, route: reopenRoute)
        } else {
            try await rig.press(.character("t"))
        }
        var observedReopenedEditor = false
        try await requirePickerCondition(
            "the restored field to open a fresh draft from the key, found \(String(reflecting: rig.editedText)) (\(rig.report))"
        ) {
            if closer == "return", !observedReopenedEditor, let text = rig.editedText {
                observedReopenedEditor = true
                print(
                    "Date Picker focus first observed reopened editor text=\(String(reflecting: text)); "
                        + rig.focusEvidence)
            }
            return rig.typedLineIsEditing && rig.editedText == "t"
        }
    }

    @Test func removeDateEmptiesTheFieldAndUndoRestoresIt() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("due")
        try await rig.waitForTypedLine()
        try await rig.clickItem(DatePickerIdentifier.removeDate)
        try await rig.waitForCommit { rig.host.due == nil }
        try await requirePickerCondition("Remove Date to restore focus to the due-date field") {
            rig.window.isKeyWindow && rig.focusedIdentifier == "field-due"
                && rig.window.undoManager?.undoActionName == "Remove Date"
        }
        try await rig.press(.commandZ)
        try await requirePickerCondition("Undo to restore the original due date") {
            rig.host.due == D.date(2026, 12, 11, 15, 0)
        }
        let undo = try #require(rig.window.undoManager)
        try #require(undo.redoActionName == "Remove Date")
        undo.redo()
        try await requirePickerCondition("Redo to clear the due date again") { rig.host.due == nil }
        try await rig.press(.commandZ)
        try await requirePickerCondition("second Undo to restore the original due date") {
            rig.host.due == D.date(2026, 12, 11, 15, 0)
        }
        try await rig.press(.character("t"))
        try await requirePickerCondition("the restored due-date field to receive the next typed key") {
            rig.typedLineIsEditing && rig.editedText == "t"
                && rig.pickerItems.contains { $0.id == DatePickerIdentifier.removeDate }
        }
    }

    @Test func deleteOnTheFieldClearsItAndUndoRestoresIt() async throws {
        let host = PickerHost()
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        let original = D.date(2026, 12, 11, 15)
        try #require(host.due == original)
        host.requestsDueFocus = true
        try await requirePickerCondition("initial Due date focus with no picker open") {
            rig.window.isKeyWindow && host.dueIsFocused && rig.pickerWindow == nil
        }
        try await rig.press(.commandDelete)
        try #require(host.due == original && rig.pickerWindow == nil)
        try await rig.press(.delete)
        try await requirePickerCondition("Delete to clear the date without opening a picker") {
            host.due == nil && rig.pickerWindow == nil
        }
        try await requirePickerCondition("Delete to register Remove Date in the host window") {
            rig.window.undoManager?.undoActionName == "Remove Date"
        }
        try await rig.press(.commandZ)
        try await requirePickerCondition("Undo to restore the original due date") { host.due == original }
        let undo = try #require(rig.window.undoManager)
        try #require(undo.redoActionName == "Remove Date")
        undo.redo()
        try await requirePickerCondition("Redo to clear the due date again") { host.due == nil }
        try await rig.press(.commandZ)
        try await requirePickerCondition("second Undo to restore the original due date") { host.due == original }
        try await rig.press(.character("t"))
        try await requirePickerCondition("the due-date field to receive the next typed key") {
            rig.typedLineIsEditing && rig.editedText == "t"
                && rig.pickerItems.contains { $0.id == DatePickerIdentifier.removeDate }
        }
    }

    @Test(arguments: [true, false])
    func applyWithoutAnUndoManagerOnlyChangesJournalOwnedDates(_ registersUndo: Bool) async throws {
        let host = PickerHost()
        host.dueRegistersUndo = registersUndo
        let rig = try await PickerRig(host: host, hasUndoManager: false)
        defer { rig.close() }
        let original = D.date(2026, 12, 11, 15)
        try #require(host.due == original && rig.window.undoManager == nil)

        try await rig.click("due")
        if !registersUndo {
            try await rig.waitForTypedLine()
            try await rig.type("tomorrow")
            try await requirePickerCondition {
                rig.pickerItems.contains { $0.id == DatePickerIdentifier.apply && $0.label.contains("Tomorrow") }
            }
            try await rig.press(.returnKey)
            try await rig.waitForCommit { host.due == D.date(2026, 12, 8, 15) }
        }
        #expect(rig.pickerWindow == nil)
        #expect(host.due == (registersUndo ? original : D.date(2026, 12, 8, 15)))
    }

    @Test(arguments: [true, false])
    func deleteWithoutAnUndoManagerOnlyClearsJournalOwnedDates(_ registersUndo: Bool) async throws {
        let host = PickerHost()
        host.dueRegistersUndo = registersUndo
        let rig = try await PickerRig(host: host, hasUndoManager: false)
        defer { rig.close() }
        let original = D.date(2026, 12, 11, 15)
        try #require(host.due == original && rig.window.undoManager == nil)
        host.requestsDueFocus = true
        if !registersUndo {
            try await requirePickerCondition("initial Due date focus with no picker open") {
                rig.window.isKeyWindow && host.dueIsFocused && rig.pickerWindow == nil
            }
        }
        try await rig.press(.delete)
        #expect(host.due == (registersUndo ? original : nil))
        #expect(rig.pickerWindow == nil)
        if registersUndo {
            #expect(!host.dueIsFocused)
        }
    }

    @Test func aDayClickInDateModeAppliesAndCloses() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("day")
        try await rig.waitForTypedLine()
        let picker = try #require(rig.pickerWindow)
        let start = try rig.pickerDayPoint("Saturday, December 12")
        let outside = NSPoint(x: start.x + DatePickerLayout.cellWidth / 2 + 4, y: start.y)
        try #require(picker.contentView?.frame.contains(outside) == true)

        try await rig.postMouse(.leftMouseDown, at: start, in: picker)
        try await rig.postMouse(.leftMouseDragged, at: outside, in: picker)
        try await rig.postMouse(.leftMouseUp, at: outside, in: picker)
        try #require(rig.pickerWindow === picker && picker.isKeyWindow)
        #expect(rig.host.day == D.date(2026, 12, 7))
        #expect(rig.host.dayWrites == 0)

        try await rig.clickItem(label: "Wednesday, December 9")
        try await rig.waitForCommit { rig.host.day == D.date(2026, 12, 9) }
        #expect(rig.host.dayWrites == 1)
        try await requirePickerCondition("the host window to regain key status") { rig.window.isKeyWindow }
        try await rig.press(.character("t"))
        try await requirePickerCondition("the date-only field to receive the next typed key (\(rig.report))") {
            rig.typedLineIsEditing && rig.editedText == "t" && rig.mode == .date
        }
    }

    @Test func aSecondClickOnTheFieldClosesItAndKeepsItClosed() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        try await rig.typeDifferentStartDraft()
        let firstPicker = try #require(rig.pickerWindow)
        let firstPickerFrame = firstPicker.frame
        let anchorFrame = try rig.screenFrame("start")
        let content = try #require(rig.pickerContent)
        let trace = PickerClickTrace()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
            trace.mouse.append(PickerClickTrace.describe(event))
            return event
        }
        let center = NotificationCenter.default
        let tokens = [NSPopover.willCloseNotification, NSPopover.didCloseNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { notification in
                let popover = notification.object as? NSPopover
                MainActor.assumeIsolated {
                    guard popover?.contentViewController?.view === content else { return }
                    trace.close.append("\(name.rawValue): \(PickerClickTrace.describe(NSApp.currentEvent))")
                }
            }
        }
        defer {
            if let monitor { NSEvent.removeMonitor(monitor) }
            for token in tokens { center.removeObserver(token) }
        }
        try await rig.click("start")
        try await requirePickerCondition(
            """
            the second click to close the picker (host=\(rig.window.windowNumber), anchor=\(anchorFrame),
            first picker=\(firstPicker.windowNumber) \(firstPickerFrame), remaining=\(rig.pickerWindows.map(\.windowNumber)),
            mouse=\(trace.mouse), close=\(trace.close))
            """
        ) { rig.pickerWindow == nil }
        try await Task.sleep(for: .milliseconds(600))
        #expect(rig.pickerWindow == nil, "the click's own tap reopened it")
        #expect(rig.host.start == D.date(2026, 12, 11, 15, 0))
    }

    @Test func aClickOutsideCancelsAndLeavesFocusAlone() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        try await rig.typeDifferentStartDraft()
        let picker = try #require(rig.pickerWindow)
        let target = try rig.screenFrame("outside")
        try #require(!picker.frame.intersects(target))
        try await rig.click("outside")
        try await requirePickerCondition {
            rig.pickerWindow == nil && rig.window.isKeyWindow && rig.focusedIdentifier == "outside-target"
        }
        #expect(rig.host.start == D.date(2026, 12, 11, 15, 0))
    }

    // MARK: One at a time

    @Test func openingAnotherPickerClosesTheFirst() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        let first = try #require(rig.pickerWindow)
        try #require(first.isKeyWindow && rig.typedLineIsEditing, "\(rig.report)")
        // AppKit can report key status on both a transient child and its host. The child owns this editor.
        for character in "tomorrow" {
            first.sendEvent(Key.character(String(character)).event(in: first))
        }
        try await requirePickerCondition("the first picker to retain its typed draft (\(rig.report))") {
            rig.pickerWindow === first && first.isKeyWindow && rig.typedLineIsEditing
                && (first.firstResponder as? NSTextView)?.string == "tomorrow"
        }

        rig.host.rangeOpen = true
        try await requirePickerCondition {
            rig.pickerWindows.count == 1 && rig.typedLineIsEditing && rig.mode == .range
        }
        #expect(!first.isVisible)
        #expect(rig.focusedIdentifier == DatePickerIdentifier.typedLine)
        #expect(rig.host.start == D.date(2026, 12, 11, 15, 0))
    }

    @Test func removingTheAnchorClosesItsPopover() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        rig.host.rangeOpen = true
        try await requirePickerCondition { rig.pickerWindow != nil }
        let retired = try #require(rig.pickerWindow)
        rig.host.showsRange = false
        try await requirePickerCondition(
            "the removed anchor to close its picker (rangeOpen=\(rig.host.rangeOpen), \(rig.report))"
        ) {
            !retired.isVisible && rig.pickerWindow == nil && !rig.host.rangeOpen
        }
        rig.host.frames["range"] = nil
        rig.host.showsRange = true
        try await requirePickerCondition { rig.host.frames["range"] != nil && rig.window.isKeyWindow }
        #expect(rig.pickerWindow == nil)

        rig.host.rangeOpen = true
        try await rig.waitForTypedLine()
        #expect(rig.pickerWindow !== retired)
        #expect(rig.host.rangeOpen)
    }

    @Test func applyingWhileTheAnchorDisappearsCommitsOnce() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        rig.host.rangeOpen = true
        try await rig.waitForTypedLine()
        let content = try #require(rig.pickerContent)
        let expected = try #require(rig.host.rangeState.range)
        let observer = NotificationCenter.default.addObserver(
            forName: NSPopover.willCloseNotification, object: nil, queue: .main
        ) { notification in
            let popover = notification.object as? NSPopover
            MainActor.assumeIsolated {
                if popover?.contentViewController?.view === content { rig.host.showsRange = false }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        try await rig.press(.returnKey)
        try await rig.waitForCommit { !rig.host.showsRange && rig.host.range == expected }
        #expect(rig.host.rangeWrites == 1)
    }

    // MARK: Size, surface, appearance and motion (D6)

    @Test func contentHasEachModesFixedSize() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        for (field, mode) in [("day", DatePickerState.Mode.date), ("start", .dateAndTime)] {
            try await rig.click(field)
            try await rig.waitForTypedLine()
            let content = try #require(rig.pickerContent)
            #expect(
                content.frame.size
                    == NSSize(width: DatePickerLayout.width, height: DatePickerLayout.contentHeight(for: mode)))
            try await rig.press(.escape)
            try await requirePickerCondition { rig.pickerWindow == nil }
        }
        rig.host.rangeOpen = true
        try await rig.waitForTypedLine()
        #expect(
            rig.pickerContent?.frame.size
                == NSSize(width: DatePickerLayout.width, height: DatePickerLayout.contentHeight(for: .range)))
    }

    @Test func pagingTypingAndSettlingNeverResizeIt() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("start")
        try await rig.waitForTypedLine()
        let frame = try #require(rig.pickerWindow?.frame)
        try await rig.press(.down)
        try await requirePickerCondition("the mounted calendar grid to take focus (\(rig.report))") {
            rig.focusedIdentifier == DatePickerIdentifier.grid
        }
        for _ in 0..<12 {
            try await rig.press(.pageDown)
            #expect(rig.pickerWindow?.frame == frame)
        }
        #expect(rig.pickerItems.contains { $0.label == "December 2027" }, "\(rig.report)")
        try await rig.clickItem(DatePickerIdentifier.typedLine)
        try await rig.waitForTypedLine()
        for character in "blue moonx" {
            try await rig.type(String(character))
            #expect(rig.pickerWindow?.frame == frame)
        }
        try await requirePickerCondition {
            rig.pickerItems.contains { $0.label.contains("Halo can't read that as a date") }
        }
        #expect(rig.pickerWindow?.frame == frame)
    }

    @Test func rangePickerTodayKeyReturnsFromAnotherMonthWithoutApplying() async throws {
        try await checkRangePickerTodayKey(downRoute: .application)
    }

    @Test func rangePickerTodayKeyAfterDownSentToTheOwnedPicker() async throws {
        try await checkRangePickerTodayKey(downRoute: .ownedWindow)
    }

    private func checkRangePickerTodayKey(downRoute: PickerKeyRoute) async throws {
        let host = PickerHost()
        let march = DateInterval(start: D.date(2027, 3, 8), end: D.date(2027, 3, 11))
        host.rangeState = DatePickerState(range: march, now: D.now, calendar: D.calendar)
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        host.rangeOpen = true
        try await rig.waitForTypedLine()
        try await requirePickerCondition("the opening month to be March 2027") {
            rig.pickerItems.contains { $0.label == "March 2027" }
        }

        try await rig.leaveTypedLineWithDownArrow(tracing: downRoute)
        try await rig.press(.character("t"))
        let expected = DateInterval(start: D.date(2026, 12, 7), end: D.date(2026, 12, 8))
        try await requirePickerCondition("T to show December and select only today") {
            rig.pickerItems.contains { $0.label == "December 2026" } && host.rangeState.range == expected
        }
        #expect(host.range == nil)
        try await rig.press(.returnKey)
        try await rig.waitForCommit { host.range == expected }
    }

    @Test func releasingARangeDragOutsideKeepsTheHighlightedDays() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        rig.host.rangeOpen = true
        try await rig.waitForTypedLine()
        let picker = try #require(rig.pickerWindow)
        let start = try rig.pickerDayPoint("Wednesday, December 2")
        let end = try rig.pickerDayPoint("Saturday, December 5")
        let outside = NSPoint(x: end.x + DatePickerLayout.cellWidth / 2 + 4, y: end.y)
        let expected = DateInterval(start: D.date(2026, 12, 2), end: D.date(2026, 12, 6))

        // AppKit's application queue can rewrite the synthetic coordinates in a native popover.
        try await rig.postMouse(.leftMouseDown, at: start, in: picker, direct: true)
        do {
            try await rig.postMouse(.leftMouseDragged, at: end, in: picker, direct: true)
            try await requirePickerCondition(
                "the sampled drag to select \(expected) (actual \(String(describing: rig.host.rangeState.range)), "
                    + "dragging=\(rig.host.rangeState.dragging), start=\(start), end=\(end), \(rig.report))"
            ) {
                rig.host.rangeState.range == expected
            }
            #expect(rig.host.rangeState.dragging)
            #expect(rig.host.rangeState.gridModel.position(of: D.date(2026, 12, 4)) == .inRange)
            try await rig.postMouse(.leftMouseDragged, at: outside, in: picker, direct: true)
        } catch {
            try? await rig.postMouse(.leftMouseUp, at: outside, in: picker, direct: true)
            throw error
        }
        try await rig.postMouse(.leftMouseUp, at: outside, in: picker, direct: true)
        try await requirePickerCondition { !rig.host.rangeState.dragging }
        #expect(rig.host.rangeState.rangeLine == "Dec 2 to 5 · 4 days")
        #expect(rig.host.range == nil)

        try await rig.press(.returnKey)
        try await rig.waitForCommit { rig.host.range == expected }
    }

    @Test func aNewNowAndNewMarksWhileOpenRedrawWithoutResizing() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("day")
        try await rig.waitForTypedLine()
        let frame = try #require(rig.pickerWindow?.frame)
        let field = try rig.point("day")
        #expect(rig.pickerItems.contains { $0.label == "Monday, December 7, today, selected, has items" })

        rig.host.context = .fixed(now: D.date(2026, 12, 8, 0, 5), calendar: D.calendar)
        rig.host.marks.insert(D.date(2026, 12, 9))
        try await requirePickerCondition { rig.pickerItems.contains { $0.label == "Tuesday, December 8, today" } }
        try await requirePickerCondition { rig.pickerItems.contains { $0.label == "Wednesday, December 9, has items" } }
        #expect(rig.pickerItems.contains { $0.label == "Monday, December 7, selected, has items" })
        // "Today" became a longer label, so the field's center moved; macOS 27.3 keeps the popover centered on it.
        let moved = try #require(rig.pickerWindow?.frame)
        let shift = try rig.point("day").x - field.x
        #expect(moved.size == frame.size && moved.minY == frame.minY)
        #expect(moved.minX == frame.minX || abs(moved.minX - frame.minX - shift) <= 1)
    }

    @Test func anOpenRangePickerRefreshesItsZoneAndRequestsMarksAfterPaging() async throws {
        let host = PickerHost()
        let instant = D.date(2026, 12, 8, 0, 30)
        host.context = .fixed(now: instant, calendar: D.calendar, reduceMotion: true)
        host.rangeState = DatePickerState(range: nil, now: instant, calendar: D.calendar)
        let pending = host.rangeState.applyValue
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        host.rangeOpen = true
        try await rig.waitForTypedLine()
        let frame = try #require(rig.pickerWindow?.frame)
        #expect(host.rangeState.isSelected(.range(.last7Days)))

        var west = D.calendar
        west.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let mark = west.startOfDay(for: instant)
        host.marks = [mark]
        host.context = .fixed(now: instant, calendar: west, reduceMotion: true)
        try await requirePickerCondition { host.rangeState.today == mark && host.rangeState.marks.contains(mark) }
        try await requirePickerCondition {
            rig.pickerItems.contains { $0.label == "Monday, December 7, today, in range, has items" }
        }
        #expect(host.rangeState.applyValue == pending)
        #expect(!host.rangeState.isSelected(.range(.last7Days)))
        #expect(host.rangeState.gridModel.title == "December 2026")
        #expect(host.rangeMarkRequests.last?.start == west.date(from: DateComponents(year: 2026, month: 11, day: 29)))
        #expect(rig.pickerWindow?.frame == frame)

        try await rig.press(.down)
        try await requirePickerCondition("the mounted range grid to take focus (\(rig.report))") {
            rig.focusedIdentifier == DatePickerIdentifier.grid
        }
        try await rig.press(.pageDown)
        let januaryLead = west.date(from: DateComponents(year: 2026, month: 12, day: 27))
        try await requirePickerCondition { host.rangeMarkRequests.last?.start == januaryLead }
        #expect(host.rangeState.gridModel.title == "January 2027")
        #expect(host.rangeState.applyValue == pending)
        #expect(rig.pickerWindow?.frame == frame)
    }

    @Test func theContentFollowsTheWindowsAppearance() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        for (name, expected) in [(NSAppearance.Name.darkAqua, NSAppearance.Name.darkAqua), (.aqua, .aqua)] {
            rig.window.appearance = NSAppearance(named: name)
            try await PickerRig.clickInside(rig.window, at: rig.point("start"))
            try await rig.waitForTypedLine()
            let content = try #require(rig.pickerContent)
            #expect(content.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected)
            try await rig.press(.escape)
            try await requirePickerCondition { rig.pickerWindow == nil }
        }
    }

    @Test func theContextsFlagsAndMarksReachTheStateOnOpen() async throws {
        let host = PickerHost()
        host.context = .fixed(now: D.now, calendar: D.calendar, increaseContrast: true, reduceMotion: true)
        let rig = try await PickerRig(host: host)
        defer { rig.close() }
        rig.host.rangeOpen = true
        try await requirePickerCondition { rig.pickerWindow != nil }
        try await requirePickerCondition { rig.host.rangeState.reduceMotion && rig.host.rangeState.increaseContrast }
        #expect(rig.host.rangeState.marks.contains(D.date(2026, 12, 7)), "the marks were asked on open")
    }

    // MARK: Nested picker (D6, K10)

    @Test func aPickerInsideAPopoverClosesAlone() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        let parent = try await rig.showParentPopover()
        defer { parent.close() }
        let parentWindow = try #require(rig.parentWindow)

        try await rig.click(at: rig.innerFieldPoint(), in: parentWindow)
        try await rig.waitForTypedLine()
        try await rig.typeDifferentStartDraft(phase: "initial nested picker before Escape")
        try await rig.press(.escape)
        try await requirePickerCondition { rig.pickerWindow == nil }
        #expect(parent.isShown, "Esc closed the parent popover too")
        try await requirePickerCondition("the Inner field in its parent popover to regain focus (\(rig.report))") {
            parentWindow.isKeyWindow && rig.focusedIdentifier(in: parentWindow) == "field-inner"
        }
        #expect(rig.host.inner == D.date(2026, 12, 11, 15, 0))

        // A click on the parent closes the picker as a click outside and leaves the parent open.
        try await PickerRig.clickInside(parentWindow, at: rig.innerFieldPoint())
        try await rig.waitForTypedLine()
        try await rig.typeDifferentStartDraft(phase: "reopened nested picker before outside click")
        try await rig.click(at: NSPoint(x: 20, y: 12), in: parentWindow)
        try await requirePickerCondition { rig.pickerWindow == nil }
        #expect(parent.isShown)
        #expect(rig.host.inner == D.date(2026, 12, 11, 15, 0))
    }

    // MARK: Accessibility elements (D14)

    @Test func timeRowNamesTheZoneAndBothSteppers() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        try await rig.click("due")
        try await rig.waitForTypedLine()
        let items = rig.pickerItems
        #expect(items.contains { $0.label == "Pacific Standard Time" })
        #expect(items.contains { $0.label == "Later by 5 minutes" && $0.role == NSAccessibility.Role.button.rawValue })
        let earlier = items.first { $0.label == "Earlier by 5 minutes" }
        #expect(earlier?.role == NSAccessibility.Role.button.rawValue)
    }

    @Test func theHostedElementsCarryTheirStrings() async throws {
        let rig = try await PickerRig()
        defer { rig.close() }
        if AXIsProcessTrusted() {
            let field = try #require(rig.windowItems.first { $0.id == "field-start" }, "\(rig.windowItems)")
            #expect(field.role == NSAccessibility.Role.button.rawValue)
            #expect(field.label == "Start")
            #expect(field.value == "Fri, Dec 11, 3:00 PM")
            #expect(field.hint == "Opens a calendar.")
            #expect(field.children == 0, "the field is one element")
        }

        try await rig.click("start")
        try await rig.waitForTypedLine()
        #expect(rig.pickerItems.first { $0.id == DatePickerIdentifier.grid }?.label == "December 2026")
        #expect(rig.pickerItems.first { $0.id == DatePickerIdentifier.apply }?.label == "Apply Fri, Dec 11, 3:00 PM")
        try await rig.press(.escape)
        try await requirePickerCondition { rig.pickerWindow == nil }

        try await rig.click("day")
        try await rig.waitForTypedLine()
        #expect(rig.pickerItems.contains { $0.label == "Monday, December 7, today, selected, has items" })
    }

    // MARK: Screen edges (D6, K2): gated, because they depend on the runner's screen

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func popoverFlipsAboveAtScreenBottom() async throws {
        let visible = try #require(NSScreen.main?.visibleFrame)
        let rig = try await PickerRig(
            edge: .bottom,
            place: { window in
                window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2, y: visible.minY + 8))
            })
        defer { rig.close() }
        let field = try await rig.visibleEdgeField(in: visible)
        try #require((0..<100).contains(field.minY - visible.minY), "the field is within 100 pt of the bottom")
        try await rig.click("edge")
        try await rig.waitForTypedLine()
        let popover = try #require(rig.pickerWindow?.frame)
        #expect(popover.minY >= field.maxY - 1, "the popover sits above its field: \(popover) over \(field)")
        #expect(visible.contains(popover), "\(popover) leaves \(visible)")
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func popoverShiftsInsideTheScreenAtTheRightEdge() async throws {
        let visible = try #require(NSScreen.main?.visibleFrame)
        let rig = try await PickerRig(
            edge: .trailing,
            place: { window in
                window.setFrameOrigin(NSPoint(x: visible.maxX - window.frame.width, y: visible.midY))
            })
        defer { rig.close() }
        let field = try await rig.visibleEdgeField(in: visible)
        try #require((0..<40).contains(visible.maxX - field.maxX), "the field is within 40 pt of the right edge")
        try await rig.click("edge")
        try await rig.waitForTypedLine()
        let popover = try #require(rig.pickerWindow?.frame)
        #expect(visible.contains(popover), "\(popover) leaves \(visible)")
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func popoverShiftsInsideTheScreenAtTheLeftEdge() async throws {
        let visible = try #require(NSScreen.main?.visibleFrame)
        let rig = try await PickerRig(
            edge: .leading,
            place: { window in
                window.setFrameOrigin(NSPoint(x: visible.minX, y: visible.midY))
            })
        defer { rig.close() }
        let field = try await rig.visibleEdgeField(in: visible)
        try #require((0..<40).contains(field.minX - visible.minX), "the field is within 40 pt of the left edge")
        try await rig.click("edge")
        try await rig.waitForTypedLine()
        let popover = try #require(rig.pickerWindow?.frame)
        #expect(visible.contains(popover), "\(popover) leaves \(visible)")
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func popoverExtendsPastAShortWindow() async throws {
        let visible = try #require(NSScreen.main?.visibleFrame)
        let rig = try await PickerRig(
            edge: .bottom, height: 320,
            place: { window in
                window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2, y: visible.midY))
            })
        defer { rig.close() }
        let field = try await rig.visibleEdgeField(in: visible)
        try #require(
            (0..<100).contains(field.minY - rig.window.frame.minY), "the field is near the bottom of its host")
        try await rig.click("edge")
        try await rig.waitForTypedLine()
        let popover = try #require(rig.pickerWindow?.frame)
        #expect(!rig.window.frame.contains(popover), "the popover is its own window, never clipped to Halo's")
        #expect(popover.minY < rig.window.frame.minY, "\(popover) does not extend past \(rig.window.frame)")
        #expect(visible.contains(popover))
    }
}

// MARK: Rig

private enum PickerKeyRoute: String {
    case application
    case ownedWindow
}

@Suite(.serialized) @MainActor struct PickerRigLifecycleTests {
    @Test func failedActivationClosesTheOrderedWindow() async throws {
        var fixture: NSWindow?
        await #expect(throws: ActivationFailure.self) {
            _ = try await PickerRig(activate: { window in
                fixture = window
                #expect(window.isVisible)
                throw ActivationFailure.forced
            })
        }
        let window = try #require(fixture)
        defer { window.close() }
        #expect(!window.isVisible)
    }

    @Test func teardownClosesOnlyOwnedPickerDescendants() async throws {
        let rig = try await PickerRig(activate: { _ in })
        let parent = fixtureWindow()
        let owned = fixtureWindow()
        let unrelated = fixtureWindow()
        defer {
            rig.close()
            parent.close()
            owned.close()
            unrelated.close()
        }
        for picker in [owned, unrelated] {
            picker.contentView = LifecycleDatePickerPopoverRoot(frame: NSRect(x: 0, y: 0, width: 80, height: 80))
            picker.orderFront(nil)
            try #require(PickerRig.isPicker(picker) && picker.isVisible)
        }
        parent.orderFront(nil)
        rig.window.addChildWindow(parent, ordered: .above)
        parent.addChildWindow(owned, ordered: .above)
        #expect(rig.pickerWindows == [owned])
        rig.close()
        #expect(!owned.isVisible)
        #expect(unrelated.isVisible)
    }

    private func fixtureWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 80, height: 80), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    // Gives both synthetic windows the same picker-content marker, so only ownership can distinguish them.
    private final class LifecycleDatePickerPopoverRoot: NSView {}
    private enum ActivationFailure: Error { case forced }
}

/// A key window holding the test fields, on a fixed clock and calendar.
@MainActor final class PickerRig {
    static let zone = TimeZone(identifier: "America/New_York")!
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = 1
        return calendar
    }()
    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
    static let now = date(2026, 12, 7, 18, 44)

    let host: PickerHost
    let window: NSWindow
    let hosting: NSView
    private var parentHosting: NSView?
    private var eventNumber = 1

    /// The fields window, or with `edge` a small window holding one field ("edge") at that edge, placed by `place`.
    init(
        host: PickerHost = PickerHost(), edge: Edge? = nil, height: CGFloat = 160, hasUndoManager: Bool = true,
        activate: ((NSWindow) async throws -> Void)? = nil, place: ((NSWindow) -> Void)? = nil
    ) async throws {
        self.host = host
        let size = edge == nil ? NSSize(width: 560, height: 520) : NSSize(width: 360, height: height)
        hosting =
            if let edge {
                NSHostingView(rootView: EdgeHostView(host: host, edge: edge, size: size))
            } else {
                NSHostingView(rootView: PickerHostView(host: host))
            }
        let rect = NSRect(origin: NSPoint(x: 240, y: 240), size: size)
        if hasUndoManager {
            window = NSWindow(contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        } else {
            window = PickerWindowWithoutUndo(
                contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        }
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hosting
        place?(window)
        window.makeKeyAndOrderFront(nil)
        do {
            if let activate {
                try await activate(window)
            } else {
                try await Self.activate(window)
            }
        } catch {
            close()
            throw error
        }
    }

    /// Activation is a request another app may hold off for a moment (a snapshot run in another worktree); ask
    /// again until the window is key.
    static func activate(_ window: NSWindow) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: waitLimit(.seconds(20)))
        while clock.now < deadline {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(250))
            if NSApp.isActive && window.isKeyWindow { break }
        }
        try #require(window.isKeyWindow, "the test window never became key; another app kept the focus")
        try await Task.sleep(for: .milliseconds(300))
    }

    func close() {
        for picker in pickerWindows.reversed() { picker.close() }
        window.close()
    }

    // MARK: Windows

    /// The shown picker popover windows, innermost last.
    var pickerWindows: [NSWindow] {
        func descendants(of parent: NSWindow) -> [NSWindow] {
            (parent.childWindows ?? []).flatMap { [$0] + descendants(of: $0) }
        }
        return descendants(of: window).filter { $0.isVisible && Self.isPicker($0) }
    }
    var pickerWindow: NSWindow? { pickerWindows.last }

    /// The window can become invisible before AppKit's close callback delivers Apply to the binding.
    func waitForCommit(sourceLocation: SourceLocation = #_sourceLocation, _ isCommitted: () -> Bool) async throws {
        try await requirePickerCondition("the exact commit after closing", sourceLocation: sourceLocation) {
            pickerWindow == nil && isCommitted()
        }
    }

    static func isPicker(_ window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        return ([content] + allViews(in: content)).contains(where: isPickerContent)
    }

    private static func isPickerContent(_ view: NSView) -> Bool {
        String(describing: Swift.type(of: view)).contains("DatePickerPopoverRoot")
    }

    /// The hosted picker content of the innermost picker.
    var pickerContent: NSView? {
        guard let content = pickerWindow?.contentView else { return nil }
        return ([content] + allViews(in: content)).first(where: Self.isPickerContent)
    }

    var mode: DatePickerState.Mode? {
        guard let content = pickerWindow?.contentView,
            let line = textField(DatePickerIdentifier.typedLine, in: content)
        else { return nil }
        if (line.placeholderString ?? line.placeholderAttributedString?.string) == DatePickerState.rangePlaceholder {
            return .range
        }
        return textField(DatePickerIdentifier.time, in: content) == nil ? .date : .dateAndTime
    }

    private func fieldID(_ field: NSTextField) -> String? {
        let id = field.accessibilityIdentifier()
        if id == DatePickerIdentifier.typedLine || id == DatePickerIdentifier.time { return id }
        switch field.placeholderString ?? field.placeholderAttributedString?.string {
        case DatePickerState.datePlaceholder, DatePickerState.rangePlaceholder: return DatePickerIdentifier.typedLine
        case "Time": return DatePickerIdentifier.time
        default: return nil
        }
    }

    private func textField(_ id: String, in content: NSView) -> NSTextField? {
        allViews(in: content).compactMap { $0 as? NSTextField }.first {
            $0.isEditable && !$0.isHiddenOrHasHiddenAncestor && fieldID($0) == id
        }
    }

    private var nativeEditingFieldID: String? {
        guard let picker = pickerWindow, picker.isKeyWindow, let editor = picker.firstResponder as? NSTextView,
            let content = picker.contentView
        else { return nil }
        if let field = (allViews(in: content).compactMap { $0 as? NSTextField }).first(where: {
            $0.currentEditor() === editor
        }), let id = fieldID(field) {
            return id
        }
        // SwiftUI may own the editor directly. Match its insertion caret to the mounted control's semantic frame.
        let caret = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
        guard caret.height > 0 else { return nil }
        let matches = pickerItems.filter {
            ($0.id == DatePickerIdentifier.typedLine || $0.id == DatePickerIdentifier.time)
                && $0.frame.contains(NSPoint(x: caret.midX, y: caret.midY))
        }
        return Set(matches.map(\.id)).count == 1 ? matches.first?.id : nil
    }

    var typedLineIsEditing: Bool {
        guard let picker = pickerWindow, nativeEditingFieldID == DatePickerIdentifier.typedLine else { return false }
        return !AXIsProcessTrusted() || accessibilityFocusID(in: picker) == DatePickerIdentifier.typedLine
    }

    func waitForTypedLine(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await requirePickerCondition("native typed-line editor (\(report))", sourceLocation: sourceLocation) {
            typedLineIsEditing
        }
    }

    /// AppKit can report the host as key while the picker owns its field editor.
    var editedText: String? { (pickerWindow?.firstResponder as? NSTextView)?.string }

    private var unresolvedFocusLookup: String?

    var report: String {
        let unresolvedLookup = unresolvedFocusLookup ?? "no unresolved focus lookup"
        let key = NSApp.keyWindow.map { "window \($0.windowNumber), \(responderReport($0))" } ?? "no key window"
        let picker = pickerWindow.map { "window \($0.windowNumber), \(responderReport($0))" } ?? "none"
        let editor = pickerWindow?.firstResponder as? NSTextView
        let caret = editor.map { $0.firstRect(forCharacterRange: $0.selectedRange(), actualRange: nil) }
        let fields = pickerItems.filter {
            $0.id == DatePickerIdentifier.typedLine || $0.id == DatePickerIdentifier.time
        }
        .map { "\($0.id) \($0.frame)" }
        let focusWindow = pickerWindow ?? parentWindow ?? window
        let processFocus = AXItem.focusedControl(in: focusWindow)
        let nativeFocus = nativeAccessibilityFocusID(in: focusWindow)
        return
            """
            \(key); owned picker \(picker); native field \(nativeEditingFieldID ?? "nil"); caret \(String(describing: caret));
            assertion focus lookup \(unresolvedLookup);
            controls \(fields); focus window \(focusWindow.windowNumber) \(focusWindow.frame);
            self AX focus status \(processFocus.status.rawValue), id \(processFocus.id ?? "nil"), path \(processFocus.path);
            AppKit AX focus \(nativeFocus ?? "nil"); AX trusted \(AXIsProcessTrusted())
            """
    }

    // MARK: Accessibility

    /// The focused accessibility control in the owned window, including SwiftUI's key-view proxies.
    private func accessibilityFocusID(in window: NSWindow) -> String? {
        AXItem.focusedControl(in: window).id ?? nativeAccessibilityFocusID(in: window)
    }

    private func nativeAccessibilityFocusID(in window: NSWindow) -> String? {
        identifier(of: window.accessibilityFocusedUIElement, in: window)
            ?? identifier(of: NSApp.accessibilityFocusedUIElement, in: window)
    }

    private func identifier(of focused: Any?, in window: NSWindow) -> String? {
        var element = focused as? any NSAccessibilityProtocol
        for _ in 0..<8 {
            guard let current = element else { return nil }
            let frame = current.accessibilityFrame()
            let hasWindow = current.accessibilityWindow() as? NSWindow === window
            if let id = current.accessibilityIdentifier(), !id.isEmpty,
                hasWindow || (!frame.isEmpty && window.frame.contains(frame))
            {
                return id
            }
            element = current.accessibilityParent() as? any NSAccessibilityProtocol
        }
        return nil
    }

    var focusedIdentifier: String? {
        focusedIdentifier(in: pickerWindow ?? parentWindow ?? window)
    }

    func focusedIdentifier(in target: NSWindow) -> String? {
        unresolvedFocusLookup = nil
        let targetIsKey = target.isKeyWindow
        var firstQuery = "not read"
        var retryQuery = "not attempted"

        func recordUnresolved(_ reason: String) -> String? {
            unresolvedFocusLookup =
                "target=\(target.windowNumber) isKey=\(targetIsKey), reason=\(reason), first AX=\(firstQuery), retry=\(retryQuery)"
            return nil
        }

        guard targetIsKey else { return recordUnresolved("target was not key") }
        let trusted = AXIsProcessTrusted()
        if !trusted, target === pickerWindow, let nativeEditingFieldID { return nativeEditingFieldID }
        let initial = AXItem.focusedControl(in: target)
        if let id = initial.id ?? nativeAccessibilityFocusID(in: target) { return id }
        firstQuery = "status \(initial.status.rawValue), id \(initial.id ?? "nil"), path \(initial.path)"

        func canRetry(ownedPicker: NSWindow?, appKey: NSWindow?) -> Bool {
            guard target === ownedPicker, target.isKeyWindow, let appKey else { return false }
            // AppKit can report the host as the application key window while its popover still owns focus.
            return appKey === target || appKey.childWindows?.contains { $0 === target } == true
        }

        let retryPicker = pickerWindow
        let retryKey = target === retryPicker ? NSApp.keyWindow : nil
        if canRetry(ownedPicker: retryPicker, appKey: retryKey) {
            // Reading the mounted controls can expose SwiftUI's focused key-view proxy in the process AX tree.
            _ = pickerItems
            let refreshedPicker = pickerWindow
            let refreshedKey = target === refreshedPicker ? NSApp.keyWindow : nil
            guard canRetry(ownedPicker: refreshedPicker, appKey: refreshedKey) else {
                retryQuery =
                    "mounted, then owned=\(refreshedPicker?.windowNumber ?? -1) appKey=\(refreshedKey?.windowNumber ?? -1)"
                return recordUnresolved("window identity changed during materialization")
            }
            let retry = AXItem.focusedControl(in: target)
            if let id = retry.id {
                print(
                    "Date Picker AX focus resolved after reading mounted controls: \(id), "
                        + "owned=\(target.windowNumber) appKey=\(refreshedKey?.windowNumber ?? -1)")
                return id
            }
            retryQuery = "status \(retry.status.rawValue), id \(retry.id ?? "nil"), path \(retry.path)"
        } else {
            retryQuery =
                "guard blocked, owned=\(retryPicker?.windowNumber ?? -1) appKey=\(retryKey?.windowNumber ?? -1)"
        }

        // A trusted process must resolve focus through AX; the host's own focus state is only the untrusted fallback.
        guard !trusted else { return recordUnresolved("trusted native and self AX unresolved") }
        if target === window, pickerWindow == nil {
            if host.startIsFocused { return "field-start" }
            if host.dueIsFocused { return "field-due" }
            if let field = editedField(window), field.placeholderString == "Outside picker" { return "outside-target" }
        }
        return recordUnresolved("native and self AX unresolved")
    }

    var pickerItems: [AXItem] {
        guard let picker = pickerWindow else { return [] }
        return pickerItems(in: picker, processItems: AXItem.picker(in: picker).items)
    }

    func pickerItems(in picker: NSWindow, processItems: [AXItem]) -> [AXItem] {
        if processItems.contains(where: { $0.id == DatePickerIdentifier.apply }) { return processItems }
        // Native and SwiftUI controls can be exposed by different roots on different macOS versions.
        var roots: [Any] = [picker]
        if let content = picker.contentView { roots.append(content) }
        roots.append(picker.parent ?? window)
        for root in roots {
            let items = AXItem.tree(root, includeNativeSubviews: true, pickerFrame: picker.frame)
            if !items.isEmpty { return items }
        }
        return processItems
    }
    /// Describe each fixture root separately when the real Apply lookup fails.
    func applyLookupReport(in picker: NSWindow, process: (items: [AXItem], focusedWindowStatus: AXError)) -> String {
        func summary(_ items: [AXItem]) -> String {
            let roles = Set(items.map(\.role).filter { !$0.isEmpty }).sorted()
            let ids = Set(items.map(\.id).filter { !$0.isEmpty }).sorted()
            let labels = items.map(\.label).filter { !$0.isEmpty }
            let buttons = items.filter { $0.role == NSAccessibility.Role.button.rawValue }.map(\.description)
            return
                "items=\(items.count), roles=\(roles), ids=\(ids), named=\(labels.count), sample=\(Array(labels.prefix(6))), buttons=\(buttons)"
        }
        let owned = summary(AXItem.tree(picker, includeNativeSubviews: true))
        let content = picker.contentView.map { summary(AXItem.tree($0, includeNativeSubviews: true)) } ?? "no content"
        let parent = summary(AXItem.tree(picker.parent ?? window, includeNativeSubviews: true))
        let focused = "AXFocusedWindow status=\(process.focusedWindowStatus.rawValue), \(summary(process.items))"
        return "\(report); picker: \(owned); content: \(content); parent: \(parent); focused AX popover: \(focused)"
    }

    /// The host window's elements: AppKit's tree of the hosting view, then the process AX tree of the window, where
    /// SwiftUI exposes its controls once an AX client reads them.
    var windowItems: [AXItem] { AXItem.tree(hosting) + AXItem.processTree(of: window) }

    /// Presses Tab until focus comes back to the typed line, recording each focused element.
    func tabCycle() async throws -> [String] {
        let picker = try #require(pickerWindow)
        let first = try #require(focusedIdentifier(in: picker), "Unidentified opening focus: \(report)")
        try #require(first == DatePickerIdentifier.typedLine, "Tab must start on the typed line: \(first)")
        var order = [first]
        for _ in 0..<16 {
            try await press(.tab)
            let id = try #require(focusedIdentifier(in: picker), "Unidentified Tab stop after \(order): \(report)")
            if id == first { return order }
            order.append(id)
        }
        Issue.record("Tab did not wrap to the typed line: \(order)")
        return order
    }

    func leaveTypedLineWithDownArrow() async throws {
        try await leaveTypedLineWithDownArrow(tracing: nil)
    }

    fileprivate func leaveTypedLineWithDownArrow(tracing route: PickerKeyRoute?) async throws {
        let picker = try #require(pickerWindow)
        try #require(typedLineIsEditing, "Down Arrow must start on the typed line: \(report)")
        if let route {
            try await pressFocusKey(.down, owner: picker, route: route)
            // AppKit's application queue can hand the synthetic press to the window behind the popover, which ignores
            // it. Press again, as a person would.
            for _ in 0..<3 where typedLineIsEditing {
                try await Task.sleep(for: .seconds(1))
                if typedLineIsEditing { try await pressFocusKey(.down, owner: picker, route: route) }
            }
        } else {
            try await press(.down)
        }
        try await requirePickerCondition("the typed line to release focus after Down Arrow (\(report))") {
            picker.isKeyWindow && !typedLineIsEditing
        }
    }

    // MARK: Input

    func screenFrame(_ key: String) throws -> NSRect {
        let rect = try #require(host.frames[key], "no frame for \(key)")
        return window.convertToScreen(hosting.convert(rect, to: nil))
    }

    func visibleEdgeField(in visible: NSRect) async throws -> NSRect {
        try await requirePickerCondition("the edge field to report a nonempty frame") {
            host.frames["edge"].map { !$0.isEmpty } == true
        }
        let field = try screenFrame("edge")
        try #require(!field.isEmpty && visible.contains(field), "the field must be on-screen: \(field) in \(visible)")
        return field
    }

    func point(_ key: String) throws -> NSPoint {
        let rect = try #require(host.frames[key], "no frame for \(key)")
        return hosting.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    /// A click through the event queue, so a transient popover sees the mouse-down as it does a real one.
    /// A posted click can be dropped while the test host is not the real frontmost app, so a click that was
    /// meant to open a closed picker is delivered to the window directly until the picker appears. A click
    /// that closed an open picker is not repeated, or the retry would open it again.
    func click(_ key: String) async throws {
        let opening = pickerWindow == nil && key != "outside"
        try await click(at: point(key), in: window)
        guard opening else { return }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: waitLimit(.seconds(2)))
        while pickerWindow == nil, clock.now < deadline {
            try clickPaired(at: point(key), in: window)
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    func click(at point: NSPoint, in window: NSWindow) async throws {
        try await postMouse(.leftMouseDown, at: point, in: window)
        try await postMouse(.leftMouseUp, at: point, in: window)
        try await Task.sleep(for: .milliseconds(300))
    }

    /// The application queue can target the host when AppKit considers it and its transient child key.
    static func clickInside(_ window: NSWindow, at point: NSPoint) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try mouseEvent(type, at: point, in: window, eventNumber: 1))
            try await Task.sleep(for: .milliseconds(60))
        }
        try await Task.sleep(for: .milliseconds(300))
    }

    func postMouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, direct: Bool = false) async throws
    {
        let event = try Self.mouseEvent(type, at: point, in: window, eventNumber: eventNumber)
        if direct {
            window.sendEvent(event)
        } else {
            NSApp.postEvent(event, atStart: false)
        }
        if type == .leftMouseUp { eventNumber += 1 }
        try await Task.sleep(for: .milliseconds(60))
    }

    private static func mouseEvent(
        _ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, eventNumber: Int
    ) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1))

    }

    func pickerDayPoint(_ label: String) throws -> NSPoint {
        let picker = try #require(pickerWindow)
        let item = try #require(
            pickerItems.first { $0.label == label || $0.label.hasPrefix(label + ",") }, "no day labeled \(label)")
        try #require(!item.frame.isEmpty)
        return picker.convertPoint(fromScreen: NSPoint(x: item.frame.midX, y: item.frame.midY))
    }

    /// Clicks the picker element with this identifier or label, at the middle of its frame.
    /// Delivered to the window directly. A posted click is dropped while the test host is not frontmost,
    /// which leaves the time field unfocused and Apply unpressed.
    func clickItem(_ id: String? = nil, label: String? = nil) async throws {
        let picker = try #require(
            pickerWindow, "No picker before click. Recent focus events:\n\(TestHostFocus.focusTrace)")
        let point: NSPoint
        if !AXIsProcessTrusted(), let content = pickerContent, let id, let field = textField(id, in: content) {
            point = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        } else {
            let item = try #require(
                pickerItems.first { (id != nil && $0.id == id) || (label != nil && $0.label == label) },
                "no element \(id ?? label ?? ""): \(pickerItems.map(\.label))")
            let screen = NSPoint(x: item.frame.midX, y: item.frame.midY)
            point = picker.convertPoint(fromScreen: screen)
        }
        // A text field's mouseDown tracks until mouseUp. The up has to be queued first,
        // or sendEvent never returns.
        try clickPaired(at: point, in: picker)
        try await Task.sleep(for: .milliseconds(300))
    }

    /// Sends a click to `window`. The mouseUp is posted before the mouseDown is sent, so a
    /// tracking loop inside mouseDown can finish.
    func clickPaired(at point: NSPoint, in window: NSWindow) throws {
        let down = try Self.mouseEvent(.leftMouseDown, at: point, in: window, eventNumber: eventNumber)
        let up = try Self.mouseEvent(.leftMouseUp, at: point, in: window, eventNumber: eventNumber)
        eventNumber += 1
        NSApp.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let leftover = NSApp.nextEvent(
            matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true)
        {
            window.sendEvent(leftover)
        }
    }

    /// A key as the key window receives it, key equivalents first.
    func press(_ key: Key) async throws {
        let target = try #require(NSApp.keyWindow, "no key window")
        NSApp.sendEvent(key.event(in: target))
        try await Task.sleep(for: .milliseconds(150))
    }

    /// Dispatch the real AppKit key event once without forcing focus. The application route is the normal rig route.
    fileprivate func pressFocusKey(_ key: Key, owner: NSWindow, route: PickerKeyRoute) async throws {
        let target: NSWindow
        switch route {
        case .application:
            target = try #require(NSApp.keyWindow, "no key window")
        case .ownedWindow:
            try #require(owner.isKeyWindow, "the owned window is not key: \(focusEvidence)")
            target = owner
        }
        let event = key.event(in: target)
        let context = "Date Picker focus key=\(key) route=\(route.rawValue)"
        print("\(context) before owner=\(owner.windowNumber) eventWindow=\(event.windowNumber); \(focusEvidence)")
        var monitoredWindow: Int?
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { delivered in
            if delivered.timestamp == event.timestamp && delivered.keyCode == event.keyCode {
                monitoredWindow = delivered.windowNumber
            }
            return delivered
        }
        switch route {
        case .application: NSApp.sendEvent(event)
        case .ownedWindow: target.sendEvent(event)
        }
        if let monitor { NSEvent.removeMonitor(monitor) }
        print("\(context) after monitoredWindow=\(monitoredWindow ?? -1); \(focusEvidence)")
        try await Task.sleep(for: .milliseconds(150))
        print("\(context) after event processing; \(focusEvidence)")
    }

    fileprivate var focusEvidence: String {
        func identity(_ object: AnyObject?) -> String {
            object.map { String(describing: ObjectIdentifier($0)) } ?? "nil"
        }
        let ownedPicker = pickerWindow
        func describe(_ window: NSWindow?) -> String {
            guard let window else { return "none" }
            guard window === self.window || window === ownedPicker else {
                return "\(window.windowNumber)/\(identity(window)) key=\(window.isKeyWindow) unowned"
            }
            let responder = window.firstResponder
            let editor = responder as? NSTextView
            let field = editor?.delegate as? NSTextField
            let responderType = responder.map { String(describing: Swift.type(of: $0)) } ?? "nil"
            return "\(window.windowNumber)/\(identity(window)) key=\(window.isKeyWindow) "
                + "content=\(identity(window.contentView)) responder=\(responderType)/\(identity(responder)) "
                + "responderWindow=\((responder as? NSView)?.window?.windowNumber ?? -1) "
                + "fieldEditor=\(editor?.isFieldEditor == true) text=\(String(reflecting: editor?.string)) "
                + "delegate=\(identity(editor?.delegate)) delegateWindow=\(field?.window?.windowNumber ?? -1) "
                + "delegateEditor=\(identity(field?.currentEditor()))"
        }
        return "host=\(describe(window)); global=\(describe(NSApp.keyWindow)); ownedPicker=\(describe(ownedPicker)); "
            + "pickerRoot=\(identity(pickerContent)); startFocusBinding=\(host.startIsFocused)"
    }

    func type(_ text: String) async throws {
        // The host may still be NSApp.keyWindow while its visible child owns the field editor.
        let picker = try #require(pickerWindow)
        let editor = try #require(picker.firstResponder as? NSTextView)
        for character in text {
            try #require(pickerWindow === picker && picker.firstResponder === editor, "\(focusEvidence)")
            try await pressFocusKey(.character(String(character)), owner: picker, route: .ownedWindow)
        }
    }

    /// Make the draft visibly different from the fields' initial Friday at 3 PM before testing a close path.
    func typeDifferentStartDraft(
        phase: String = "picker draft", sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await type("thu")
        let expected = "Apply Thu, Dec 10, 3:00 PM"
        try await requirePickerCondition(
            "\(phase) to show '\(expected)', found \(pickerItems.filter { $0.id == DatePickerIdentifier.apply }.map(\.label)), "
                + "editor text \(String(reflecting: editedText)), \(report)",
            sourceLocation: sourceLocation
        ) {
            pickerItems.contains { $0.id == DatePickerIdentifier.apply && $0.label == expected }
        }
    }

    func replaceEditedText(with text: String) async throws {
        let editor = try #require(pickerWindow?.firstResponder as? NSTextView)
        editor.selectAll(nil)
        try await type(text)
        #expect(editedText == text, "Recent focus events:\n\(TestHostFocus.focusTrace)")
    }

    // MARK: Nested

    /// A transient popover over the window holding the "Inner" field, the way the event popover will hold its date
    /// fields (add-calendar-editing).
    func showParentPopover() async throws -> NSPopover {
        let controller = NSHostingController(rootView: NestedHostView(host: host))
        controller.sizingOptions = []
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = controller
        popover.contentSize = NSSize(width: 280, height: 120)
        popover.show(relativeTo: hosting.bounds.insetBy(dx: 200, dy: 200), of: hosting, preferredEdge: .maxY)
        parentHosting = controller.view
        try await requirePickerCondition { controller.view.window?.isVisible == true }
        controller.view.window?.makeKey()
        try await Task.sleep(for: .milliseconds(400))
        return popover
    }

    var parentWindow: NSWindow? { parentHosting?.window }

    func innerFieldPoint() throws -> NSPoint {
        let rect = try #require(host.frames["inner"], "no frame for the inner field")
        let view = try #require(parentHosting)
        return view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    }
}

/// Fail at the unmet prerequisite rather than sending the next event to the wrong control.
@MainActor func requirePickerCondition(
    _ expectation: @autoclosure () -> String = "picker condition", sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: waitLimit(.seconds(5)))
    while !condition(), clock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    let satisfied = condition()
    guard !satisfied else { return }
    let failure = "Timed out waiting for \(expectation())\nRecent focus events:\n\(TestHostFocus.focusTrace)"
    try #require(satisfied, "\(failure)", sourceLocation: sourceLocation)
}

/// One element of the accessibility tree as VoiceOver reads it.
struct AXItem: CustomStringConvertible {
    let role: String
    let label: String
    let id: String
    let value: String
    let hint: String
    let frame: NSRect
    let children: Int

    var description: String { "\(role) [\(label)] {\(id)} = \(value)" }

    /// Self-process AX queries can expose the focused SwiftUI control even without system-wide AX trust.
    @MainActor static func focusedControl(in window: NSWindow) -> (id: String?, status: AXError, path: [String]) {
        let pid = getpid()
        var focused: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute as CFString, &focused)
        guard status == .success, let screenTop = NSScreen.screens.first?.frame.maxY else { return (nil, status, []) }
        var path: [String] = []
        for _ in 0..<8 {
            guard let current = focused, CFGetTypeID(current) == AXUIElementGetTypeID() else { break }
            let element = current as! AXUIElement
            let id = string(element, kAXIdentifierAttribute)
            let bounds = frame(element, screenTop: screenTop)
            let role = string(element, kAXRoleAttribute)
            let label = string(element, kAXDescriptionAttribute)
            let title = string(element, kAXTitleAttribute)
            var owner: pid_t = 0
            let ownerStatus = AXUIElementGetPid(element, &owner)
            path.append("\(role) \(id) \(label.isEmpty ? title : label) \(bounds) pid=\(owner)/\(ownerStatus.rawValue)")
            if !id.isEmpty, !bounds.isEmpty, window.frame.contains(bounds),
                ownerStatus == .success, owner == pid
            {
                return (id, status, path)
            }
            focused = attribute(element, kAXParentAttribute)
        }
        return (nil, status, path)
    }

    @MainActor static func picker(in window: NSWindow) -> (items: [AXItem], focusedWindowStatus: AXError) {
        popover(in: window, containing: DatePickerIdentifier.typedLine)
    }

    /// SwiftUI exposes the popover under its host in the process AX tree, not under the native hosting view.
    @MainActor static func popover(in window: NSWindow, containing identifier: String)
        -> (items: [AXItem], focusedWindowStatus: AXError)
    {
        var host: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(getpid()), kAXFocusedWindowAttribute as CFString, &host)
        guard status == .success, let host, let screenTop = NSScreen.screens.first?.frame.maxY,
            CFGetTypeID(host) == AXUIElementGetTypeID()
        else { return ([], status) }
        let root = host as! AXUIElement
        var result: [AXItem] = []
        func visit(_ element: AXUIElement, depth: Int) {
            guard depth < 40, result.isEmpty else { return }
            let kids = descendants(element)
            if string(element, kAXRoleAttribute) == "AXPopover" {
                var items: [AXItem] = []
                func collect(_ node: AXUIElement, depth: Int) {
                    guard depth < 40 else { return }
                    let role = string(node, kAXRoleAttribute)
                    guard role != "AXPopover" else { return }
                    let kids = descendants(node)
                    let value = string(node, kAXValueAttribute)
                    let description = string(node, kAXDescriptionAttribute)
                    let title = string(node, kAXTitleAttribute)
                    let label = [description, title].first { !$0.isEmpty } ?? (role == "AXStaticText" ? value : "")
                    items.append(
                        AXItem(
                            role: role, label: label, id: string(node, kAXIdentifierAttribute), value: value,
                            hint: string(node, kAXHelpAttribute), frame: frame(node, screenTop: screenTop),
                            children: kids.count))
                    for kid in kids { collect(kid, depth: depth + 1) }
                }
                for kid in kids { collect(kid, depth: depth + 1) }
                if items.contains(where: {
                    $0.id == identifier && !$0.frame.isEmpty && window.frame.contains($0.frame)
                }) {
                    result = items
                    return
                }
            }
            for kid in kids { visit(kid, depth: depth + 1) }
        }
        visit(root, depth: 0)
        return (result, status)
    }

    /// The process AX tree under `window`'s AX window, matched by frame; empty when the process cannot read it.
    @MainActor static func processTree(of window: NSWindow) -> [AXItem] {
        guard let screenTop = NSScreen.screens.first?.frame.maxY,
            let windows = attribute(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement],
            let root = windows.first(where: { frame($0, screenTop: screenTop) == window.frame })
        else { return [] }
        var items: [AXItem] = []
        func collect(_ node: AXUIElement, depth: Int) {
            guard depth < 40 else { return }
            let role = string(node, kAXRoleAttribute)
            let kids = descendants(node)
            let value = string(node, kAXValueAttribute)
            let label =
                [string(node, kAXDescriptionAttribute), string(node, kAXTitleAttribute)].first { !$0.isEmpty }
                ?? (role == "AXStaticText" ? value : "")
            items.append(
                AXItem(
                    role: role, label: label, id: string(node, kAXIdentifierAttribute), value: value,
                    hint: string(node, kAXHelpAttribute), frame: frame(node, screenTop: screenTop),
                    children: kids.count))
            for kid in kids { collect(kid, depth: depth + 1) }
        }
        for kid in descendants(root) { collect(kid, depth: 1) }
        return items
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func string(_ element: AXUIElement, _ key: String) -> String {
        attribute(element, key) as? String ?? ""
    }

    private static func descendants(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func frame(_ element: AXUIElement, screenTop: CGFloat) -> NSRect {
        guard let position = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute),
            CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return .zero }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
        else { return .zero }
        return NSRect(x: point.x, y: screenTop - point.y - extent.height, width: extent.width, height: extent.height)
    }

    @MainActor static func tree(_ root: Any, includeNativeSubviews: Bool = false, pickerFrame: NSRect? = nil)
        -> [AXItem]
    {
        var items: [AXItem] = []
        var visited: Set<ObjectIdentifier> = []
        var matchingBranches: [Range<Int>] = []
        func walk(_ element: Any, depth: Int) {
            guard depth < 40, visited.insert(ObjectIdentifier(element as AnyObject)).inserted else { return }
            let start = items.count
            let branchesBefore = matchingBranches.count
            if let object = element as? any NSAccessibilityProtocol {
                let children = object.accessibilityChildren() ?? []
                let frame = object.accessibilityFrame()
                if pickerFrame == nil || (!frame.isEmpty && pickerFrame?.contains(frame) == true) {
                    items.append(
                        AXItem(
                            role: object.accessibilityRole()?.rawValue ?? "", label: object.accessibilityLabel() ?? "",
                            id: object.accessibilityIdentifier() ?? "",
                            value: object.accessibilityValue().map { "\($0)" } ?? "",
                            hint: object.accessibilityHelp() ?? "",
                            frame: frame, children: children.count))
                }
                for child in children { walk(child, depth: depth + 1) }
                if includeNativeSubviews {
                    // AppKit's navigation-order array can contain accessibility objects outside Swift's typed protocol.
                    if let native = element as? NSObject,
                        native.responds(to: #selector(NSAccessibilityProtocol.accessibilityChildrenInNavigationOrder)),
                        let ordered = native.perform(
                            #selector(NSAccessibilityProtocol.accessibilityChildrenInNavigationOrder))?
                            .takeUnretainedValue() as? NSArray
                    {
                        for child in ordered { walk(child, depth: depth + 1) }
                    }
                    for child in object.accessibilityVisibleChildren() ?? [] { walk(child, depth: depth + 1) }
                }
            }
            if includeNativeSubviews, let view = element as? NSView {
                for child in view.subviews where !child.isHiddenOrHasHiddenAncestor { walk(child, depth: depth + 1) }
            }
            guard pickerFrame != nil, matchingBranches.count == branchesBefore else { return }
            let branch = start..<items.count
            let apply = items[branch].filter {
                $0.id == DatePickerIdentifier.apply && $0.role == NSAccessibility.Role.button.rawValue
                    && !$0.label.isEmpty
            }
            let typed = items[branch].filter { $0.id == DatePickerIdentifier.typedLine }
            if apply.count == 1 && typed.count == 1 { matchingBranches.append(branch) }
        }
        walk(root, depth: 0)
        guard pickerFrame != nil else { return items }
        guard matchingBranches.count == 1, let branch = matchingBranches.first else { return [] }
        return Array(items[branch])
    }
}

@MainActor private final class PickerClickTrace {
    var mouse: [String] = []
    var close: [String] = []

    static func describe(_ event: NSEvent?) -> String {
        guard let event else { return "no event" }
        guard event.type == .leftMouseDown || event.type == .leftMouseUp else {
            return "event type \(event.type.rawValue)"
        }
        let point = event.locationInWindow
        let screen = event.window?.convertPoint(toScreen: point)
        let cgNumber = event.cgEvent?.getIntegerValueField(.mouseEventNumber)
        return
            """
            type=\(event.type.rawValue) window=\(event.windowNumber) event=\(event.eventNumber)
            cgEvent=\(String(describing: cgNumber)) point=\(point) screen=\(String(describing: screen))
            """
    }
}

private final class PickerWindowWithoutUndo: NSWindow {
    override var undoManager: UndoManager? { nil }
}

@MainActor @Observable final class PickerHost {
    @ObservationIgnored private(set) var startWrites = 0
    var start = PickerRig.date(2026, 12, 11, 15, 0) {
        didSet { startWrites += 1 }
    }
    var focusStartOnOpen = false
    var requestsDueFocus = false
    var startIsFocused = false
    var dueIsFocused = false
    @ObservationIgnored var didClosePicker = false
    @ObservationIgnored private(set) var dayWrites = 0
    var day = PickerRig.date(2026, 12, 7) {
        didSet { dayWrites += 1 }
    }
    var due: Date? = PickerRig.date(2026, 12, 11, 15, 0)
    var dueRegistersUndo = true
    var inner = PickerRig.date(2026, 12, 11, 15, 0)
    var outsideText = ""
    var context = DatePickerContext.fixed(now: PickerRig.now, calendar: PickerRig.calendar)
    @ObservationIgnored var announcements: [String] = []
    var marks: Set<Date> = [PickerRig.date(2026, 12, 7)]
    var showsRange = true
    var rangeOpen = false
    var rangeState = DatePickerState(range: nil, now: PickerRig.now, calendar: PickerRig.calendar)
    @ObservationIgnored var rangeMarkRequests: [DateInterval] = []
    @ObservationIgnored private(set) var rangeWrites = 0
    var range: DateInterval? {
        didSet { rangeWrites += 1 }
    }
    var frames: [String: CGRect] = [:]

    var recordingContext: DatePickerContext {
        var copy = context
        copy.postAnnouncement = { [weak self] in self?.announcements.append($0) }
        return copy
    }
}

struct PickerHostView: View {
    @Bindable var host: PickerHost
    @FocusState private var startFocused: Bool
    @FocusState private var dueFocused: Bool

    var body: some View {
        let marks = host.marks
        VStack(alignment: .leading, spacing: 20) {
            DateField(
                "Start", selection: $host.start, context: host.recordingContext, marks: { _ in marks },
                focus: $startFocused
            )
            .accessibilityIdentifier("field-start")
            .reportFrame("start", host)
            DateField("Day", selection: $host.day, mode: .date, context: host.recordingContext, marks: { _ in marks })
                .accessibilityIdentifier("field-day")
                .reportFrame("day", host)
            DateField(
                "Due date", selection: $host.due, timeZone: TimeZone(identifier: "America/Los_Angeles"),
                registersUndo: host.dueRegistersUndo, context: host.context, marks: { _ in marks }, focus: $dueFocused
            )
            .accessibilityIdentifier("field-due")
            .reportFrame("due", host)
            if host.showsRange {
                Text("Range")
                    .padding(6)
                    .dateRangePickerPopover(
                        isPresented: $host.rangeOpen, state: $host.rangeState, context: host.context,
                        marks: { interval in
                            host.rangeMarkRequests.append(interval)
                            return marks
                        }, onApply: { host.range = $0 }
                    )
                    .reportFrame("range", host)
            }
        }
        .padding(40)
        .defaultFocus($startFocused, host.focusStartOnOpen)
        .onChange(of: host.requestsDueFocus) { _, requested in
            if requested { dueFocused = true }
        }
        .onChange(of: startFocused, initial: true) { _, focused in host.startIsFocused = focused }
        .onChange(of: dueFocused, initial: true) { _, focused in host.dueIsFocused = focused }
        .frame(width: 560, height: 520, alignment: .topLeading)
        .overlay(alignment: .bottomTrailing) {
            TextField("Outside picker", text: $host.outsideText)
                .accessibilityIdentifier("outside-target")
                .frame(width: 120)
                .reportFrame("outside", host)
                .padding(24)
        }
        .coordinateSpace(name: PickerCoordinates.host)
    }
}

/// One field at an edge of a small window, for the screen-edge placement cases.
struct EdgeHostView: View {
    @Bindable var host: PickerHost
    let edge: Edge
    let size: NSSize

    var body: some View {
        let alignment: Alignment =
            switch edge {
            case .bottom: .bottom
            case .leading: .leading
            case .trailing: .trailing
            case .top: .top
            }
        DateField("Start", selection: $host.start, context: host.context)
            .reportFrame("edge", host)
            .padding(8)
            .frame(width: size.width, height: size.height, alignment: alignment)
            .coordinateSpace(name: PickerCoordinates.host)
    }
}

struct NestedHostView: View {
    @Bindable var host: PickerHost

    var body: some View {
        VStack(alignment: .leading) {
            DateField("Inner", selection: $host.inner, context: host.context)
                .accessibilityIdentifier("field-inner")
                .reportFrame("inner", host)
        }
        .padding(32)
        .frame(width: 280, height: 120, alignment: .topLeading)
        .coordinateSpace(name: PickerCoordinates.host)
    }
}

private enum PickerCoordinates {
    static let host = "picker-test-host"
}

extension View {
    fileprivate func reportFrame(_ key: String, _ host: PickerHost) -> some View {
        // Report positions relative to the hosting view. SwiftUI's global origin can include a title-bar offset.
        onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(PickerCoordinates.host))
        } action: {
            host.frames[key] = $0
        }
    }
}
