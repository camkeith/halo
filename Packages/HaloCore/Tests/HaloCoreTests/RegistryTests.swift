import HaloCore
import Testing

@Suite struct RegistryTests {
    private static func matches(_ value: String, hexLength: Int) -> Bool {
        value.count == hexLength && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    @Test(arguments: ModelRegistry.all + ModelRegistry.meetings + ModelRegistry.languageModels)
    func entryIsFullyPinned(_ spec: ModelSpec) {
        #expect(Self.matches(spec.revision, hexLength: 40))
        #expect(!spec.license.isEmpty)
        #expect(!spec.attribution.isEmpty)
        #expect(Set(spec.files.map(\.path)).count == spec.files.count)
        for file in spec.files {
            #expect(Self.matches(file.sha256, hexLength: 64), "\(file.path)")
            #expect(file.size > 0, "\(file.path)")
            #expect(!file.path.isEmpty && !file.path.hasPrefix("/"), "\(file.path)")
            #expect(!file.path.split(separator: "/").contains(".."), "\(file.path)")
        }
    }

    @Test func idsAreUnique() {
        let every = ModelRegistry.all + ModelRegistry.meetings
        #expect(Set(every.map(\.id)).count == every.count)
    }

    /// Spec "Registry" (add-meeting-capture, meeting-transcription).
    @Test func meetingModelsArePinnedOutsideOnboarding() {
        #expect(
            ModelRegistry.meetings.map(\.id) == ["silero-vad-coreml", "localvqe-coreml", "speaker-diarization-coreml"])
        let pins = ModelRegistry.meetings.map { [$0.repo, $0.revision, $0.license] }
        #expect(
            pins == [
                ["FluidInference/silero-vad-coreml", "b419383c55c110e2c9271fa6ee0ea83d03c70d96", "MIT"],
                ["FluidInference/localvqe-coreml", "4205430781c240397073d6f7bf676fb4c732fc12", "Apache-2.0"],
                [
                    "FluidInference/speaker-diarization-coreml", "df2625ac79a7ac6b65ad868fee6d80f320da4232",
                    "CC-BY-4.0",
                ],
            ])
        #expect(ModelRegistry.meetings.map(\.totalBytes) == [1_063_425, 19_635_331, 21_599_417])
        #expect(ModelRegistry.meetings.map(\.files.count) == [5, 4, 21])
        for spec in ModelRegistry.meetings {
            #expect(!ModelRegistry.all.contains { $0.id == spec.id })
            #expect(!ModelRegistry.onboarding.contains { $0.id == spec.id })
        }
        #expect(ModelRegistry.sileroVad.attribution.contains("Silero Team"))
        #expect(ModelRegistry.localVqe.attribution.contains("LocalAI"))
        #expect(ModelRegistry.speakerSeparation.attribution.contains("modified by FluidInference"))
        #expect(ModelRegistry.speakerSeparation.attribution.contains("CC BY 4.0"))
        let psi = ModelRegistry.speakerSeparation.files.first { $0.path == "plda-parameters.json" }
        #expect(psi?.sha256 == "38ee28d4269c076cef254ee760bbd811f0738a92e0f01f9699ad372828c5de8f")
        let weights = ModelRegistry.localVqe.files.first { $0.path.hasSuffix("weights/weight.bin") }
        #expect(weights?.sha256 == "fc5f290cbfb497718d9d9568ee965c352bfe4663bab49b30a10e91f8fcfff826")
    }

    @Test func parakeetUltraTotals() {
        let ultra = ModelRegistry.parakeetUltra
        #expect(ultra.org == "FluidInference")
        #expect(ultra.name == "parakeet-ultra-coreml")
        #expect(ultra.files.count == 18)
        #expect(ultra.totalBytes == 632_162_964)
        let encoder = ultra.files.first { $0.path == "Encoder.mlmodelc/weights/weight.bin" }
        #expect(encoder?.sha256 == "315ba01f33cadbf601d43ac7f5c86208b7aa75fdaa34705c9869d5abe3521c9b")
    }

    @Test func s1MiniTotalsAndAttribution() {
        let s1 = ModelRegistry.s1MiniQ4KM
        #expect(s1.files.count == 3)
        #expect(s1.totalBytes == 484_219_808 + 12_033 + 507)
        let gguf = s1.files.first { $0.path == "s1-mini-q4_k_m.gguf" }
        #expect(gguf?.sha256 == "3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634")
        let paths = s1.files.map(\.path)
        #expect(paths.contains("LICENSE"))
        #expect(paths.contains("NOTICE"))
        #expect(s1.attribution.contains("S1-mini"))
        #expect(s1.attribution.contains("Superwhisper"))
        #expect(s1.attribution.contains("always identified by that name"))
    }

    @Test func parakeetV2TotalsAndPins() {
        let v2 = ModelRegistry.parakeetV2
        #expect(v2.files.count == 21)
        #expect(v2.totalBytes == 464_413_247)
        #expect(
            [v2.repo, v2.revision, v2.license] == [
                "FluidInference/parakeet-tdt-0.6b-v2-coreml", "ee09c569f73759e6d44c9bd16766f477b2b36d39", "CC-BY-4.0",
            ])
        #expect(v2.attribution.contains("nvidia/parakeet-tdt-0.6b-v2"))
        let encoder = v2.files.first { $0.path == "Encoder.mlmodelc/weights/weight.bin" }
        #expect(encoder?.sha256 == "4adc7ad44f9d05e1bffeb2b06d3bb02861a5c7602dff63a6b494aed3bf8a6c3e")
    }

    @Test func onboardingSetOrder() {
        #expect(ModelRegistry.onboarding.map(\.id) == ["parakeet-ultra-coreml", "s1-mini-q4km"])
        #expect(
            ModelRegistry.all.map(\.id) == [
                "parakeet-ultra-coreml", "s1-mini-q4km", "parakeet-tdt-v2-coreml", "parakeet-ctc-110m-coreml",
                "qwen3-embedding-0.6b-4bit-dwq",
            ])
        let pins = ModelRegistry.onboarding.map { [$0.repo, $0.revision, $0.license] }
        #expect(
            pins == [
                ["FluidInference/parakeet-ultra-coreml", "95eaa59a39d4394f047a4dc5cce480388a60d1b6", "CC-BY-4.0"],
                [
                    "superwhisper/s1-mini-GGUF", "34add00a48a2e5d24e5a4ee5405a99620a3a240c",
                    "Apache-2.0 with an additional naming term",
                ],
            ])
        #expect(ModelRegistry.onboarding.map(\.totalBytes) == [632_162_964, 484_232_348])
    }

    @Test func parakeetCtc110mTotalsAndPins() {
        let ctc = ModelRegistry.parakeetCtc110m
        #expect(ctc.files.count == 12)
        #expect(ctc.totalBytes == 102_802_455)
        #expect(
            [ctc.id, ctc.repo, ctc.revision, ctc.license] == [
                "parakeet-ctc-110m-coreml", "FluidInference/parakeet-ctc-110m-coreml",
                "accdafd8cf8a2ff1cabe3c11e54416b405d409aa", "CC-BY-4.0",
            ])
        #expect(!ctc.files.contains { $0.path.hasPrefix("CtcHead") })
        let encoder = ctc.files.first { $0.path == "AudioEncoder.mlmodelc/weights/weight.bin" }
        #expect(encoder?.size == 100_778_304)
        #expect(encoder?.sha256 == "af0734b4a5d7465ad9e8bb170f0c53c5e6b91ebb75a9bdf88d3f59ae4ad6aebd")
        #expect(
            ctc.attribution
                == "Parakeet CTC 110M by NVIDIA (nvidia/parakeet-tdt_ctc-110m), Core ML conversion by FluidInference. CC BY 4.0."
        )
    }

    @Test func boostingModelIsPersonalizationOnly() {
        #expect(ModelRegistry.personalization.map(\.id) == [ModelRegistry.parakeetCtc110m.id])
        #expect(ModelRegistry.all.contains { $0.id == ModelRegistry.parakeetCtc110m.id })
        #expect(!ModelRegistry.onboarding.contains { $0.id == ModelRegistry.parakeetCtc110m.id })
        let downloadable = ModelRegistry.all.map(\.id)
        for gigabytes: UInt64 in [8, 16, 32, 64] {
            let selection = HardwareModelTiers.defaultSelection(
                memoryBytes: gigabytes << 30, downloadableIDs: downloadable)
            #expect(!selection.contains(ModelRegistry.parakeetCtc110m.id), "\(gigabytes) GB")
        }
    }

    @Test func languageModelTotalsAndPins() {
        let models = ModelRegistry.languageModels
        #expect(models.map(\.files.count) == [6, 7, 10, 13, 13])
        #expect(
            models.map(\.totalBytes) == [
                3_054_404_243, 5_970_346_233, 20_422_442_065, 28_842_837_473, 31_275_327_258,
            ])
        #expect(
            models.map(\.id) == [
                HardwareModelTiers.qwen4B, HardwareModelTiers.qwen9B, HardwareModelTiers.qwen35B,
                HardwareModelTiers.qwen4Compact, HardwareModelTiers.qwen4,
            ])
        #expect(models.map(\.id) == models.map(\.repo))
        #expect(
            models.map(\.revision) == [
                "32f3e8ecf65426fc3306969496342d504bfa13f3", "8b2b98c00a6b4d291155e4890773ca8f769aee53",
                "38740b847e4cb78f352aba30aa41c76e08e6eb46", "1340543274dcdf88e1f43613c3b801619e3585b1",
                "a273992c21ffb7ce7fdfd67c360a6497d5bb364f",
            ])
        for spec in models {
            #expect(Self.matches(spec.revision, hexLength: 40))
            #expect(spec.license == "Apache-2.0")
            #expect(spec.attribution.contains("Qwen team, Alibaba Cloud"))
            #expect(spec.attribution.contains(spec.org))
        }
        let weights = ModelRegistry.qwen36_35BA3B.files.first { $0.path == "model-00004-of-00004.safetensors" }
        #expect(weights?.sha256 == "a5d0cf03519c26f8b506df6b0ba60526e5c08c8cea22d0c21ce92950e58a5422")
    }

    @Test func languageModelsStayOutOfOnboardingAndAll() {
        #expect(ModelRegistry.onboarding.map(\.id) == ["parakeet-ultra-coreml", "s1-mini-q4km"])
        let allIDs = Set(ModelRegistry.all.map(\.id))
        #expect(ModelRegistry.languageModels.allSatisfy { !allIDs.contains($0.id) })
        let ids = (ModelRegistry.all + ModelRegistry.meetings + ModelRegistry.languageModels).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func orgAndNameSplitTheRepository() {
        let spec = ModelSpec(id: "x", repo: "org/name", revision: "", files: [], license: "", attribution: "")
        #expect(spec.org == "org")
        #expect(spec.name == "name")
    }
}
