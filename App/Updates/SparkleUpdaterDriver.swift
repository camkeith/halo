#if HALO_DISTRIBUTION && canImport(Sparkle)
    import Foundation
    import HaloCore
    import Sparkle

    /// The pinned Sparkle 2.10.1 adapter, linked only into the Distribution app (add-release-pipeline D1, D6). The
    /// standard controller is created stopped; `UpdateController` starts it after the first-contact answer and asks
    /// the shared gate before every request, so Offline refuses scheduled and chosen checks alike.
    @MainActor final class SparkleUpdaterDriver: NSObject, UpdaterDriver, SPUUpdaterDelegate {
        private weak var gate: UpdateController?
        private var controller: SPUStandardUpdaterController?

        init(gate: UpdateController) {
            self.gate = gate
            super.init()
            controller = SPUStandardUpdaterController(
                startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        }

        func start(automaticallyChecks: Bool) throws {
            guard let updater = controller?.updater else { return }
            // The production app accepts no runtime feed override (D6).
            _ = updater.clearFeedURLFromUserDefaults()
            updater.automaticallyChecksForUpdates = automaticallyChecks
            updater.automaticallyDownloadsUpdates = false
            updater.sendsSystemProfile = false
            try updater.start()
        }

        func setAutomaticallyChecks(_ automaticallyChecks: Bool) {
            controller?.updater.automaticallyChecksForUpdates = automaticallyChecks
        }

        func checkForUpdates() {
            controller?.checkForUpdates(nil)
        }

        // MARK: SPUUpdaterDelegate

        func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
            let kind: UpdateCheckKind = updateCheck == .updates ? .userInitiated : .scheduled
            guard gate?.mayPerform(kind) == true else {
                throw NSError(domain: "io.github.camkeith.halo.updates", code: 1)
            }
        }

        /// Remote release-note HTML would fetch silently; it stays off (D6).
        func updaterShouldDownloadReleaseNotes(_ updater: SPUUpdater) -> Bool { false }
    }
#endif
