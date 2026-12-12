/// The private copy and one-shot action for a learning or Teach Halo toast.
struct PersonalNotice {
    enum Kind: Equatable {
        case learned(term: String, alias: String?)
        case teachHaloConfirm(text: String)
        case teachHaloNeedsSelection
        case teachHaloNeedsCopy
        case teachHaloTooLong
        case teachHaloKnown(term: String)
        case teachHaloLocked
        case teachHaloFailed

        var message: String {
            switch self {
            case .learned(let term, let alias):
                if let alias {
                    "Halo will write \u{201C}\(term)\u{201D} for \u{201C}\(alias)\u{201D}."
                } else {
                    "Added \u{201C}\(term)\u{201D} to your dictionary."
                }
            case .teachHaloConfirm(let text):
                "Add \u{201C}\(text)\u{201D} to your dictionary?"
            case .teachHaloNeedsSelection:
                "Select a word, then use Teach Halo."
            case .teachHaloNeedsCopy:
                "Copy the word, then use Teach Halo."
            case .teachHaloTooLong:
                "Teach Halo works on a word or a name, up to three words."
            case .teachHaloKnown(let term):
                "\u{201C}\(term)\u{201D} is already in your dictionary."
            case .teachHaloLocked:
                "Halo's library is locked, so it can't add words right now."
            case .teachHaloFailed:
                "Couldn't add that word to your dictionary."
            }
        }

        var actionTitle: String? {
            switch self {
            case .learned: "Undo"
            case .teachHaloConfirm: "Add"
            default: nil
            }
        }

        var actionHint: String? {
            switch self {
            case .learned: "Undoes this change to your dictionary"
            case .teachHaloConfirm: "Adds it to your dictionary"
            default: nil
            }
        }
    }

    let notice: Kind
    let action: (@MainActor () -> Void)?

    init(_ notice: Kind, action: (@MainActor () -> Void)? = nil) {
        self.notice = notice
        self.action = action
    }
}
