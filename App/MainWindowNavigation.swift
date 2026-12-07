import HaloUI
import Observation

/// Where the main window is (add-dictation-history D10, R6): the sidebar section, which the status item, the bar's
/// Open and snapshot entries set too, and the "show Dictations with this one selected" request. Showing Dictations
/// by any path, the sidebar included, calls `dictationsShown` (D4: the one rule that clears the recovered flag).
@MainActor @Observable final class MainWindowNavigation {
    var section: LibrarySection? {
        didSet {
            if section == .dictations { dictationsShown() }
        }
    }

    @ObservationIgnored var dictationsShown: @MainActor () -> Void = {}
    /// Selects a dictation in the Dictations section; the App points it at `DictationsModel.select(id:)`.
    @ObservationIgnored var selectDictation: @MainActor (String) -> Void = { _ in }
    /// Opens a meeting row's meeting; the App points it at the meeting windows (add-meeting-capture D16).
    @ObservationIgnored var openMeeting: @MainActor (String) -> Void = { _ in }

    init(section: LibrarySection = .home) {
        self.section = section
    }

    /// Shows Dictations, selecting `id` when given.
    func showDictations(selecting id: String?) {
        section = .dictations
        if let id { selectDictation(id) }
    }
}
