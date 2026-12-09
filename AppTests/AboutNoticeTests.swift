import Foundation
import Testing

@testable import Halo

@Suite @MainActor struct AboutNoticeTests {
    @Test func openingTheSparkleNoticePreservesTheBundledBytes() throws {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("HaloNotice-\(UUID().uuidString).bundle")
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app) }
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "io.github.camkeith.halo.notice-fixture"],
            format: .xml, options: 0)
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let notice = resources.appendingPathComponent("Sparkle-LICENSE.txt")
        let bytes = Data("Copyright Kornel Lesiński\n\n  [External notices]  \n\n".utf8)
        try bytes.write(to: notice)
        let bundle = try #require(Bundle(url: app))

        var displayed: String?
        let open = try #require(AboutPaneBuilder.sparkleNoticeAction(in: bundle) { displayed = $0 })
        #expect(displayed == nil)
        open()
        #expect(displayed.map { Data($0.utf8) } == bytes)
    }

    @Test func debugAboutOmitsTheUnbundledSparkleNotice() {
        #expect(Bundle.main.url(forResource: "Sparkle-LICENSE", withExtension: "txt") == nil)
        let action = AboutPaneBuilder.sparkleNoticeAction { _ in
            Issue.record("Unexpected notice in the Debug host")
        }
        #expect(action == nil)
    }
}
