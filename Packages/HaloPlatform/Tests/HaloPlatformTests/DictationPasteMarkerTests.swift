import AppKit
import HaloPlatform
import Testing

/// The per-launch dictated marker (add-notes-editor design.md D8): Copy Last Transcript and the copied-instead
/// clipboard of a no-field dictation carry it; the insertion pasteboard for other apps does not.
@MainActor
struct DictationPasteMarkerTests {
    private let world = World()
    private let marker = DictationPasteMarker()

    private func writer(_ store: RecordingPasteboard) -> PasteboardWriter {
        PasteboardWriter(pasteboard: store, sourceBundleID: "io.github.camkeith.halo.dev", marker: marker)
    }

    private func inserter(_ writer: PasteboardWriter) -> TextInserter {
        TextInserter(
            accessibility: world, pasteboard: writer, snapshotter: FakeSnapshotter(world: world),
            poster: world.makePoster(), clock: world.clock, scope: { .full }, trusted: { _ in true },
            pasteKey: { 9 }, inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0))
    }

    @Test func copyLastCarriesTheToken() throws {
        let store = RecordingPasteboard()
        defer { store.release() }
        _ = inserter(writer(store)).copy("call the bank")
        let item = try #require(store.pasteboard.pasteboardItems?.first)
        #expect(item.string(forType: .string) == "call the bank")
        #expect(item.string(forType: DictationPasteMarker.type) == marker.token(for: "call the bank"))
        #expect(!item.types.contains(PasteboardWriter.concealedType))
    }

    @Test func aNoFieldDictationCarriesTheTokenWithTheMarkers() async throws {
        let store = RecordingPasteboard()
        defer { store.release() }
        let target = InsertionTarget(
            app: FrontmostApp(pid: 4242, bundleID: "com.apple.finder", name: "Finder", bundleURL: nil),
            appClass: .other, focus: .noFocusedElement)
        let result = await inserter(writer(store)).insert("call the bank", into: target)
        #expect(result.outcome == .failed(.copiedInstead(.noTextField, appName: "Finder")))
        #expect(store.options == [.currentHostOnly])
        let item = try #require(store.pasteboard.pasteboardItems?.first)
        #expect(item.string(forType: DictationPasteMarker.type) == marker.token(for: "call the bank"))
        for type in PasteboardClientTests.markers { #expect(item.types.contains(type)) }
    }

    @Test func theInsertionItemDoesNotCarryIt() throws {
        let store = RecordingPasteboard()
        defer { store.release() }
        let writer = writer(store)
        _ = writer.writePromise("words")
        var item = try #require(store.pasteboard.pasteboardItems?.first)
        #expect(!item.types.contains(DictationPasteMarker.type))
        _ = writer.writePlain("words", markers: true, dictated: false)
        item = try #require(store.pasteboard.pasteboardItems?.first)
        #expect(!item.types.contains(DictationPasteMarker.type))
    }

    @Test func twoLaunchesHaveDifferentTokens() {
        let other = DictationPasteMarker()
        let token = marker.token(for: "call the bank")
        #expect(token != other.token(for: "call the bank"))
        #expect(token.count == 64)
        let hex = token.allSatisfy { $0.isHexDigit && !$0.isUppercase }
        #expect(hex)
        #expect(marker.matches(token, for: "call the bank"))
        #expect(!marker.matches(other.token(for: "call the bank"), for: "call the bank"))
        #expect(DictationPasteMarker.current == DictationPasteMarker.current)
    }

    /// Review round 1: another app that copies the marker off the pasteboard cannot put it on its own text.
    @Test func aTokenFitsOnlyTheTextItWasMadeFor() {
        let token = marker.token(for: "call the bank")
        #expect(token == marker.token(for: "call the bank"))
        #expect(!marker.matches(token, for: "wire the money"))
        #expect(!marker.matches(token, for: "call the bank "))
        #expect(!marker.matches(token, for: ""))
        #expect(!marker.matches("", for: "call the bank"))
        #expect(!marker.matches(String(token.dropLast()), for: "call the bank"))
    }

    @Test func theTokenNeverReachesALogFormatter() {
        var dumped = ""
        dump(marker, to: &dumped)
        let token = marker.token(for: "call the bank")
        for shown in ["\(marker)", String(describing: marker), String(reflecting: marker), dumped] {
            #expect(!shown.contains(token))
            #expect(!shown.contains("call the bank"))
        }
    }
}
