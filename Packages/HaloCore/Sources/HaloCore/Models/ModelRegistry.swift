/// Every model Halo can install, pinned to a commit with per-file sizes and SHA-256 digests.
///
/// Pins come from design.md of the change that adds a model (add-model-store, D4); never a branch name.
public enum ModelRegistry {
    /// Parakeet Ultra, Core ML: the files FluidAudio's `AsrModels.loadLocal(from:version: .ultra)` reads.
    public static let parakeetUltra = ModelSpec(
        id: "parakeet-ultra-coreml",
        repo: "FluidInference/parakeet-ultra-coreml",
        revision: "95eaa59a39d4394f047a4dc5cce480388a60d1b6",
        files: [
            ModelFile(
                path: "Decoder.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "fe92b6cfaa012abd5248c0bc877832f19807015abffc60d87b8ccc8ccb48b3b5"),
            ModelFile(
                path: "Decoder.mlmodelc/coremldata.bin", size: 560,
                sha256: "3b06e66768f0df7e21795f50e2b29300e33eeb1a2579dc42c695279c2d308497"),
            ModelFile(
                path: "Decoder.mlmodelc/model.mil", size: 13_110,
                sha256: "956f600207f88396017ca5c96cfa3acd5bfee60835a5b44b762e033a8fb28955"),
            ModelFile(
                path: "Decoder.mlmodelc/weights/weight.bin", size: 23_604_992,
                sha256: "02a0d219f281b9665bc10c8768649403b2eebbbf4b44c627041d948e0de11bb4"),
            ModelFile(
                path: "Encoder.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "d87101d824d6723cf95304da33755c3c60e762663b9ef2b0c4bd0aa166a09a0d"),
            ModelFile(
                path: "Encoder.mlmodelc/coremldata.bin", size: 514,
                sha256: "397a84a4062f563cbc5f56077c674f09a61d85be5090f61d2f1932afb92ac0fe"),
            ModelFile(
                path: "Encoder.mlmodelc/model.mil", size: 1_002_653,
                sha256: "f5d601568a4171d99a314c0fe3f6bc67715da2623732a3fb566e050ea83e5848"),
            ModelFile(
                path: "Encoder.mlmodelc/weights/weight.bin", size: 594_211_328,
                sha256: "315ba01f33cadbf601d43ac7f5c86208b7aa75fdaa34705c9869d5abe3521c9b"),
            ModelFile(
                path: "JointDecisionv3.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "68d38ca646aebafa7a9329e2efda50f5767c49e89fdb5f77f212072bb66f97c4"),
            ModelFile(
                path: "JointDecisionv3.mlmodelc/coremldata.bin", size: 592,
                sha256: "5e3af5a4ce686f6c237cadbd9284e10d333bc0e1546633cd0e430e6194044bc4"),
            ModelFile(
                path: "JointDecisionv3.mlmodelc/model.mil", size: 11_777,
                sha256: "791b3c3cf3eb2079c84623fc880f6bba008d1366e5f8b03e9a8ed8bd4d7194a0"),
            ModelFile(
                path: "JointDecisionv3.mlmodelc/weights/weight.bin", size: 12_642_764,
                sha256: "3f310b85b82341c53ec383025ab094a4e462ee1c592e1ad7c6bfe39cff66ca25"),
            ModelFile(
                path: "Preprocessor.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
            ModelFile(
                path: "Preprocessor.mlmodelc/coremldata.bin", size: 486,
                sha256: "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
            ModelFile(
                path: "Preprocessor.mlmodelc/metadata.json", size: 2_841,
                sha256: "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
            ModelFile(
                path: "Preprocessor.mlmodelc/model.mil", size: 28_181,
                sha256: "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
            ModelFile(
                path: "Preprocessor.mlmodelc/weights/weight.bin", size: 491_072,
                sha256: "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
            ModelFile(
                path: "parakeet_vocab.json", size: 151_122,
                sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
        ],
        license: "CC-BY-4.0",
        attribution:
            "Parakeet Ultra by Moondream (moondream/parakeet-ultra, a post-training of NVIDIA parakeet-tdt-0.6b-v3), Core ML conversion by FluidInference. CC BY 4.0."
    )

    /// s1-mini Q4_K_M, GGUF. `LICENSE` and `NOTICE` travel with the weights for the naming term.
    public static let s1MiniQ4KM = ModelSpec(
        id: "s1-mini-q4km",
        repo: "superwhisper/s1-mini-GGUF",
        revision: "34add00a48a2e5d24e5a4ee5405a99620a3a240c",
        files: [
            ModelFile(
                path: "s1-mini-q4_k_m.gguf", size: 484_219_808,
                sha256: "3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634"),
            ModelFile(
                path: "LICENSE", size: 12_033,
                sha256: "f715982df6ce767ae64864d74b95644e5d658aab54717dbceeb252eb3cbcb421"),
            ModelFile(
                path: "NOTICE", size: 507,
                sha256: "6eb1e98a0d0046dd1b71da19d3b64ebccc12622e7d62e5efcad10298b4d66292"),
        ],
        license: "Apache-2.0 with an additional naming term",
        attribution: "S1-mini by Superwhisper, a derivative of Qwen3-0.6B (Alibaba Cloud, Apache-2.0)"
    )

    /// The models onboarding installs, in order.
    public static let onboarding = [parakeetUltra, s1MiniQ4KM]

    /// Every registry model.
    public static let all = [parakeetUltra, s1MiniQ4KM]
}
