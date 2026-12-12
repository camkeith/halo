import AppKit
import Testing

@testable import HaloUI

/// The Look in checklist (composer spec R2.6, add-ask K4): the key model over injected rows, and the menu built from
/// them, checked headless (the on-screen keyboard and VoiceOver run is task 13.8).
@Suite @MainActor struct LookInMenuTests {
    static func input(everything: Bool = true, dictations: Bool = true, chats: Bool = true) -> LookInMenuInput {
        LookInMenuInput(sections: [
            [LookInRowInput(id: "everything", label: "Everything", checked: everything)],
            [
                LookInRowInput(id: "dictations", label: "Dictations", symbol: "waveform", checked: dictations),
                LookInRowInput(id: "chats", label: "Chats", symbol: "bubble.left.and.bubble.right", checked: chats),
                LookInRowInput(id: "meetings", label: "Meetings", checked: false, enabled: false),
            ],
            [
                LookInRowInput(
                    id: "folders", label: "Folders", checked: false, count: 2,
                    children: [
                        LookInRowInput(id: "folder.research", label: "Research", checked: true),
                        LookInRowInput(id: "folder.clients", label: "Clients", checked: true),
                    ])
            ],
        ])
    }

    @Test func arrowsMoveOverTheRowsThatToggle() {
        var model = LookInMenuModel(input: Self.input())
        #expect(model.keyRows == ["everything", "dictations", "chats"])
        #expect(model.handle(.down) == .none)
        #expect(model.highlighted == "everything")
        _ = model.handle(.down)
        _ = model.handle(.down)
        _ = model.handle(.down)
        #expect(model.highlighted == "chats")
        _ = model.handle(.up)
        #expect(model.highlighted == "dictations")
    }

    @Test func spaceTogglesAndStaysReturnTogglesAndCloses() {
        var model = LookInMenuModel(input: Self.input(), highlighted: "chats")
        #expect(model.handle(.space) == .toggle("chats"))
        #expect(model.highlighted == "chats")
        #expect(model.handle(.returnKey) == .toggleAndClose("chats"))
        #expect(model.handle(.escape) == .close)
        var none = LookInMenuModel(input: Self.input())
        #expect(none.handle(.space) == .none)
        #expect(none.handle(.returnKey) == .close)
    }

    @Test func aClickTogglesAndStaysOpenExceptOnParentsAndDisabledRows() {
        let model = LookInMenuModel(input: Self.input())
        #expect(model.click("dictations") == .toggle("dictations"))
        #expect(model.click("meetings") == .none)
        #expect(model.click("folders") == .none)
    }

    @Test func theMenuIsAChecklistWithAHeaderAndFooter() {
        let menu = LookInMenu(input: Self.input()) { _ in nil }
        #expect(!menu.menu.autoenablesItems)
        let items = menu.menu.items
        #expect(items.first?.isSectionHeader == true)
        #expect(items.first?.title == "Look in")
        #expect(items.last?.title == "Pick several. Click a kind to leave it out; a project or folder narrows to it.")
        #expect(items.last?.isEnabled == false)
        #expect(items.filter(\.isSeparatorItem).count == 3)
        let rows = items.compactMap { $0.view as? LookInRowView }
        #expect(rows.map(\.row.id) == ["everything", "dictations", "chats", "meetings"])
        for row in rows {
            #expect(row.accessibilityRole() == .checkBox)
        }
        #expect(rows[1].accessibilityValue() as? Int == 1)
        #expect(rows[3].enclosingMenuItem?.isEnabled == false)
        let parent = items.first { $0.submenu != nil }
        #expect(parent?.title == "Folders  2")
        #expect(
            parent?.submenu?.items.compactMap { ($0.view as? LookInRowView)?.row.id } == [
                "folder.research", "folder.clients",
            ])
    }

    @Test func togglingUpdatesTheOpenMenuInPlace() {
        var toggled: [String] = []
        let menu = LookInMenu(input: Self.input()) { id in
            toggled.append(id)
            return Self.input(everything: false, dictations: true, chats: false)
        }
        let rows = menu.menu.items.compactMap { $0.view as? LookInRowView }
        let chats = rows.first { $0.row.id == "chats" }
        #expect(chats?.accessibilityPerformPress() == true)
        #expect(toggled == ["chats"])
        #expect(chats?.accessibilityValue() as? Int == 0)
        #expect(rows.first { $0.row.id == "everything" }?.row.checked == false)
        // A disabled row ignores presses.
        #expect(rows.first { $0.row.id == "meetings" }?.accessibilityPerformPress() == false)
        #expect(toggled == ["chats"])
    }
}
