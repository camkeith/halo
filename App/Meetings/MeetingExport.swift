import AppKit
import CoreText
import Foundation
import HaloCore
import HaloUI
import UniformTypeIdentifiers

/// A finished meeting as a file the person keeps: the summary, then the transcript. Both formats are built from what
/// the page shows, so a line with no available citation says so there too.
enum MeetingExport {
    enum Format { case markdown, pdf }

    private enum Block {
        case title(String)
        case meta(String)
        case heading(String)
        case text(String, anchors: [MeetingSummaryAnchor], bullet: Bool, done: Bool?)
        case turn(id: String, time: String, speaker: String?, text: String)
        case gap(time: String, text: String)
        /// "Marked 12:04", which names its own time.
        case mark(String)
    }

    private static func blocks(_ meeting: MeetingViewState, _ summary: MeetingSummaryViewState.Content?) -> [Block] {
        var blocks: [Block] = [.title(meeting.title), .meta(meeting.meta)]
        func add(_ heading: String, _ lines: [MeetingSummaryLineState], bullet: Bool = true) {
            guard !lines.isEmpty else { return }
            blocks.append(.heading(heading))
            blocks += lines.map { .text($0.text, anchors: $0.anchors, bullet: bullet, done: nil) }
        }
        if let summary {
            add("Summary", summary.overview, bullet: false)
            add("Decisions", summary.decisions)
            if !summary.actions.isEmpty {
                blocks.append(.heading("Action items"))
                blocks += summary.actions.map { action in
                    // The owner is a person's name, isolated like a speaker's so it keeps its own direction.
                    let details = [
                        action.owner.map(MeetingSpeakerNames.isolated), action.dueLabel().map { "due \($0)" },
                    ].compactMap { $0 }
                    let suffix = details.isEmpty ? "" : " (\(details.joined(separator: ", ")))"
                    return .text(
                        action.line.text + suffix, anchors: action.line.anchors, bullet: true,
                        done: action.status == .done)
                }
            }
            for topic in summary.topics { add(topic.heading, topic.lines) }
            if summary.isEmpty { blocks.append(.meta(MeetingSummaryViewState.nothing)) }
            blocks.append(.meta(summary.hallmark))
        }
        blocks.append(.heading("Transcript"))
        blocks += meeting.items.map { item in
            switch item {
            case .row(let row):
                .turn(id: row.id, time: row.time, speaker: row.showsSpeaker ? row.speakerName : nil, text: row.text)
            case .gap(let gap): .gap(time: gap.time, text: gap.text)
            case .mark(let mark): .mark(mark.text)
            }
        }
        return blocks
    }

    // MARK: Markdown

    /// Every transcript line ends in a block ID, and each citation links to it, so the links still work when the file
    /// is opened in a vault.
    static func markdown(_ meeting: MeetingViewState, summary: MeetingSummaryViewState.Content?) -> String {
        var output = ""
        var listing = false
        for block in blocks(meeting, summary) {
            var isList = false
            switch block {
            case .title(let text): output += "# \(escaped(text))\n"
            case .meta(let text): output += "\n\(escaped(text))\n"
            case .heading(let text): output += "\n## \(escaped(text))\n"
            case .text(let text, let anchors, let bullet, let done):
                isList = bullet
                let links = anchors.map { anchor in
                    anchor.segmentIDs.first.map { "[\(anchor.time)](#^\(blockID($0)))" } ?? "\(anchor.time) (changed)"
                }
                let mark = done.map { $0 ? "- [x] " : "- [ ] " } ?? (bullet ? "- " : "")
                output += "\(isList && listing ? "" : "\n")\(mark)\(([escaped(text)] + links).joined(separator: " "))\n"
            case .turn(let id, let time, let speaker, let text):
                // Isolated, so a right-to-left name does not set the direction of the line in a viewer that reads it
                // from the first strong letter.
                let name = speaker.map { "**\(MeetingSpeakerNames.isolated(escaped($0)))** " } ?? ""
                output += "\n\(name)\(time) \(escaped(text)) ^\(blockID(id))\n"
            case .gap(let time, let text): output += "\n\(time) *\(escaped(text))*\n"
            case .mark(let text): output += "\n*\(escaped(text))*\n"
            }
            listing = isList
        }
        return output
    }

