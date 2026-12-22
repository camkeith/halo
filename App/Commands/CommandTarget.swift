import AppKit
import HaloCore
import HaloUI

/// What a voice command works on: a note in Halo (slice 1), the text selected in another app (slice 2), or the place of
/// a draft there (slice 3). It holds the source and lives only as long as the panel.
@MainActor enum CommandTarget {
    case note(NoteCommandTarget)
    case app(AppCommandTarget)

    var kind: CommandJob.Kind {
        switch self {
        case .note(let note): note.kind
        case .app(let app): app.kind
        }
    }

    var source: String {
        switch self {
        case .note(let note): note.source
        case .app(let app): app.source
        }
    }

    /// The parts of the source that came from outside, as UTF-16 offsets into it (D8).
    var outside: [Range<Int>] {
        switch self {
        case .note(let note): note.outside
        case .app(let app): app.outside
        }
    }

    /// What the checks call the source.
    var sourceName: CommandPanelState.Source {
        switch self {
        case .note: .note
        case .app(let app): app.kind == .change ? .text : .command
        }
    }

    /// The text on the screen, in AppKit coordinates; the panel opens beside it.
    var anchor: CGRect {
        switch self {
        case .note(let note): note.anchor
        case .app(let app): app.anchor
        }
    }

    var note: NoteCommandTarget? {
        if case .note(let note) = self { note } else { nil }
    }

    var app: AppCommandTarget? {
        if case .app(let app) = self { app } else { nil }
    }

    /// The same note or the same read of another app's selection.
    func isSame(as other: CommandTarget?) -> Bool {
        switch (self, other) {
        case (.note(let one), .note(let two)?): one === two
        case (.app(let one), .app(let two)?): one === two
        default: false
        }
    }
}
