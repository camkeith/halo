import Testing

@testable import HaloUI

@Suite struct SectionRegistryTests {
    /// The registry snapshot fixtures use: every section this change can show (D15).
    private let fixture = LibrarySectionRegistry(shipped: [.home, .notes, .dictations, .folders, .tags, .trash])
    private let allPrimary = LibrarySectionRegistry(
        shipped: [.home, .ask, .notes, .meetings, .dictations, .people, .graph, .actionItems, .inbox])

    @Test func fixedOrder() {
        #expect(
            LibrarySection.allCases == [
                .home, .ask, .notes, .meetings, .dictations, .people, .graph, .actionItems, .inbox, .folders, .tags,
                .trash, .sources,
            ])
        #expect(!LibrarySection.allCases.map(\.title).contains("Timeline"))
    }

    @Test func shippingOrderAndDigits() {
        let shipping = LibrarySectionRegistry.shipping
        #expect(shipping.visibleSections == [.home, .ask, .dictations])
        #expect(shipping.primaryShortcutDigit(for: .home) == 1)
        #expect(shipping.primaryShortcutDigit(for: .ask) == 2)
        #expect(shipping.primaryShortcutDigit(for: .dictations) == 3)
        #expect(shipping.section(forDigit: 1) == .home)
        #expect(shipping.section(forDigit: 2) == .ask)
        #expect(shipping.section(forDigit: 3) == .dictations)
        for digit in 4...9 { #expect(shipping.section(forDigit: digit) == nil) }
        #expect(shipping.primaryShortcutDigit(for: .notes) == nil)
    }

    @Test func askRegistersChatRoutesWithoutPuttingChatsOnHome() {
        let chat = ItemKind(rawValue: "chat")
        #expect(chat?.section == .ask)
        #expect(chat?.plural == "chats")
        #expect(LibrarySection.ask.itemKind == chat)
        #expect(LibrarySectionRegistry.shipping.kinds(in: .ask).map(\.rawValue) == ["chat"])
        #expect(LibrarySectionRegistry.shipping.kinds(in: .home) == [.dictation])
    }

    @Test func trashVisibilityFollowsThePassedCount() {
        for registry in [LibrarySectionRegistry.shipping, fixture] {
            #expect(!registry.visibleSections(in: .library, trashCount: 0).contains(.trash))
            #expect(registry.visibleSections(in: .library, trashCount: 1).contains(.trash))
        }
    }

    @Test func allNineFollowSynthesis55() {
        let expected: [LibrarySection] = [
            .home, .ask, .notes, .meetings, .dictations, .people, .graph, .actionItems, .inbox,
        ]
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

    @Test func noNoteKindUnderShipping() {
        #expect(Set(LibrarySectionRegistry.shipping.visibleKinds.map(\.rawValue)) == ["dictation", "chat"])
        #expect(LibrarySectionRegistry.shipping.kinds(in: .home) == [.dictation])
        #expect(LibrarySectionRegistry.shipping.kinds(in: .notes).isEmpty)
        #expect(fixture.visibleKinds == [.note, .dictation])
    }

    @Test func homeWithNoVisibleKindIsHidden() {
        #expect(LibrarySectionRegistry(shipped: [.home]).visibleSections.isEmpty)
        #expect(LibrarySectionRegistry(shipped: [.home, .ask]).visibleSections == [.ask])
    }

    @Test func controlFlagsFollowTheRegistry() {
        let shipping = LibrarySectionRegistry.shipping
        #expect(!shipping.showsNoteActions)
        #expect(!shipping.showsTagLens(hasTags: true))
        #expect(!shipping.showsKindsMenu)
        #expect(!shipping.widerScopeAddsKinds(from: .dictations))
        #expect(!shipping.widerScopeAddsKinds(from: .home))

        #expect(fixture.showsNoteActions)
        #expect(fixture.showsTagLens(hasTags: true))
        #expect(!fixture.showsTagLens(hasTags: false))
        #expect(fixture.showsKindsMenu)
        #expect(fixture.widerScopeAddsKinds(from: .dictations))
        #expect(!fixture.widerScopeAddsKinds(from: .home))
    }
}
