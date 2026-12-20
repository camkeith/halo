import Testing

@testable import HaloUI

@Suite struct SectionRegistryTests {
    /// The registry snapshot fixtures use: every section this change can show (D15).
    private let fixture = LibrarySectionRegistry(shipped: [.home, .notes, .dictations, .folders, .tags, .trash])
    private let allPrimary = LibrarySectionRegistry(
        shipped: [.home, .calendar, .ask, .notes, .meetings, .dictations, .people, .graph, .actionItems, .inbox])

    @Test func fixedOrder() {
        #expect(
            LibrarySection.allCases == [
                .home, .calendar, .ask, .notes, .meetings, .dictations, .people, .graph, .actionItems, .inbox,
                .memory, .folders, .tags, .trash, .sources,
            ])
        #expect(!LibrarySection.allCases.map(\.title).contains("Timeline"))
    }

    /// Notes ships with its library group (add-notes-editor D18).
    @Test func shippingOrderAndDigits() {
        let shipping = LibrarySectionRegistry.shipping
        // Calendar sits after Home. Ask, Notes, Meetings, Dictations, People, Graph and Inbox follow. Trash and
        // Sources are in the library group, with no digit, and the live sidebar shows Trash only while it holds
        // something.
        #expect(
            shipping.visibleSections
                == [
                    .home, .calendar, .ask, .notes, .meetings, .dictations, .people, .graph, .actionItems, .inbox,
                    .folders, .tags,
                    .trash, .sources,
                ])
        #expect(shipping.showsTrashActions)
        #expect(shipping.showsMoveToTrash)
        #expect(shipping.primaryShortcutDigit(for: .home) == 1)
        #expect(shipping.primaryShortcutDigit(for: .calendar) == 2)
        #expect(shipping.primaryShortcutDigit(for: .ask) == 3)
        #expect(shipping.primaryShortcutDigit(for: .notes) == 4)
        #expect(shipping.primaryShortcutDigit(for: .meetings) == 5)
        #expect(shipping.primaryShortcutDigit(for: .dictations) == 6)
        #expect(shipping.primaryShortcutDigit(for: .trash) == nil)
        #expect(shipping.primaryShortcutDigit(for: .sources) == nil)
        #expect(shipping.section(forDigit: 1) == .home)
        #expect(shipping.section(forDigit: 2) == .calendar)
        #expect(shipping.section(forDigit: 3) == .ask)
        #expect(shipping.section(forDigit: 4) == .notes)
        #expect(shipping.section(forDigit: 5) == .meetings)
        #expect(shipping.section(forDigit: 6) == .dictations)
        #expect(shipping.section(forDigit: 7) == .people)
        #expect(shipping.section(forDigit: 8) == .graph)
        #expect(shipping.section(forDigit: 9) == .actionItems)
        #expect(LibrarySection.calendar.title == "Calendar")
        #expect(LibrarySection.calendar.systemImage == "calendar")
        #expect(LibrarySection.calendar.group == .primary)
        #expect(LibrarySectionRegistry.shipping.kinds(in: .calendar).isEmpty)
    }

    @Test func dictationsOnlyOrderAndDigits() {
        let registry = LibraryTestSupport.dictationsOnly
        #expect(registry.visibleSections == [.home, .dictations])
        #expect(registry.primaryShortcutDigit(for: .dictations) == 2)
        #expect(registry.section(forDigit: 2) == .dictations)
        for digit in 3...9 { #expect(registry.section(forDigit: digit) == nil) }
        #expect(registry.primaryShortcutDigit(for: .notes) == nil)
    }

    @Test func askRegistersChatRoutesWithoutPuttingChatsOnHome() {
        let chat = ItemKind(rawValue: "chat")
        #expect(chat?.section == .ask)
        #expect(chat?.plural == "chats")
        #expect(LibrarySection.ask.itemKind == chat)
        #expect(LibrarySectionRegistry.shipping.kinds(in: .ask).map(\.rawValue) == ["chat"])
        #expect(LibrarySectionRegistry.shipping.kinds(in: .home) == [.note, .meeting, .dictation])
    }

    @Test func trashVisibilityFollowsThePassedCount() {
        for registry in [LibrarySectionRegistry.shipping, fixture] {
            #expect(!registry.visibleSections(in: .library, trashCount: 0).contains(.trash))
            #expect(registry.visibleSections(in: .library, trashCount: 1).contains(.trash))
        }
    }

    @Test func theFirstNineFollowSynthesis55() {
        let expected: [LibrarySection] = [
            .home, .calendar, .ask, .notes, .meetings, .dictations, .people, .graph, .actionItems,
        ]
        #expect(allPrimary.primaryShortcutDigit(for: .inbox) == nil)
        for (index, section) in expected.enumerated() {
            #expect(allPrimary.primaryShortcutDigit(for: section) == index + 1)
            #expect(allPrimary.section(forDigit: index + 1) == section)
        }
    }

    @Test func fixtureOrderHasTheLibraryGroupWithoutDigits() {
        #expect(fixture.visibleSections == [.home, .notes, .dictations, .folders, .tags, .trash])
        #expect(fixture.visibleSections(in: .primary) == [.home, .notes, .dictations])
        #expect(fixture.visibleSections(in: .library) == [.folders, .tags, .trash])
        #expect(fixture.visibleSections(in: .sources).isEmpty)
        #expect(fixture.primaryShortcutDigit(for: .dictations) == 3)
        for section in [LibrarySection.folders, .tags, .trash, .sources] {
            #expect(fixture.primaryShortcutDigit(for: section) == nil)
        }
    }

    @Test func noteKindOnlyWithNotes() {
        #expect(
            Set(LibrarySectionRegistry.shipping.visibleKinds.map(\.rawValue)) == [
                "note", "meeting", "dictation", "chat",
            ])
        #expect(LibrarySectionRegistry.shipping.kinds(in: .home) == [.note, .meeting, .dictation])
        #expect(LibrarySectionRegistry.shipping.kinds(in: .notes) == [.note])
        let dictationsOnly = LibraryTestSupport.dictationsOnly
        #expect(dictationsOnly.visibleKinds == [.dictation])
        #expect(dictationsOnly.kinds(in: .home) == [.dictation])
        #expect(dictationsOnly.kinds(in: .notes).isEmpty)
        #expect(fixture.visibleKinds == [.note, .dictation])
    }

    @Test func homeWithNoVisibleKindIsHidden() {
        #expect(LibrarySectionRegistry(shipped: [.home]).visibleSections.isEmpty)
        #expect(LibrarySectionRegistry(shipped: [.home, .ask]).visibleSections == [.ask])
    }

    @Test func controlFlagsFollowTheRegistry() {
        let shipping = LibrarySectionRegistry.shipping
        #expect(shipping.showsNoteActions)
        #expect(shipping.showsTagLens(hasTags: true))
        // Notes, meetings and dictations all ship, so Home has a kinds menu and a section's search can widen.
        #expect(shipping.showsKindsMenu)
        #expect(shipping.widerScopeAddsKinds(from: .dictations))
        #expect(!shipping.widerScopeAddsKinds(from: .home))
        // Deleted notes, meetings and chats wait in Trash, so the shipping window loads it; a build with none does not.
        #expect(shipping.keepsTrash)
        #expect(LibrarySectionRegistry(shipped: [.home, .meetings]).keepsTrash)
        let dictationsOnly = LibraryTestSupport.dictationsOnly
        #expect(dictationsOnly.keepsTrash)
        #expect(!dictationsOnly.showsNoteActions)
        #expect(!dictationsOnly.showsTagLens(hasTags: true))
        #expect(!dictationsOnly.showsKindsMenu)
        #expect(!dictationsOnly.widerScopeAddsKinds(from: .dictations))
        #expect(!dictationsOnly.widerScopeAddsKinds(from: .home))

        #expect(fixture.showsNoteActions)
        #expect(fixture.showsTagLens(hasTags: true))
        #expect(!fixture.showsTagLens(hasTags: false))
        #expect(fixture.showsKindsMenu)
        #expect(fixture.widerScopeAddsKinds(from: .dictations))
        #expect(!fixture.widerScopeAddsKinds(from: .home))
    }
}