    /// Letters, digits and hyphens, which is all a block ID may hold.
    private static func blockID(_ id: String) -> String {
        "t-" + id.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Spoken words are text, never formatting, links or HTML.
    static func escaped(_ text: String) -> String {
        var output = ""
        for character in text {
            switch character {
            case "\\", "`", "*", "_", "[", "]", "<", "#", "|", "^": output += "\\\(character)"
            case "\n", "\r", "\r\n": output += " "
            default: output.append(character)
            }
        }
        return output
    }

    // MARK: PDF

    /// US Letter or A4 pages with real text, so the file can be searched and copied from.
    static func pdf(
        _ meeting: MeetingViewState, summary: MeetingSummaryViewState.Content?, locale: Locale = .current
    ) -> Data? {
        var page =
            locale.measurementSystem == .us
            ? CGRect(x: 0, y: 0, width: 612, height: 792) : CGRect(x: 0, y: 0, width: 595, height: 842)
        let data = NSMutableData()
        let info = [kCGPDFContextTitle: meeting.title, kCGPDFContextCreator: "Halo"] as CFDictionary
        guard let consumer = CGDataConsumer(data: data),
            let context = CGContext(consumer: consumer, mediaBox: &page, info)
        else { return nil }
        let text = pdfText(meeting, summary: summary)
        let frames = CTFramesetterCreateWithAttributedString(text)
        let body = page.insetBy(dx: 64, dy: 64)
        var start = 0
        while start < text.length {
            context.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(
                frames, CFRange(location: start, length: 0), CGPath(rect: body, transform: nil), nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
            let visible = CTFrameGetVisibleStringRange(frame).length
            guard visible > 0 else { return nil }
            start += visible
        }
        context.closePDF()
        return data as Data
    }

    /// The PDF's text. Paper is light whatever the Mac's appearance is.
    static func pdfText(_ meeting: MeetingViewState, summary: MeetingSummaryViewState.Content?) -> NSAttributedString {
        var text = NSAttributedString()
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { text = attributed(blocks(meeting, summary)) }
        return text
    }

    private static func attributed(_ blocks: [Block]) -> NSAttributedString {
        let output = NSMutableAttributedString()
        func append(_ text: String, _ font: NSFont, _ color: ColorToken, before: CGFloat = 0, indent: CGFloat = 0) {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = before
            style.lineSpacing = 3
            style.headIndent = indent
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            output.append(
                NSAttributedString(
                    string: text,
                    attributes: [
                        .font: font, .paragraphStyle: style,
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.nsColor.cgColor,
                    ]))
        }
        let body = NSFont.systemFont(ofSize: 11)
        let serif = body.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 12) } ?? body
        let mono = HaloFonts.nsFont(HaloTokens.Typography.monoMeta, size: 9)
        for block in blocks {
            switch block {
            case .title(let text): append(text + "\n", .systemFont(ofSize: 22, weight: .semibold), HaloTokens.Color.ink)
            case .meta(let text): append(text + "\n", mono, HaloTokens.Color.ink2, before: 6)
            case .heading(let text):
                append(text + "\n", .systemFont(ofSize: 15, weight: .semibold), HaloTokens.Color.ink, before: 18)
            case .text(let text, let anchors, let bullet, let done):
                let mark = done.map { $0 ? "\u{2611}\t" : "\u{2610}\t" } ?? (bullet ? "\u{2022}\t" : "")
                let indent: CGFloat = bullet ? 16 : 0
                append(mark + text, serif, HaloTokens.Color.ink, before: 6, indent: indent)
                for anchor in anchors {
                    append(
                        "  " + anchor.time + (anchor.isAvailable ? "" : " (changed)"), mono,
                        anchor.isAvailable ? HaloTokens.Color.goldInk : HaloTokens.Color.ink2, before: 6, indent: indent
                    )
                }
                append("\n", serif, HaloTokens.Color.ink, before: 6, indent: indent)
            case .turn(_, let time, let speaker, let text):
                append(time + "\t", mono, HaloTokens.Color.ink2, before: speaker == nil ? 4 : 10, indent: 56)
                if let speaker {
                    // Isolated: the paragraph takes its direction from its first strong letter, which would otherwise
                    // be a Hebrew or Arabic name's, drawing an English line right to left.
                    append(
                        MeetingSpeakerNames.isolated(speaker) + "  ", .systemFont(ofSize: 11, weight: .semibold),
                        HaloTokens.Color.ink, before: 10, indent: 56)
                }
                append(text + "\n", body, HaloTokens.Color.ink, before: speaker == nil ? 4 : 10, indent: 56)
            case .gap(let time, let text):
                append("\(time)\t\(text)\n", mono, HaloTokens.Color.ink2, before: 6, indent: 56)
            case .mark(let text): append("\t\(text)\n", mono, HaloTokens.Color.ink2, before: 6, indent: 56)
            }
        }
        return output
    }

    // MARK: Saving

    /// Asks where to save. Halo does not track the file after this: a later redaction does not change it.
    @MainActor static func save(
        _ format: Format, meeting: MeetingViewState, summary: MeetingSummaryViewState.Content?, in window: NSWindow?
    ) async {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        let name = meeting.title.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: "-")
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [format == .pdf ? .pdf : UTType(filenameExtension: "md") ?? .plainText]
        panel.message = "The file leaves Halo's encrypted library. Redacting or deleting this meeting won't change it."
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
        do {
            let data =
                switch format {
                case .markdown: Data(markdown(meeting, summary: summary).utf8)
                case .pdf: pdf(meeting, summary: summary)
                }
            guard let data else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Halo couldn't save the file."
            alert.informativeText = error.localizedDescription
            await alert.beginSheetModal(for: window)
        }
    }
}
