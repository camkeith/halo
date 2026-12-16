import CoreGraphics
import Foundation
import HaloPlatform
import Testing

/// Reads installed layouts by id through `TISCreateInputSourceList` with all installed
/// sources; no layout is selected (add-dictation tasks.md 6.3).
@MainActor
struct PasteKeyResolverTests {
    @Test(arguments: [
        ("com.apple.keylayout.US", CGKeyCode(9)),
        ("com.apple.keylayout.Dvorak", 47),
        ("com.apple.keylayout.Turkish", 8),
        ("com.apple.keylayout.DVORAK-QWERTYCMD", 9),
    ])
    func commandVKeyCode(layoutID: String, expected: CGKeyCode) throws {
        try #require(PasteKeyResolver.installedLayoutIDs().contains(layoutID))
        #expect(PasteKeyResolver.keyCode(inputSourceID: layoutID) == expected)
    }

    @Test func unknownLayoutHasNoKey() {
        #expect(PasteKeyResolver.keyCode(inputSourceID: "io.github.camkeith.halo.no-such-layout") == nil)
    }

    @Test func emptyLayoutDataHasNoKey() {
        #expect(PasteKeyResolver.keyCode(layoutData: Data()) == nil)
    }

    @Test func currentLayoutHasAKeyAndIsCached() {
        let resolver = PasteKeyResolver()
        let first = resolver.current()
        #expect(first != nil)
        #expect(resolver.current() == first)
    }
}
