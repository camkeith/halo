import AppKit
import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Teach Halo's app wiring (add-personalization task 7.5) over a temporary library: what each outcome writes, the
/// notice it shows and what that notice's action does. The selection read itself is `TeachHaloTests` in HaloPlatform.
@Suite(.serialized) @MainActor struct TeachHaloWiringTests {
    /// Small words are common; names are not.
    private static let spelling = SpellCheckerCommonWords(
        lookup: SpellLookup(
            languages: { ["en"] },
            isCorrect: { word, _ in ["send", "it", "to", "the", "notes"].contains(word) }))

    private final class Notices {
        var shown: [PersonalNotice] = []
    }

    private func make(
        _ library: TemporaryStore, read: TeachOutcome = .needsSelection, lastText: String? = nil
    ) -> (TeachHaloWiring, Notices) {
        let notices = Notices()
        let wiring = TeachHaloWiring(
            environment: TeachHaloWiring.Environment(
                read: { read }, lastText: { lastText }, spelling: Self.spelling, language: { .en }),
            show: { notices.shown.append($0) })
        wiring.store = PersonalizationStore(
            backend: library.store,
            hooks: PersonalizationStore.Hooks(publish: { _ in }, prepareBoosting: { _ in }, log: { _ in }))
        return (wiring, notices)
    }

    @Test func aSelectionAddsTheWordAndAliasWithUndo() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let selection = TeachHalo.accept(
            text: "Siobhan", lastText: "send it to Shivon", spelling: Self.spelling, language: .en)
        #expect(selection == .aliased("Siobhan", alias: "Shivon"))
        let (wiring, notices) = make(library, read: selection, lastText: "send it to Shivon")

        await wiring.run()
        let notice = try #require(notices.shown.first)
        #expect(notices.shown.count == 1)
        #expect(notice.notice == .learned(term: "Siobhan", alias: "Shivon"))
        #expect(notice.notice.message == "Halo will write \u{201C}Siobhan\u{201D} for \u{201C}Shivon\u{201D}.")
        let entries = try await library.store.dictionaryEntries()
        #expect(entries.map(\.term) == ["Siobhan"])
        #expect(entries.first?.source == .manual)
        let aliases = try await library.store.aliases()
        #expect(aliases.map(\.text) == ["Shivon"])
        #expect(aliases.first?.learnedVia == .teach)

        // One Undo removes both rows: they were one change set.
        let undo = try #require(notice.action)
        undo()
        #expect(await eventuallyAsync { (try? await library.store.dictionaryEntries().isEmpty) == true })
        #expect(try await library.store.aliases().isEmpty)
    }

    @Test func theClipboardIsOnlyAddedAfterAdd() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let (wiring, notices) = make(library, read: .confirm("Siobhan"))

        await wiring.run()
        let notice = try #require(notices.shown.first)
        #expect(notice.notice == .teachHaloConfirm(text: "Siobhan"))
        #expect(notice.notice.actionTitle == "Add")
        #expect(notice.notice.cancelTitle == "Cancel")
        #expect(try await library.store.dictionaryEntries().isEmpty)

        let add = try #require(notice.action)
        add()
        #expect(await eventuallyAsync { (try? await library.store.dictionaryEntries().map(\.term)) == ["Siobhan"] })
        #expect(await eventually { notices.shown.count == 2 })
        #expect(notices.shown.last?.notice == .learned(term: "Siobhan", alias: nil))
    }

    @Test func hintsStoreNothing() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        for (outcome, expected) in [
            (TeachOutcome.needsSelection, FloatingBarNotice.teachHaloNeedsSelection),
            (.needsCopy, .teachHaloNeedsCopy), (.tooLong, .teachHaloTooLong),
        ] {
            let (wiring, notices) = make(library, read: outcome)
            await wiring.run()
            #expect(notices.shown.map(\.notice) == [expected])
            #expect(notices.shown.first?.action == nil)
        }
        #expect(try await library.store.dictionaryEntries().isEmpty)
    }

    /// A word already in the dictionary says so, with no Undo; a locked library says it is locked (D13).
    @Test func aKnownWordAndALockedLibrarySaySo() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        _ = try await library.store.addWord(term: "Siobhan")
        let (wiring, notices) = make(library, read: .added("Siobhan"))
        await wiring.run()
        #expect(notices.shown.map(\.notice) == [.teachHaloKnown(term: "Siobhan")])
        #expect(notices.shown.first?.notice.message == "\u{201C}Siobhan\u{201D} is already in your dictionary.")
        #expect(notices.shown.first?.action == nil)
        #expect(try await library.store.dictionaryEntries().count == 1)

        wiring.store = nil
        await wiring.run()
        #expect(notices.shown.last?.notice == .teachHaloLocked)
        #expect(notices.shown.last?.notice.message == "Halo's library is locked, so it can't add words right now.")
        #expect(notices.shown.last?.action == nil)
    }

    @Test func theServiceAddsThePasteboardSelection() async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let (wiring, notices) = make(library)
        let service = TeachHaloService(teach: wiring)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("halo-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("Siobhan", forType: .string)
        var error: NSString?

        service.addToDictionary(pasteboard, userData: nil, error: &error)
        #expect(error == nil)
        #expect(await eventuallyAsync { (try? await library.store.dictionaryEntries().map(\.term)) == ["Siobhan"] })
        #expect(await eventually { notices.shown.first?.notice == .learned(term: "Siobhan", alias: nil) })

        let empty = NSPasteboard(name: NSPasteboard.Name("halo-tests-\(UUID().uuidString)"))
        defer { empty.releaseGlobally() }
        empty.clearContents()
        service.addToDictionary(empty, userData: nil, error: &error)
        #expect(error != nil)
    }
}

/// `eventually` for a condition that reads the store: polls every 5 ms until it holds or 5 s pass.
@MainActor func eventuallyAsync(_ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}
