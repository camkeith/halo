import Foundation

/// Converts pasted HTML to Halo Markdown with its own tolerant tokenizer (design
/// D19). Nothing here renders HTML or loads a resource: an image becomes
/// `![alt](src)` text and is never fetched. Malformed HTML never fails; unclosed
/// tags close at the end, and stray end tags are ignored.
public enum HTMLToMarkdown {
    public static func convert(_ html: String) -> String {
        let root = TreeBuilder.build(Tokenizer.tokens(html))
        var flow = Flow()
        Renderer.walk(root, into: &flow)
        flow.flush()
        return flow.blocks.joined(separator: "\n\n")
    }

    // MARK: Tokens

    enum Token: Equatable {
        case text(String)
        case start(name: String, attributes: [String: String], selfClosing: Bool)
        case end(name: String)
    }

    enum Tokenizer {
        /// Elements whose content is dropped unparsed, with the element.
        static let dropped: Set<String> = ["script", "style", "title", "template", "textarea", "xmp"]

        static func tokens(_ html: String) -> [Token] {
            let s = Array(html.unicodeScalars)
            var tokens: [Token] = []
            var text = String.UnicodeScalarView()
            var i = 0
            func flushText() {
                if !text.isEmpty { tokens.append(.text(Entities.decode(String(text)))) }
                text = String.UnicodeScalarView()
            }
            while i < s.count {
                guard s[i] == "<", i + 1 < s.count else {
                    text.append(s[i])
                    i += 1
                    continue
                }
                let next = s[i + 1]
                if next == "!" || next == "?" {
                    // Comments, doctypes, CDATA and processing instructions are dropped.
                    flushText()
                    if match(s, i, "<!--") {
                        i = find(s, "-->", from: i + 4).map { $0 + 3 } ?? s.count
                    } else {
                        i = find(s, ">", from: i + 2).map { $0 + 1 } ?? s.count
                    }
                    continue
                }
                let isEnd = next == "/"
                let nameStart = isEnd ? i + 2 : i + 1
                guard nameStart < s.count, isLetter(s[nameStart]) else {
                    text.append(s[i])
                    i += 1
                    continue
                }
                flushText()
                var j = nameStart
                while j < s.count, !isSpace(s[j]), s[j] != "/", s[j] != ">" { j += 1 }
                let name = String(String.UnicodeScalarView(s[nameStart..<j])).lowercased()
                // A tag the input ends inside is dropped, as browsers do.
                guard let (attributes, selfClosing, after) = parseAttributes(s, from: j) else { break }
                if isEnd {
                    tokens.append(.end(name: name))
                    i = after
                    continue
                }
                if dropped.contains(name) {
                    let close = findClose(s, name: name, from: after)
                    i = close
                    continue
                }
                tokens.append(.start(name: name, attributes: attributes, selfClosing: selfClosing))
                i = after
            }
            flushText()
            return tokens
        }

        /// Attributes up to the closing `>`, whether the tag ends with `/>`, and the
        /// offset after the tag; nil when the input ends first.
        static func parseAttributes(_ s: [Unicode.Scalar], from start: Int) -> ([String: String], Bool, Int)? {
            var attributes: [String: String] = [:]
            var i = start
            var selfClosing = false
            while i < s.count {
                while i < s.count, isSpace(s[i]) { i += 1 }
                guard i < s.count else { break }
                if s[i] == ">" { return (attributes, selfClosing, i + 1) }
                if s[i] == "/" {
                    selfClosing = true
                    i += 1
                    continue
                }
                selfClosing = false
                var j = i
                while j < s.count, !isSpace(s[j]), s[j] != "=", s[j] != ">", s[j] != "/" || j == i { j += 1 }
                let name = String(String.UnicodeScalarView(s[i..<j])).lowercased()
                i = j
                while i < s.count, isSpace(s[i]) { i += 1 }
                var value = ""
                if i < s.count, s[i] == "=" {
                    i += 1
                    while i < s.count, isSpace(s[i]) { i += 1 }
                    if i < s.count, s[i] == "\"" || s[i] == "'" {
                        let quote = s[i]
                        var k = i + 1
                        while k < s.count, s[k] != quote { k += 1 }
                        value = String(String.UnicodeScalarView(s[(i + 1)..<k]))
                        i = min(k + 1, s.count)
                    } else {
                        var k = i
                        while k < s.count, !isSpace(s[k]), s[k] != ">" { k += 1 }
                        value = String(String.UnicodeScalarView(s[i..<k]))
                        i = k
                    }
                }
                if !name.isEmpty, attributes[name] == nil { attributes[name] = Entities.decode(value) }
            }
            return nil
        }

