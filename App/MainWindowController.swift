import AppKit
import HaloUI
import Observation
import SwiftUI

/// The main window: SwiftUI content in an AppKit-owned window (design.md D4). With a Dictations model the
/// Dictations section shows its list and detail as the window's content and detail columns
/// (add-dictation-history D10); `navigation` owns the section so other surfaces can open the window on Dictations.
final class MainWindowController {
    let navigation: MainWindowNavigation
    let window: NSWindow
    private let live: LibraryLive
    private let dictations: DictationsModel?
    private var closeObserver: (any NSObjectProtocol)?

    init(navigation: MainWindowNavigation = MainWindowNavigation(), dictations: DictationsModel? = nil) {
        let live = LibraryLive()
        self.live = live
        self.navigation = navigation
        self.dictations = dictations
        let window = Self.makeHosting(
            MainWindowHost(live: live, navigation: navigation, dictations: dictations.map(Self.columns)))
        // After the content and size are set, so a saved frame replaces the centered default one.
        window.center()
        window.setFrameAutosaveName("HaloMainWindow")
        self.window = window
        guard let dictations else { return }
        // Retry's "Undo Retry" goes on the window's own undo stack (D9).
        dictations.undoManager = window.undoManager
        // Playback stops when the window closes (D8).
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak dictations] _ in
            MainActor.assumeIsolated { dictations?.stopPlayback() }
        }
    }

    isolated deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }

    /// The main window without a saved frame and with an empty library snapshot. The snapshot tool and tests use
    /// it directly, so they never open the real library (fix-main-window-chrome D4).
    static func makeWindow() -> NSWindow {
        makeHosting(MainWindowView())
    }

    /// The main window on `section`, with fixed Dictations columns when given, for snapshot entries.
    static func makeWindow(section: LibrarySection, dictations: DictationsColumns? = nil) -> NSWindow {
        makeWindow(navigation: MainWindowNavigation(section: section), dictations: dictations)
    }

    /// The main window on Home with a fixed library snapshot, for the Home snapshot entry.
    static func makeWindow(snapshot: LibrarySnapshot) -> NSWindow {
        let live = LibraryLive()
        live.snapshot = snapshot
        return makeHosting(MainWindowHost(live: live, navigation: MainWindowNavigation(), dictations: nil))
    }

    /// The main window on `navigation`, so a test can switch sections in an open window.
    static func makeWindow(navigation: MainWindowNavigation, dictations: DictationsColumns?) -> NSWindow {
        makeHosting(MainWindowHost(live: LibraryLive(), navigation: navigation, dictations: dictations))
    }

    /// The live Dictations columns: the list and the selected detail, both drawn from the model's state.
    static func columns(_ model: DictationsModel) -> DictationsColumns {
        DictationsColumns {
            DictationsContentColumn(model: model)
        } detail: {
            DictationsDetailColumn(model: model)
        } whole: {
            let state = model.state
            return state.emptyKind.fillsSection
                ? AnyView(DictationsEmptyStateView(kind: state.emptyKind, actions: model.actions)) : nil
        }
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    /// Replaces the list the open window shows. An empty snapshot is the state before a store has answered.
    func apply(_ snapshot: LibrarySnapshot) {
        live.snapshot = snapshot
    }

    private static func makeHosting<Content: View>(_ root: Content) -> NSWindow {
        let hosting = NSHostingController(rootView: root)
        // Bridges the navigation title and toolbar, including the sidebar toggle, to the window.
        hosting.sceneBridgingOptions = .all
        // The window must exist before the hosting controller is assigned; NSWindow(contentViewController:)
        // leaves the title "Untitled" and the window without a toolbar.
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        // A window created in code is released on close by default, which would break reopening it.
        window.isReleasedWhenClosed = false
        // NavigationSplitView does not pass the detail's ideal width on to the window, so the first-launch
        // size comes from tokens (design.md R17). Set after the content, which resizes the window to SwiftUI's
        // ideal size. The minimum size comes from MainWindowView's minimum frame: the hosting controller
        // overwrites contentMinSize with SwiftUI's minimum after layout.
        window.setContentSize(
            NSSize(width: HaloTokens.Layout.mainWindowWidthIdeal, height: HaloTokens.Layout.mainWindowHeightIdeal)
        )
        return window
    }
}

/// The live window's library snapshot. It starts empty. The app replaces it when a store is open.
@Observable private final class LibraryLive {
    var snapshot = LibrarySnapshot.empty
}

private struct MainWindowHost: View {
    var live: LibraryLive
    @Bindable var navigation: MainWindowNavigation
    var dictations: DictationsColumns?

    var body: some View {
        MainWindowView(
            snapshot: live.snapshot, section: $navigation.section, dictations: dictations,
            openDictation: { [navigation] id in navigation.showDictations(selecting: id) },
            openMeeting: { [navigation] id in navigation.openMeeting(id) })
    }
}

/// The Dictations content column over the live model.
private struct DictationsContentColumn: View {
    let model: DictationsModel

    var body: some View {
        DictationListView(state: model.state, actions: model.actions)
    }
}

/// The selected dictation, or the column's ground when nothing is selected.
private struct DictationsDetailColumn: View {
    let model: DictationsModel

    var body: some View {
        if let detail = model.state.detail {
            DictationDetailView(state: detail, actions: model.actions)
                .ignoresSafeArea()
        } else {
            DictationNoSelectionView()
        }
    }
}
