import Foundation
import SwiftUI
import Testing

@testable import HaloUI

@Suite @MainActor struct DateFieldUndoTests {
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
