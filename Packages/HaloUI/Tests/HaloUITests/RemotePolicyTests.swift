import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// The remote-resource rule (design D12, synthesis section 8 item 10): nothing rendered
/// fetches a URL by itself, `http` images are links, text from outside Halo asks first, and
/// every link that leaves Halo goes through `LinkPolicy` to an App closure.
@Suite @MainActor struct RemotePolicyTests {
    final class Recorder {
        var events: [String] = []
        var loads: [URL] = []
        var answer = true
        var offline = false
    }

    private func opener(_ recorder: Recorder) -> LinkOpener {
        LinkOpener(
            openInBrowser: { recorder.events.append("browser \($0.absoluteString)") },
            openInMail: { recorder.events.append("mail \($0.absoluteString)") },
            openOutside: { recorder.events.append("outside \($0.absoluteString)") },
            confirm: { message, title in
                recorder.events.append("confirm \(title): \(message)")
                return recorder.answer
            },
            loadImage: { url in
                recorder.events.append("load \(url.host() ?? "")")
                recorder.loads.append(url)
                return EmbedRenderTests.png()
            })
    }

    private static let threeImages = """
        ![](https://a.example/1.png)

        ![](https://b.example/2.png)

        ![](https://c.example/3.png)
        """

    @Test func renderingAndScrollingNeverLoads() throws {
        let recorder = Recorder()
        let plan = ReadingRenderer.plan(ReadingSource(text: Self.threeImages))
        #expect(plan.remoteImages.map(\.host) == ["a.example", "b.example", "c.example"])
        let harness = EditorHarness(height: 120)
        let renderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: try #require(UserDefaults(suiteName: "RemotePolicyTests"))),
            actions: ReadingActions(openNote: { _ in }, toggleTask: { _ in }, links: opener(recorder)))
        renderer.render(plan, into: harness.textView)
        let view = harness.textView
        let layoutManager = try #require(view.textLayoutManager)
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        for y in stride(from: 0, through: view.frame.height, by: 40) {
            harness.scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
            layoutManager.textViewportLayoutController.layoutViewport()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.visibleRect))
            view.cacheDisplay(in: view.visibleRect, to: bitmap)
        }
        #expect(recorder.loads.isEmpty)
        #expect(recorder.events.isEmpty)
        #expect(renderer.remoteImages?.offersLoadAll(at: 0) == true)
        #expect(renderer.remoteImages?.offersLoadAll(at: 1) == false)
        #expect(renderer.remoteImages?.states == [.idle, .idle, .idle])
    }

    @Test func loadInOwnTextLoadsOnceWithoutAsking() async {
        let recorder = Recorder()
        let plan = ReadingRenderer.plan(ReadingSource(text: "![](https://img.example/a.png)"))
        let group = RemoteImageGroup(images: plan.remoteImages, policy: LinkPolicy(opener: opener(recorder)))
        await group.load(0)
        #expect(recorder.events == ["load img.example"])
        #expect(group.states == [.loaded])
    }

    /// Offline in Settings › Privacy stops remote images too: Load and Load All request nothing, ask nothing, and the
    /// placeholder says why; turning Offline off lets the next click load.
    @Test func offlineLoadsNothingAndSaysWhy() async {
        let recorder = Recorder()
        recorder.offline = true
        var links = opener(recorder)
        links.isOffline = { recorder.offline }
        let text = Self.threeImages + "\n\nPasted: ![](https://d.example/4.png)"
        let length = (text as NSString).length
        let plan = ReadingRenderer.plan(
            ReadingSource(text: text, taint: [EditorTaintRun(start: length - 40, end: length, label: .thirdParty)]))
        let group = RemoteImageGroup(images: plan.remoteImages, policy: LinkPolicy(opener: links))

        await group.load(0)
        await group.loadAll()
        #expect(recorder.events.isEmpty)
        #expect(group.states == [.offline, .offline, .offline, .offline])
        #expect(RemoteImageView.line(.offline, host: "a.example") == RemoteImageView.offlineLine)
        #expect(RemoteImageView.line(.idle, host: "a.example") == "Leaves this Mac: a.example")

        recorder.offline = false
        await group.load(0)
        #expect(recorder.events == ["load a.example"])
        #expect(group.states.first == .loaded)
    }

    @Test func loadInPastedTextAsksFirst() async {
        let recorder = Recorder()
        let text = "Pasted: ![](https://img.example/a.png)"
        let plan = ReadingRenderer.plan(
            ReadingSource(
                text: text, taint: [EditorTaintRun(start: 0, end: (text as NSString).length, label: .thirdParty)]))
        #expect(plan.remoteImages.first?.isTainted == true)
        let group = RemoteImageGroup(images: plan.remoteImages, policy: LinkPolicy(opener: opener(recorder)))
        await group.load(0)
        #expect(
            recorder.events == [
                "confirm Load: Load an image from img.example? This text came from outside Halo, and loading tells img.example that this note was opened.",
                "load img.example",
            ])

        let declined = Recorder()
        declined.answer = false
        let refused = RemoteImageGroup(images: plan.remoteImages, policy: LinkPolicy(opener: opener(declined)))
        await refused.load(0)
        #expect(declined.loads.isEmpty)
        #expect(refused.states == [.idle])
    }

    @Test func plainHttpImageIsABrowserLink() throws {
        let plan = ReadingRenderer.plan(ReadingSource(text: "![chart](http://img.example/a.png)"))
        #expect(plan.remoteImages.isEmpty)
        #expect(plan.attachments.isEmpty)
        #expect(plan.text == "chart\u{2009}\u{2197}")
        #expect(plan.runs.contains { $0.role == .link(.url(URL(string: "http://img.example/a.png")!)) })
        let harness = EditorHarness()
        let renderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: try #require(UserDefaults(suiteName: "RemotePolicyTests"))),
            actions: .inert)
        renderer.render(plan, into: harness.textView)
        #expect(
            harness.textView.textStorage?.attribute(.toolTip, at: 0, effectiveRange: nil) as? String
                == "Opens in your browser")
    }

    @Test func loadAllWithOneTaintedImageAsksOnceThenLoadsAll() async {
        let recorder = Recorder()
        let text = Self.threeImages
        let last = (text as NSString).range(of: "![](https://c.example")
        let plan = ReadingRenderer.plan(
            ReadingSource(
                text: text, taint: [EditorTaintRun(start: last.location, end: (text as NSString).length, label: .mixed)]
            ))
        #expect(plan.remoteImages.map(\.isTainted) == [false, false, true])
        let group = RemoteImageGroup(images: plan.remoteImages, policy: LinkPolicy(opener: opener(recorder)))
        await group.loadAll()
        #expect(recorder.events.filter { $0.hasPrefix("confirm") }.count == 1)
        #expect(
            recorder.events.first?.hasPrefix("confirm Load All: Load images from a.example, b.example, and c.example?")
                == true)
        #expect(recorder.loads.count == 3)
        #expect(group.states == [.loaded, .loaded, .loaded])

        let declined = Recorder()
        declined.answer = false
        let partial = RemoteImageGroup(images: plan.remoteImages, policy: LinkPolicy(opener: opener(declined)))
        await partial.loadAll()
        #expect(declined.loads.map { $0.host() ?? "" } == ["a.example", "b.example"])
        #expect(partial.states == [.loaded, .loaded, .idle])
    }

    @Test func eachSchemeMapsToItsAction() async {
        #expect(LinkPolicy.action(for: URL(string: "https://example.com")!) == .browser)
        #expect(LinkPolicy.action(for: URL(string: "http://example.com")!) == .browser)
        #expect(LinkPolicy.action(for: URL(string: "mailto:sam@example.com")!) == .mail)
        // Halo's own links stay in Halo, with no question (add-small-requests D3).
        #expect(LinkPolicy.action(for: URL(string: "halo://meeting/m1")!) == .inHalo)
        #expect(LinkPolicy.hint(for: URL(string: "halo://meeting/m1")!) == "Opens in Halo")
        #expect(
            LinkPolicy.action(for: URL(fileURLWithPath: "/tmp/report.pdf"))
                == .ask("Open /tmp/report.pdf? It opens outside Halo."))
        #expect(
            LinkPolicy.action(for: URL(string: "zoommtg://join")!)
                == .ask("Open zoommtg://join? It opens outside Halo."))
        #expect(LinkPolicy.hint(for: URL(string: "https://example.com")!) == "Opens in your browser")
        #expect(LinkPolicy.hint(for: URL(string: "mailto:sam@example.com")!) == "Opens in Mail")

        let recorder = Recorder()
        let policy = LinkPolicy(opener: opener(recorder))
        policy.open(URL(string: "https://example.com")!)
        policy.open(URL(string: "mailto:sam@example.com")!)
        await policy.open(URL(string: "zoommtg://join")!)?.value
        #expect(
            recorder.events == [
                "browser https://example.com", "mail mailto:sam@example.com",
                "confirm Open: Open zoommtg://join? It opens outside Halo.", "outside zoommtg://join",
            ])

        // A `halo:` link the App does not know is never silent.
        var links = opener(recorder)
        links.openInHalo = { $0.host() == "meeting" }
        links.say = { recorder.events.append("say \($0)") }
        recorder.events = []
        await LinkPolicy(opener: links).open(URL(string: "halo://meeting/m1")!)?.value
        #expect(recorder.events.isEmpty)
        await LinkPolicy(opener: links).open(URL(string: "halo://settings")!)?.value
        #expect(recorder.events == ["say Halo can't open halo://settings. It doesn't lead to a note or a meeting."])
    }
}