        /// The offset after `</name ...>`, or the end of the input.
        static func findClose(_ s: [Unicode.Scalar], name: String, from start: Int) -> Int {
            var i = start
            while let open = find(s, "</", from: i) {
                let nameEnd = open + 2 + name.unicodeScalars.count
                if nameEnd <= s.count,
                    String(String.UnicodeScalarView(s[(open + 2)..<nameEnd])).lowercased() == name,
                    nameEnd == s.count || isSpace(s[nameEnd]) || s[nameEnd] == ">" || s[nameEnd] == "/"
                {
                    return find(s, ">", from: nameEnd).map { $0 + 1 } ?? s.count
                }
                i = open + 2
            }
            return s.count
        }

        static func match(_ s: [Unicode.Scalar], _ at: Int, _ ascii: String) -> Bool {
            var i = at
            for scalar in ascii.unicodeScalars {
                guard i < s.count, s[i] == scalar else { return false }
                i += 1
            }
            return true
        }

        static func find(_ s: [Unicode.Scalar], _ ascii: String, from start: Int) -> Int? {
            var i = start
            while i < s.count {
                if match(s, i, ascii) { return i }
                i += 1
            }
            return nil
        }

        static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
            (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z")
        }

        static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
            scalar == " " || scalar == "\n" || scalar == "\t" || scalar == "\r" || scalar == "\u{0C}"
        }
    }

    // MARK: Tree

    final class Node {
        let name: String
        let attributes: [String: String]
        var children: [Child] = []

        init(name: String, attributes: [String: String] = [:]) {
            self.name = name
            self.attributes = attributes
        }
    }

    enum Child {
        case text(String)
        case element(Node)
    }

    enum TreeBuilder {
        static let void: Set<String> = [
            "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr",
        ]
        /// Starting one of these closes an open `p`, as HTML does.
        static let closesParagraph: Set<String> = [
            "p", "div", "ul", "ol", "li", "table", "pre", "blockquote", "hr", "h1", "h2", "h3", "h4", "h5", "h6",
            "section", "article", "header", "footer", "dl", "figure",
        ]

        /// Deeper elements become siblings, so rendering recursion stays bounded
        /// whatever the pasted HTML nests.
        static let maxDepth = 128

        static func build(_ tokens: [Token]) -> Node {
            let root = Node(name: "#root")
            var stack: [Node] = [root]
            func close(upTo name: String, within boundaries: Set<String>) {
                guard let index = stack.lastIndex(where: { $0.name == name || boundaries.contains($0.name) }),
                    index > 0, stack[index].name == name
                else { return }
                stack.removeSubrange(index...)
            }
            for token in tokens {
                switch token {
                case .text(let text):
                    stack.last!.children.append(.text(text))
                case .start(let name, let attributes, let selfClosing):
                    if closesParagraph.contains(name), stack.last!.name == "p" { stack.removeLast() }
                    switch name {
                    case "li": close(upTo: "li", within: ["ul", "ol"])
                    case "dt", "dd":
                        close(upTo: "dt", within: ["dl"])
                        close(upTo: "dd", within: ["dl"])
                    case "tr":
                        close(upTo: "tr", within: ["table", "thead", "tbody", "tfoot"])
                    case "td", "th":
                        close(upTo: "td", within: ["tr", "table"])
                        close(upTo: "th", within: ["tr", "table"])
                        if ["table", "thead", "tbody", "tfoot"].contains(stack.last!.name) {
                            // A cell outside a row gets the row HTML implies.
                            let row = Node(name: "tr")
                            stack.last!.children.append(.element(row))
                            stack.append(row)
                        }
                    case "thead", "tbody", "tfoot":
                        for section in ["thead", "tbody", "tfoot"] { close(upTo: section, within: ["table"]) }
                    default:
                        break
                    }
                    let node = Node(name: name, attributes: attributes)
                    stack.last!.children.append(.element(node))
                    if !selfClosing, !void.contains(name), stack.count < maxDepth { stack.append(node) }
                case .end(let name):
                    if let index = stack.lastIndex(where: { $0.name == name }), index > 0 {
                        stack.removeSubrange(index...)
                    }
                }
            }
            return root
        }
    }

    // MARK: Rendering

    /// Blocks so far and the inline text of the block being built. A line break
    /// inside inline text is held as U+2028 until the block is flushed.
    struct Flow {
        var blocks: [String] = []
        var inline = ""

        mutating func flush() {
            let lines = Renderer.collapse(inline).split(separator: "\u{2028}", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let kept = lines.drop(while: \.isEmpty).reversed().drop(while: \.isEmpty).reversed()
            if !kept.isEmpty { blocks.append(kept.joined(separator: "  \n")) }
            inline = ""
        }

        mutating func add(_ block: String) {
            flush()
            if !block.isEmpty { blocks.append(block) }
        }
    }

    enum Renderer {
        static let containers: Set<String> = [
            "p", "div", "section", "article", "header", "footer", "main", "nav", "aside", "figure", "figcaption",
            "address", "dl", "dt", "dd", "center", "details", "summary", "fieldset", "form",
        ]
        /// Inline elements rendered as Markdown; their content is read as inline text.
        static let formatting: Set<String> = [
            "br", "b", "strong", "i", "em", "cite", "dfn", "del", "s", "strike", "mark", "code", "kbd", "samp", "tt",
            "a", "img", "input",
        ]
        static let ignored: Set<String> = [
            "head", "svg", "math", "iframe", "object", "embed", "video", "audio", "canvas", "noscript", "select",
            "button", "map", "picture", "source", "meta", "link",
        ]

        static func walk(_ node: Node, into flow: inout Flow) {
            for child in node.children {
                switch child {
                case .text(let text):
                    flow.inline += text
                case .element(let element):
                    walkElement(element, into: &flow)
                }
            }
        }

        static func walkElement(_ element: Node, into flow: inout Flow) {
            let name = element.name
            if ignored.contains(name) { return }
            if containers.contains(name) {
                flow.flush()
                walk(element, into: &flow)
                flow.flush()
                return
            }
            switch name {
            case "h1", "h2", "h3", "h4", "h5", "h6":
                let text = singleLine(inline(element.children))
                flow.add(text.isEmpty ? "" : String(repeating: "#", count: Int(String(name.last!))!) + " " + text)
            case "ul", "ol":
                flow.add(list(element, ordered: name == "ol"))
            case "li":
                flow.add(list(Node(name: "ul", attributes: [:], children: [.element(element)]), ordered: false))
            case "pre":
                flow.add(codeBlock(element))
            case "blockquote":
                var inner = Flow()
                walk(element, into: &inner)
                inner.flush()
                let body = inner.blocks.joined(separator: "\n\n")
                flow.add(
                    body.isEmpty
                        ? ""
                        : body.split(separator: "\n", omittingEmptySubsequences: false)
                            .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n"))
            case "table":
                flow.add(table(element))
            case "hr":
                flow.add("---")
            case let name where formatting.contains(name):
                flow.inline += inlineElement(element)
            default:
                // `html`, `body`, `span`, `font` and unknown elements are transparent.
                walk(element, into: &flow)
            }
        }

        // MARK: Inline

        static func inline(_ children: [Child]) -> String {
            var result = ""
            for child in children {
                switch child {
                case .text(let text): result += text
                case .element(let element): result += inlineElement(element)
                }
            }
            return result
        }

        static func inlineElement(_ element: Node) -> String {
            switch element.name {
            case let name where ignored.contains(name):
                return ""
            case "br":
                return "\u{2028}"
            case "b", "strong":
                return wrap(inline(element.children), "**")
            case "i", "em", "cite", "dfn":
                return wrap(inline(element.children), "*")
            case "del", "s", "strike":
                return wrap(inline(element.children), "~~")
            case "mark":
                return wrap(inline(element.children), "==")
            case "code", "kbd", "samp", "tt":
                return codeSpan(collapse(textContent(element)))
            case "a":
                let text = singleLine(inline(element.children))
                let href = element.attributes["href"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !href.isEmpty, !href.lowercased().hasPrefix("javascript:") else { return text }
                return "[" + (text.isEmpty ? href : text) + "](" + destination(href) + ")"
            case "img":
                let alt = singleLine(element.attributes["alt"] ?? "")
                let src = element.attributes["src"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return src.isEmpty ? alt : "![" + alt + "](" + destination(src) + ")"
            case "input":
                guard element.attributes["type"]?.lowercased() == "checkbox" else { return "" }
                return element.attributes["checked"] != nil ? "[x] " : "[ ] "
            default:
                return inline(element.children)
            }
        }

        /// `**text**` with surrounding spaces moved outside the markers.
        static func wrap(_ content: String, _ marker: String) -> String {
            let collapsed = collapse(content)
            let core = collapsed.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty else { return collapsed }
            let lead = collapsed.hasPrefix(" ") ? " " : ""
            let trail = collapsed.hasSuffix(" ") ? " " : ""
            return lead + marker + core + marker + trail
        }

        static func codeSpan(_ content: String) -> String {
            guard !content.isEmpty else { return "" }
            let fence = String(repeating: "`", count: longestRun(of: "`", in: content) + 1)
            let pad = content.hasPrefix("`") || content.hasSuffix("`") ? " " : ""
            return fence + pad + content + pad + fence
        }

        /// A link destination, in angle brackets when it has spaces or unbalanced parentheses.
        static func destination(_ url: String) -> String {
            var depth = 0
            var balanced = true
            for character in url {
                if character == "(" { depth += 1 }
                if character == ")" {
                    depth -= 1
                    if depth < 0 { balanced = false }
                }
            }
            if url.contains(where: \.isWhitespace) || !balanced || depth != 0 {
                return "<" + url.replacingOccurrences(of: ">", with: "%3E") + ">"
            }
            return url
        }

        // MARK: Blocks

        static func list(_ element: Node, ordered: Bool) -> String {
            var number = Int(element.attributes["start"] ?? "") ?? 1
            var items: [String] = []
            for child in element.children {
                guard case .element(let item) = child else { continue }
                if item.name == "ul" || item.name == "ol" {
                    // A list directly inside a list belongs to the item before it.
                    let nested = list(item, ordered: item.name == "ol")
                    if !nested.isEmpty, !items.isEmpty {
                        items[items.count - 1] += "\n" + indent(nested, by: 2)
                    }
                    continue
                }
                var flow = Flow()
                if item.name == "li" { walk(item, into: &flow) } else { walkElement(item, into: &flow) }
                flow.flush()
                let body = flow.blocks.joined(separator: "\n")
                guard !body.isEmpty else { continue }
                let marker = ordered ? "\(number). " : "- "
                number += 1
                let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
                let rest = lines.dropFirst().map { $0.isEmpty ? "" : String(repeating: " ", count: marker.count) + $0 }
                items.append(([marker + lines[0]] + rest).joined(separator: "\n"))
            }
            return items.joined(separator: "\n")
        }

        static func indent(_ text: String, by count: Int) -> String {
            let pad = String(repeating: " ", count: count)
            return text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? "" : pad + $0 }.joined(separator: "\n")
        }

        static func codeBlock(_ element: Node) -> String {
            var code = textContent(element, keepBreaks: true)
            if code.first?.isNewline == true { code.removeFirst() }
            while code.last?.isNewline == true { code.removeLast() }
            var language = ""
            for case .element(let child) in element.children where child.name == "code" {
                for name in (child.attributes["class"] ?? "").split(separator: " ") {
                    for prefix in ["language-", "lang-"] where name.hasPrefix(prefix) {
                        language = String(name.dropFirst(prefix.count))
                    }
                }
            }
            let fence = String(repeating: "`", count: max(3, longestRun(of: "`", in: code) + 1))
            return fence + language + "\n" + code + "\n" + fence
        }

        static func table(_ element: Node) -> String {
            var rows: [[String]] = []
            func collect(_ node: Node) {
                for case .element(let child) in node.children {
                    switch child.name {
                    case "tr":
                        var cells: [String] = []
                        for case .element(let cell) in child.children where cell.name == "td" || cell.name == "th" {
                            cells.append(
                                singleLine(inline(cell.children)).replacingOccurrences(of: "|", with: "\\|"))
                        }
                        if !cells.isEmpty { rows.append(cells) }
                    case "thead", "tbody", "tfoot":
                        collect(child)
                    default:
                        break
                    }
                }
            }
            collect(element)
            guard let columns = rows.map(\.count).max() else { return "" }
            func line(_ cells: [String]) -> String {
                let padded = cells + Array(repeating: "", count: columns - cells.count)
                return "| " + padded.joined(separator: " | ") + " |"
            }
            let delimiter = "| " + Array(repeating: "---", count: columns).joined(separator: " | ") + " |"
            return ([line(rows[0]), delimiter] + rows.dropFirst().map(line)).joined(separator: "\n")
        }

        // MARK: Text

        /// The text of a subtree as written: whitespace kept, `<br>` as a newline
        /// when `keepBreaks`, ignored elements left out.
        static func textContent(_ node: Node, keepBreaks: Bool = false) -> String {
            var result = ""
            for child in node.children {
                switch child {
                case .text(let text):
                    result += text
                case .element(let element):
                    if ignored.contains(element.name) { continue }
                    if element.name == "br" { result += keepBreaks ? "\n" : " " }
                    result += textContent(element, keepBreaks: keepBreaks)
                }
            }
            return result
        }

        /// Whitespace runs (no-break spaces included) become one space; held line breaks stay.
        static func collapse(_ text: String) -> String {
            var result = String.UnicodeScalarView()
            var lastWasSpace = false
            for scalar in text.unicodeScalars {
                if scalar == " " || scalar == "\n" || scalar == "\t" || scalar == "\r" || scalar == "\u{0C}"
                    || scalar == "\u{A0}"
                {
                    if !lastWasSpace { result.append(" ") }
                    lastWasSpace = true
                } else {
                    result.append(scalar)
                    lastWasSpace = false
                }
            }
            return String(result)
        }

        static func singleLine(_ text: String) -> String {
            collapse(text.replacingOccurrences(of: "\u{2028}", with: " ")).trimmingCharacters(in: .whitespaces)
        }

        static func longestRun(of character: Character, in text: String) -> Int {
            var longest = 0
            var current = 0
            for c in text {
                current = c == character ? current + 1 : 0
                longest = max(longest, current)
            }
            return longest
        }
    }

    // MARK: Entities

    enum Entities {
        static let named: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "copy": "\u{A9}",
            "reg": "\u{AE}", "trade": "\u{2122}", "hellip": "\u{2026}", "mdash": "\u{2014}", "ndash": "\u{2013}",
            "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}", "rdquo": "\u{201D}", "bull": "\u{2022}",
            "middot": "\u{B7}", "euro": "\u{20AC}", "pound": "\u{A3}", "yen": "\u{A5}", "cent": "\u{A2}",
            "deg": "\u{B0}", "times": "\u{D7}", "divide": "\u{F7}", "laquo": "\u{AB}", "raquo": "\u{BB}",
            "sect": "\u{A7}", "para": "\u{B6}", "plusmn": "\u{B1}", "frac12": "\u{BD}", "frac14": "\u{BC}",
            "frac34": "\u{BE}", "shy": "", "zwj": "\u{200D}", "zwnj": "\u{200C}", "thinsp": "\u{2009}",
            "ensp": "\u{2002}", "emsp": "\u{2003}", "larr": "\u{2190}", "rarr": "\u{2192}", "uarr": "\u{2191}",
            "darr": "\u{2193}", "check": "\u{2713}", "iexcl": "\u{A1}", "iquest": "\u{BF}",
        ].merging(latin1Letters) { first, _ in first }

        /// The Latin-1 entity names for U+00C0 to U+00FF, in order.
        static let latin1Letters: [String: String] = {
            let names = """
                Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml \
                ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig \
                agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml \
                eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
                """.split(separator: " ")
            var table: [String: String] = [:]
            for (offset, name) in names.enumerated() {
                table[String(name)] = String(Unicode.Scalar(UInt8(0xC0 + offset)))
            }
            return table
        }()

        /// Decodes named and numeric character references; anything else stays as written.
        static func decode(_ text: String) -> String {
            guard text.contains("&") else { return text }
            var result = ""
            var rest = Substring(text)
            while let amp = rest.firstIndex(of: "&") {
                result += rest[..<amp]
                rest = rest[amp...]
                let candidate = rest.dropFirst().prefix(32)
                if let semicolon = candidate.firstIndex(of: ";"), let value = reference(String(candidate[..<semicolon]))
                {
                    result += value
                    rest = rest[rest.index(after: semicolon)...]
                } else {
                    result += "&"
                    rest = rest.dropFirst()
                }
            }
            return result + rest
        }

        static func reference(_ name: String) -> String? {
            if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let value: UInt32?
                if digits.first == "x" || digits.first == "X" {
                    value = UInt32(digits.dropFirst(), radix: 16)
                } else {
                    value = UInt32(digits, radix: 10)
                }
                guard let value else { return nil }
                // NUL, surrogates and values past U+10FFFF become the replacement character.
                return value != 0 ? Unicode.Scalar(value).map { String($0) } ?? "\u{FFFD}" : "\u{FFFD}"
            }
            return named[name]
        }
    }
}

extension HTMLToMarkdown.Node {
    convenience init(name: String, attributes: [String: String], children: [HTMLToMarkdown.Child]) {
        self.init(name: name, attributes: attributes)
        self.children = children
    }
}
