import AppKit
import Foundation
import SwiftUI
import Testing

@testable import HaloUI

@Suite @MainActor struct DateFieldUndoTests {
    @Test func missingUndoManagerRendersFieldOwnedDatesAsDisabled() throws {
        let date = Date(timeIntervalSince1970: 42)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = Locale(identifier: "en_US")
        let context = DatePickerContext.fixed(now: date, calendar: calendar, reduceMotion: true)

        func render(isDisabled: Bool = false, registersUndo: Bool = true) throws -> Int {
            let renderer = ImageRenderer(
                content: DateField(
                    "Due date", selection: Binding<Date?>.constant(date), isDisabled: isDisabled,
                    registersUndo: registersUndo, context: context
                ).environment(\.colorScheme, .light))
            renderer.scale = 1
            let rep = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            var brightness = 0
            // The word and icon change independently: sample only the words, away from the stroke and icon.
            for y in 6..<(rep.pixelsHigh - 6) {
                for x in 32..<(rep.pixelsWide - 6) {
                    let pixel = try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    brightness += Int(pixel.redComponent * 255)
                }
            }
            return brightness
        }

        let disabled = try render(isDisabled: true, registersUndo: false)
        let enabled = try render(registersUndo: false)
        let withoutUndo = try render()
        try #require(disabled > enabled, "A journal-owned field stays enabled and draws darker text")
        #expect(abs(withoutUndo - disabled) < abs(withoutUndo - enabled), "Missing Undo must dim the field")
    }

    @Test func releasingUndoManagerReleasesItsDateBinding() {
        weak var releasedManager: UndoManager?
        weak var releasedSelection: Selection?
        autoreleasepool {
            let manager = UndoManager()
            let selection = Selection()
            releasedManager = manager
            releasedSelection = selection
            manager.groupsByEvent = false
            manager.beginUndoGrouping()
            DateFieldUndo.register(
                manager, value: Binding(get: { selection.value }, set: { selection.value = $0 }),
                restore: Date(timeIntervalSince1970: 42), redo: nil, name: "Remove Date")
            manager.endUndoGrouping()
            #expect(manager.canUndo)
        }
        #expect(releasedManager == nil)
        #expect(releasedSelection == nil)
    }

    private final class Selection {
        var value: Date?
    }
}
