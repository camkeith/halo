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

    /// Notes ships with its library group (add-notes-editor D18).
    @Test func shippingOrderAndDigits() {
        let shipping = LibrarySectionRegistry.shipping
        #expect(shipping == fixture)
        #expect(shipping.visibleSections == [.home, .notes, .dictations, .folders, .tags, .trash])
        #expect(shipping.primaryShortcutDigit(for: .home) == 1)
        #expect(shipping.primaryShortcutDigit(for: .notes) == 2)
        #expect(shipping.primaryShortcutDigit(for: .dictations) == 3)
        #expect(shipping.section(forDigit: 1) == .home)
        #expect(shipping.section(forDigit: 2) == .notes)
        #expect(shipping.section(forDigit: 3) == .dictations)
        for digit in 4...9 { #expect(shipping.section(forDigit: digit) == nil) }
        #expect(shipping.primaryShortcutDigit(for: .trash) == nil)
    }

    @Test func dictationsOnlyOrderAndDigits() {
        let registry = LibraryTestSupport.dictationsOnly
        #expect(registry.visibleSections == [.home, .dictations])
        #expect(registry.primaryShortcutDigit(for: .dictations) == 2)
        #expect(registry.section(forDigit: 2) == .dictations)
        for digit in 3...9 { #expect(registry.section(forDigit: digit) == nil) }
        #expect(registry.primaryShortcutDigit(for: .notes) == nil)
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

    @Test func noteKindOnlyWithNotes() {
        #expect(LibrarySectionRegistry.shipping.visibleKinds == [.note, .dictation])
        #expect(LibrarySectionRegistry.shipping.kinds(in: .notes) == [.note])
        let dictationsOnly = LibraryTestSupport.dictationsOnly
        #expect(dictationsOnly.visibleKinds == [.dictation])
        #expect(dictationsOnly.kinds(in: .home) == [.dictation])
        #expect(dictationsOnly.kinds(in: .notes).isEmpty)
    }

    @Test func homeWithNoVisibleKindIsHidden() {
        #expect(LibrarySectionRegistry(shipped: [.home]).visibleSections.isEmpty)
        #expect(LibrarySectionRegistry(shipped: [.home, .ask]).visibleSections == [.ask])
    }

    @Test func controlFlagsFollowTheRegistry() {
        let dictationsOnly = LibraryTestSupport.dictationsOnly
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
