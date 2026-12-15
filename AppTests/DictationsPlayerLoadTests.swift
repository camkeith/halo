import AppKit
import HaloCore
import HaloData
import Testing

@testable import Halo
@testable import HaloUI

/// When a recording is decrypted and for how long (add-transcript-player D9): only for a detail on screen in the open
/// window, or while it plays.
extension DictationsModelTests {
    @Test func nothingIsReadUntilADetailIsShown() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let older = DictationHistory.key(try await dictate(fixture.store, "older words", minutesAgo: 10))
        let newer = DictationHistory.key(try await dictate(fixture.store, "newer words", minutesAgo: 5))
        let gated = GatedReads(fixture.store)
        let player = timingPlayer()
        // As at launch: the library opened, the newest dictation is selected, and no window shows it.
        let model = await makeModel(
            gated, speech: ScriptedSpeech([]).transcriber, player: player, dwellClock: TestClock())
        #expect(model.selection == newer)
        await model.refresh(id: newer)
        await model.select(id: older)
        await model.select(id: newer)
        try await Task.sleep(for: .milliseconds(50))
        #expect(gated.reads == 0)
        #expect(player.loadedID == nil)

        model.detailShown(newer)
        #expect(await eventually { player.loadedID == newer })
        let audio = try #require(player.audio)
        #expect(gated.reads == 1)

        // The window closes, and the next dictation changes the list.
        model.stopPlayback()
        #expect(audio.isUnloaded)
        await model.refresh(id: newer)
        try await Task.sleep(for: .milliseconds(50))
        #expect(player.loadedID == nil)
        #expect(gated.reads == 1)

        // The window comes back on the same detail.
        model.detailShown(newer)
        #expect(await eventually { model.state.detail?.player?.availability == .ready })
        #expect(gated.reads == 2)
    }

    @Test func leavingTheDetailUnloadsUnlessItPlaysOn() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let key = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 5))
        let player = timingPlayer()
        let speech = TimingSpeech(words: Self.violetHarbor)
        speech.hold(true)
        let model = await makeModel(
            fixture.store, speech: speech.transcriber, player: player, dwellClock: TestClock(), showsDetail: true)
        #expect(await eventually { player.loadedID == key })
        model.detailShown(nil)
        #expect(player.loadedID == nil)

        model.detailShown(key)
        #expect(await eventually { player.loadedID == key })
        await model.play(id: key)
        #expect(await eventually { speech.timingBegins == 1 })
        let audio = try #require(player.audio)
        model.detailShown(nil)
        #expect(player.isPlaying)
        // No text is on screen to light, so the running pass stops.
        #expect(await eventually { speech.cancels >= 1 })
        player.pause()
        #expect(player.loadedID == nil)
        #expect(audio.isUnloaded)
    }

    /// Play from a row's menu reads its recording for that playback only, and starts no timing pass.
    @Test func aRowPlaysWithoutADetailAndIsUnloadedWhenItStops() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let older = DictationHistory.key(try await dictate(fixture.store, "older words", minutesAgo: 10))
        try await dictate(fixture.store, "newer words", minutesAgo: 5)
        let gated = GatedReads(fixture.store)
        let player = timingPlayer()
        let model = await makeModel(
            gated, speech: ScriptedSpeech([]).transcriber, player: player, dwellClock: TestClock())
        await model.play(id: older)
        #expect(player.isPlaying && player.loadedID == older)
        #expect(gated.reads == 1)
        #expect(model.timingPassesStarted == 0)
        model.captureWillStart()
        #expect(player.loadedID == nil)
    }

    @Test func playJoinsTheReadThatIsRunning() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let key = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 5))
        let gated = GatedReads(fixture.store)
        await gated.close()
        let player = timingPlayer()
        let model = await makeModel(
            gated, speech: TimingSpeech(words: Self.violetHarbor).transcriber, player: player,
            dwellClock: TestClock(), showsDetail: true)
        #expect(await eventually { gated.waiting })
        let play = Task { await model.play(id: key) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(gated.reads == 1)
        await gated.open()
        await play.value
        #expect(player.isPlaying)
        #expect(gated.reads == 1)
    }

    /// The real window: its navigation path and closing decide what is loaded, and which dictation Controls plays.
    @Test func theWindowLoadsOnlyTheDetailItShows() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let key = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 5))
        let player = timingPlayer()
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber, player: player, dwellClock: TestClock())
        let library = LibraryWindowModel(store: fixture.store, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let controller = MainWindowController(model: library, dictations: model)
        controller.window.setFrameAutosaveName("")
        defer { controller.window.close() }
        let play = #selector(MainWindowController.togglePlayback(_:))
        let skip = #selector(MainWindowController.skipForwardPlayback(_:))

        controller.show()
        library.state.select(.section(.home))
        #expect(!controller.canPerformPlayback(play))
        library.state.select(.section(.dictations))
        #expect(controller.canPerformPlayback(play))
        #expect(!controller.canPerformPlayback(skip))
        #expect(player.loadedID == nil)

        // A row opens from the drawn list. On macOS 27 a push made before the window's first frame, together with the
        // section change, is lost; Open Dictations navigates before showing (the test below).
        #expect(await eventually { controller.window.title == "Dictations" })
        library.state.open(.item(.dictation, key))
        #expect(await eventually { player.loadedID == key })
        #expect(controller.canPerformPlayback(skip))
        controller.window.close()
        #expect(player.loadedID == nil)
        controller.show()
        #expect(library.state.path == [.item(.dictation, key)])
        #expect(await eventually { model.state.detail?.player?.availability == .ready })
        library.state.back()
        #expect(await eventually { player.loadedID == nil })
    }

    /// Open from the status item, the bar, the island or a toast, on a window not yet shown: the detail stays pushed
    /// and its recording loads. Showing first and navigating after lost the push on macOS 27.
    @Test func openDictationsShowsTheDetailOnANewWindow() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let key = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 5))
        let player = timingPlayer()
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber, player: player, dwellClock: TestClock())
        let library = LibraryWindowModel(store: fixture.store, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let controller = MainWindowController(model: library, dictations: model)
        controller.window.setFrameAutosaveName("")
        defer { controller.window.close() }

        controller.showDictations(selecting: key)
        #expect(await eventually { controller.window.title == "Dictation" })
        #expect(await eventually { player.loadedID == key })
        #expect(library.state.destination == .section(.dictations))
        #expect(library.state.path == [.item(.dictation, key)])
    }
}
