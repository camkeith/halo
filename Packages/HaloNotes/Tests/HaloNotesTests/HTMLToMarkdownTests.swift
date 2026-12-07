import Foundation
import HaloNotes
import Testing

/// Records every request any `URLSession` built with the shared configuration would
/// make while it is registered. Supplementary: the converter holds no session at
/// all, which the source check below proves.
final class RecordingURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorded: [URL] = []

    static var requests: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    override class func canInit(with request: URLRequest) -> Bool {
        lock.lock()
        recorded.append(request.url ?? URL(fileURLWithPath: "/"))
        lock.unlock()
        return false
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
}

/// `HTMLToMarkdown` (design D19, notes-markdown "HTML conversion never fetches").
@Suite struct HTMLToMarkdownTests {
    @Test func trackingPixelIsTextAndNothingIsRequested() {
        URLProtocol.registerClass(RecordingURLProtocol.self)
        defer { URLProtocol.unregisterClass(RecordingURLProtocol.self) }
        let markdown = HTMLToMarkdown.convert(#"<p>Hi</p><img src="https://tracker.example/p.gif">"#)
        #expect(markdown == "Hi\n\n![](https://tracker.example/p.gif)")
        #expect(!RecordingURLProtocol.requests.contains { $0.host == "tracker.example" })
    }

    @Test func sourceUsesNoHTMLImportWebKitOrNetwork() throws {
        let tests = URL(fileURLWithPath: #filePath)
        let source = tests.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/HaloNotes/HTMLToMarkdown.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        #expect(text.contains("enum HTMLToMarkdown"))
        for forbidden in ["NSAttributedString", "WebKit", "WKWebView", "URLSession", "NSURLConnection", "URLRequest"] {
            #expect(!text.contains(forbidden), "\(forbidden)")
        }
    }

    @Test func headingsAndParagraphs() {
        let html = "<h1>Title</h1><h3>Sub <em>part</em></h3><p>One\n  two</p><p>Three<br>four</p><hr><h6></h6>"
        #expect(HTMLToMarkdown.convert(html) == "# Title\n\n### Sub *part*\n\nOne two\n\nThree  \nfour\n\n---")
    }

    @Test func inlineFormatting() {
        let html =
            #"<p><b>bold</b>, <strong> strong </strong>, <i>it</i>, <code>a`b</code>, <del>gone</del>, "#
            + ##"<mark>key</mark>, <a href="https://example.com/a?x=1&amp;y=2">site</a>, <a href="#x"></a>, "##
            + #"<a href="javascript:alert(1)">js</a>, <a href="a b.md">spaced</a></p>"#
        #expect(
            HTMLToMarkdown.convert(html)
                == "**bold**, **strong** , *it*, ``a`b``, ~~gone~~, ==key==, [site](https://example.com/a?x=1&y=2), "
                + "[#x](#x), js, [spaced](<a b.md>)")
    }

    @Test func nestedLists() {
        let html = """
            <ul>
              <li>One
                <ul><li>One A</li><li>One B<ol start="3"><li>deep</li><li>deeper</li></ol></li></ul>
              </li>
              <li><p>Two</p></li>
              <li><input type="checkbox" checked> done</li>
              <li><input type="checkbox"> todo
            </ul>
            <ol><li>first<li>second</ol>
            """
        let expected = """
            - One
              - One A
              - One B
                3. deep
                4. deeper
            - Two
            - [x] done
            - [ ] todo

            1. first
            2. second
            """
        #expect(HTMLToMarkdown.convert(html) == expected)
    }

    @Test func tableToGFM() {
        let html = """
            <table>
              <thead><tr><th>Name</th><th>Role</th></tr></thead>
              <tbody>
                <tr><td>Ada</td><td>Math | code</td></tr>
                <tr><td><b>Grace</b></td></tr>
              </tbody>
            </table>
            """
        let expected = """
            | Name | Role |
            | --- | --- |
            | Ada | Math \\| code |
            | **Grace** |  |
            """
        #expect(HTMLToMarkdown.convert(html) == expected)
        #expect(HaloMarkdown.parse(expected).blocks.contains { $0.kind == .table })
    }

    @Test func scriptAndStyleAreDroppedWithTheirContents() {
        let html = """
            <html><head><title>T</title><style>p { color: red }</style></head>
            <body><!--StartFragment--><script>alert("<p>x</p>")</script><p>Kept</p>
            <SCRIPT type="text/javascript">var a = 1;</SCRIPT><style>b{}</style>tail<!--EndFragment--></body></html>
            """
        #expect(HTMLToMarkdown.convert(html) == "Kept\n\ntail")
    }

    @Test func entitiesAreDecoded() {
        let html =
            "<p>&lt;tag&gt; &amp; &quot;q&quot; &#39;s&#39; &#x1F44D; &hellip; caf&eacute; &Ntilde; &bogus; 5 &amp 6 &#0;</p>"
        #expect(
            HTMLToMarkdown.convert(html) == "<tag> & \"q\" 's' 👍 \u{2026} caf\u{E9} \u{D1} &bogus; 5 &amp 6 \u{FFFD}")
        #expect(HTMLToMarkdown.convert("<p>a&nbsp;&nbsp;b</p>") == "a b")
    }

    @Test func preAndBlockQuote() {
        let html = """
            <pre><code class="language-swift">let a = "```"
            print(a)
            </code></pre>
            <blockquote><p>Quoted</p><p>Second</p></blockquote>
            """
        let expected = """
            ````swift
            let a = "```"
            print(a)
            ````

            > Quoted
            >
            > Second
            """
        #expect(HTMLToMarkdown.convert(html) == expected)
    }

    @Test func malformedHTMLNeverFails() {
        let cases: [(String, String)] = [
            ("<p>open <b>bold <i>both", "open **bold *both***"),
            ("</div></p>text</b>", "text"),
            ("<p>a<p>b", "a\n\nb"),
            ("a < b and c<d", "a < b and c"),
            ("<img src=x alt='unterminated", ""),
            ("<!-- never closed", ""),
            ("<script>never closed", ""),
            ("<", "<"),
            ("", ""),
            ("<li>loose item", "- loose item"),
            ("<table><td>a<td>b<tr><td>c", "| a | b |\n| --- | --- |\n| c |  |"),
        ]
        for (html, expected) in cases {
            #expect(HTMLToMarkdown.convert(html) == expected, "\(html)")
        }
    }

    @Test func deepNestingIsBounded() {
        let depth = 20_000
        let html =
            String(repeating: "<div><span>", count: depth) + "deep" + String(repeating: "</span></div>", count: depth)
        #expect(HTMLToMarkdown.convert(html) == "deep")
    }

    @Test func imagesBecomeText() {
        let html = #"<p>See <img alt="A chart" src="https://example.com/c.png" width="1"> and <img src="">.</p>"#
        #expect(HTMLToMarkdown.convert(html) == "See ![A chart](https://example.com/c.png) and .")
    }
}
