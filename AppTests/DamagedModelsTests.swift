import Foundation
import HaloCore
import HaloModels
import HaloUI
import Testing

@testable import Halo

/// A damaged model is offered for repair and never downloaded on its own (add-model-self-test D17, magic audit T25).
@Suite @MainActor struct DamagedModelsTests {
    private static let ultra = ModelRegistry.parakeetUltra.id
    private static let cleanup = ModelRegistry.s1MiniQ4KM.id
    private static let damaged = ModelReadiness.failed(.integrity(.checksumMismatch(path: "model.bin")))

    @MainActor private final class RecordingInstaller: ModelInstalling {
        var readiness: [ModelSpec.ID: ModelReadiness] = [:]
        private(set) var started: [ModelSpec.ID] = []

        func install(_ id: ModelSpec.ID) -> Task<Void, Never>? {
            started.append(id)
            return nil
        }

        func remove(_ id: ModelSpec.ID) async {}
    }

    @Test("the launch resume never downloads a damaged model") func launchResumeLeavesDamagedModelsOut() async throws {
        let suite = "halo-damaged-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let installer = RecordingInstaller()
        installer.readiness = [Self.ultra: Self.damaged, Self.cleanup: .missing]
        let installs = OnboardingInstalls(
            installer: installer, egress: ModelEgressSettings(defaults: defaults).policy)
        installs.start([Self.ultra, Self.cleanup])
        #expect(await eventually { installer.started == [Self.cleanup] })
        #expect(!installer.started.contains(Self.ultra))
    }

    @Test("only an explicit action downloads a damaged model again") func explicitRetryStillInstalls() async throws {
        let suite = "halo-damaged-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let installer = RecordingInstaller()
        installer.readiness = [Self.ultra: Self.damaged]
        let installs = OnboardingInstalls(
            installer: installer, egress: ModelEgressSettings(defaults: defaults).policy)
        installs.start([Self.ultra])
        await Task.yield()
        #expect(installer.started.isEmpty)
        #expect(installs.retry(Self.ultra))
        #expect(installer.started == [Self.ultra])
    }

    @Test("only integrity failures count as damaged") func onlyIntegrityFailuresAreDamaged() {
        let readiness: [ModelSpec.ID: ModelReadiness] = [
            Self.ultra: Self.damaged,
            Self.cleanup: .failed(.download(description: "timed out")),
            ModelRegistry.parakeetV2.id: .failed(.offline),
        ]
        #expect(DamagedModels.ids(readiness: readiness) == [Self.ultra])
        #expect(DamagedModels.ids(readiness: [:]).isEmpty)
        #expect(DamagedModels.toast(for: [], offline: false) == nil)
    }

    @Test("the repair toast names the model, the download size and the host") func repairToastCopy() throws {
        var repairs = 0
        let toast = try #require(
            DamagedModels.toast(for: [Self.ultra], offline: false) {
                repairs += 1
                return true
            })
        let size = ModelDownloadCopy.size(ModelRegistry.parakeetUltra.totalBytes)
        #expect(toast.title == "Parakeet Ultra is damaged.")
        #expect(toast.detail == "Repair: \(size) from huggingface.co")
        #expect(toast.primary?.title == "Repair")
        #expect(toast.secondary?.title == "Not Now")
        #expect(toast.role == .error)
        #expect(toast.tier == .p2)
        // Not Now closes the toast and repairs nothing.
        #expect(toast.secondary?.perform() == true)
        #expect(repairs == 0)
        #expect(toast.primary?.perform() == true)
        #expect(repairs == 1)
    }

    @Test("two damaged models share one toast and one total") func twoModelsShareOneToast() throws {
        let toast = try #require(DamagedModels.toast(for: [Self.ultra, Self.cleanup], offline: false))
        let total = ModelRegistry.parakeetUltra.totalBytes + ModelRegistry.s1MiniQ4KM.totalBytes
        #expect(toast.title == "2 models are damaged.")
        #expect(toast.detail == "Repair: \(ModelDownloadCopy.size(total)) from huggingface.co")
    }

    @Test("Offline offers no Repair") func offlineOffersNoRepair() throws {
        let toast = try #require(DamagedModels.toast(for: [Self.ultra], offline: true))
        #expect(toast.title == "Parakeet Ultra is damaged.")
        #expect(toast.detail == "Turn off Offline to repair it.")
        #expect(toast.primary == nil)
        #expect(toast.secondary == nil)
    }

    /// The repair toast speaks for a model damaged at launch, so the download notice M5 ("Halo discarded it.") does
    /// not also show. A model that fails its check after a download still gets M5.
    @Test("the download failure notice stays quiet about launch damage") func launchDamageIsQuiet() {
        let readiness: [ModelSpec.ID: ModelReadiness] = [
            Self.ultra: Self.damaged, Self.cleanup: .failed(.download(description: "timed out")),
        ]
        let ultraKey = NoticeCatalog.modelKey(Self.ultra)
        #expect(DamagedModels.quietNoticeKeys(readiness: readiness, atLaunch: nil) == [ultraKey])
        #expect(DamagedModels.quietNoticeKeys(readiness: readiness, atLaunch: [Self.ultra]) == [ultraKey])
        #expect(DamagedModels.quietNoticeKeys(readiness: readiness, atLaunch: []).isEmpty)
    }
}
