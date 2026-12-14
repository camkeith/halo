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
        #expect(DamagedModels.notice(for: [], offline: false) == nil)
    }

    @Test("the repair notice names the model, the download size and the host") func repairNoticeCopy() throws {
        let notice = try #require(DamagedModels.notice(for: [Self.ultra], offline: false))
        let size = ModelDownloadCopy.size(ModelRegistry.parakeetUltra.totalBytes)
        #expect(notice.message == "Parakeet Ultra is damaged.")
        #expect(notice.detail == "Repair: \(size) from huggingface.co")
        #expect(notice.fullText == "Parakeet Ultra is damaged. Repair: \(size) from huggingface.co")
        #expect(notice.actionTitle == "Repair")
        #expect(notice.cancelTitle == "Not Now")
        #expect(notice.status == .problem)
        #expect(notice.width > FloatingBarFrame.noticeSize.width)
    }

    @Test("two damaged models share one notice and one total") func twoModelsShareOneNotice() throws {
        let notice = try #require(DamagedModels.notice(for: [Self.ultra, Self.cleanup], offline: false))
        let total = ModelRegistry.parakeetUltra.totalBytes + ModelRegistry.s1MiniQ4KM.totalBytes
        #expect(notice.message == "2 models are damaged.")
        #expect(notice.detail == "Repair: \(ModelDownloadCopy.size(total)) from huggingface.co")
    }

    @Test("Offline offers no Repair") func offlineOffersNoRepair() throws {
        let notice = try #require(DamagedModels.notice(for: [Self.ultra], offline: true))
        #expect(notice.message == "Parakeet Ultra is damaged. Turn off Offline to repair it.")
        #expect(notice.detail == nil)
        #expect(notice.actionTitle == nil)
        #expect(notice.cancelTitle == nil)
    }
}
