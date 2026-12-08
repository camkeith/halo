import Foundation
import HaloCore
import Testing

@Suite struct AskScopeTests {
    let two: [AskScope.Kind] = [.dictations, .chats]
    let four: [AskScope.Kind] = [.dictations, .chats, .notes, .meetings]
    let research = AskScope.Item(id: "f1", name: "Research")
    let pricing = AskScope.Item(id: "f2", name: "Pricing")

    @Test func startsAtEverythingWithEveryKindChecked() {
        let scope = AskScope(shipped: four)
        #expect(scope.isEverything)
        #expect(scope.shipped == [.meetings, .notes, .dictations, .chats])
        #expect(AskScope.Kind.allCases.allSatisfy { scope.isChecked(.kind($0)) })
        #expect(scope.label == "Everything")
        #expect(scope.placeholder(short: false) == "Ask about everything")
        #expect(scope.placeholder(short: true) == "Ask about everything")
    }

    @Test func rule1EverythingRestoresKindsAndDropsItems() {
        var scope = AskScope(shipped: four)
        scope.toggle(kind: .notes)
        scope.choose(item: research)
        scope.everything()
        #expect(scope.isEverything)
        #expect(scope.items.isEmpty)
        let before = scope
        scope.everything()
        #expect(scope == before)
    }

    @Test func rule2ClickingAKindLeavesItOut() {
        var scope = AskScope(shipped: two)
        #expect(scope.toggle(kind: .chats) == nil)
        #expect(scope.label == "Dictations")
        #expect(scope.placeholder(short: false) == "Ask about your dictations")
        #expect(!scope.isChecked(.kind(.chats)))

        var wide = AskScope(shipped: four)
        wide.toggle(kind: .dictations)
        #expect(wide.label == "3 sources")
        wide.toggle(kind: .chats)
        #expect(wide.label == "Meetings + Notes")
        #expect(wide.placeholder(short: false) == "Ask about your meetings and your notes")
        #expect(wide.placeholder(short: true) == "Ask about 2 sources")
    }

    @Test func rule3AllKindsAgainIsEverything() {
        var scope = AskScope(shipped: two)
        scope.toggle(kind: .chats)
        #expect(scope.toggle(kind: .chats) == AskScope.announcement)
        #expect(scope.isEverything)
        #expect(AskScope.announcement == "All kinds chosen: Everything")

        var withItem = AskScope(shipped: four)
        withItem.choose(item: research)
        for kind in [AskScope.Kind.meetings, .notes, .dictations] { withItem.toggle(kind: kind) }
        #expect(!withItem.isEverything)
        #expect(withItem.toggle(kind: .chats) == AskScope.announcement)
        #expect(withItem.isEverything)
        #expect(withItem.items.isEmpty)
    }

    @Test func rule4ItemsNarrowFromEverythingAndAddOtherwise() {
        var scope = AskScope(shipped: four)
        scope.choose(item: pricing)
        #expect(scope.kinds.isEmpty)
        #expect(scope.items == [pricing])
        #expect(scope.label == "Pricing")
        #expect(scope.placeholder(short: false) == "Ask about the Pricing folder")

        var notes = AskScope(shipped: four)
        for kind in [AskScope.Kind.meetings, .dictations, .chats] { notes.toggle(kind: kind) }
        notes.choose(item: pricing)
        #expect(notes.label == "Notes + Pricing")
        #expect(notes.placeholder(short: false) == "Ask about your notes and the Pricing folder")
        notes.choose(item: research)
        #expect(notes.label == "3 sources")
        notes.choose(item: research)
        #expect(notes.items == [pricing])
    }

    @Test func rule5ClearingTheLastChoiceIsEverything() {
        var scope = AskScope(shipped: four)
        scope.choose(item: research)
        scope.clear(.item(research))
        #expect(scope.isEverything)

        var kinds = AskScope(shipped: two)
        kinds.toggle(kind: .chats)
        kinds.clear(.kind(.dictations))
        #expect(kinds.isEverything)
    }

    @Test func rule6OnlyShippedKindsAndOneKindEqualsEverything() {
        var one = AskScope(shipped: [.dictations])
        #expect(one.shipped == [.dictations])
        one.toggle(kind: .dictations)
        #expect(one.isEverything)
        one.toggle(kind: .notes)
        #expect(one.isEverything)
        #expect(!one.isChecked(.kind(.notes)))
    }

    @Test func labelsJoinKindsFirstWithinTwentyCharacters() {
        var scope = AskScope(shipped: four)
        for kind in [AskScope.Kind.meetings, .notes] { scope.toggle(kind: kind) }
        #expect(scope.label == "Dictations + Chats")
        #expect(scope.placeholder(short: false) == "Ask about your dictations and your chats")

        var long = AskScope(shipped: four)
        for kind in [AskScope.Kind.meetings, .notes, .chats] { long.toggle(kind: kind) }
        long.choose(item: AskScope.Item(id: "f9", name: "Customer research"))
        #expect(long.label == "2 sources")
    }

    @Test func sectionPresets() {
        #expect(AskScope.preset(for: "dictations", shipped: two).label == "Dictations")
        #expect(AskScope.preset(for: "home", shipped: two).isEverything)
        #expect(AskScope.preset(for: "ask", shipped: two).isEverything)
        #expect(AskScope.preset(for: "notes", shipped: two).isEverything)
        #expect(AskScope.preset(for: "notes", shipped: four).label == "Notes")
        #expect(AskScope.preset(for: "dictations", shipped: [.dictations]).isEverything)
    }

    @Test func adaptsToNewlyShippedKinds() {
        var dictations = AskScope(shipped: two)
        dictations.toggle(kind: .chats)
        #expect(AskScope(shipped: two).adapted(to: four).isEverything)
        #expect(dictations.adapted(to: four).label == "Dictations")
    }

    @Test func roundTripsThroughJSON() throws {
        var scope = AskScope(shipped: four)
        scope.toggle(kind: .notes)
        scope.choose(item: research)
        let data = try JSONEncoder().encode(scope)
        #expect(try JSONDecoder().decode(AskScope.self, from: data) == scope)
    }
}
