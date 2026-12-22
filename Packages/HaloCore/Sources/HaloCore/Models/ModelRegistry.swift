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
        attribution:
            "S1-mini by Superwhisper, a derivative of Qwen3-0.6B (Alibaba Cloud, Apache-2.0). "
            + "\"S1-mini\" by \"Superwhisper\" is always identified by that name."
    )

    /// Parakeet TDT 0.6B v2, Core ML: the English fallback, the files `AsrModels.loadLocal(from:version: .v2)`
    /// reads (add-speech-service D10). In `all`, not in `onboarding`.
    public static let parakeetV2 = ModelSpec(
        id: "parakeet-tdt-v2-coreml",
        repo: "FluidInference/parakeet-tdt-0.6b-v2-coreml",
        revision: "ee09c569f73759e6d44c9bd16766f477b2b36d39",
        files: [
            ModelFile(
                path: "Decoder.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "46de1a6fe2e49d19a2125bc91acf020df7f2aea84ba821532aade8427a440b05"),
            ModelFile(
                path: "Decoder.mlmodelc/coremldata.bin", size: 554,
                sha256: "d200ca07694a347f6d02a3886a062ae839831e094e443222f2e48a14945966a8"),
            ModelFile(
                path: "Decoder.mlmodelc/metadata.json", size: 3_427,
                sha256: "90a279b822496316458febc0ce761ab05954fadd9d66aa97bea077a35fc8f2b2"),
            ModelFile(
                path: "Decoder.mlmodelc/model.mil", size: 13_106,
                sha256: "7b95a5a6b672c652000348a67b6d4d92bb8e176b978c6666fe73c28a4d7ec579"),
            ModelFile(
                path: "Decoder.mlmodelc/weights/weight.bin", size: 14_429_952,
                sha256: "27d26890221d82322c1092fd99d7b40578e435d5cf4b83c887c42603caf97aba"),
            ModelFile(
                path: "Encoder.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105"),
            ModelFile(
                path: "Encoder.mlmodelc/coremldata.bin", size: 485,
                sha256: "4def7aa848599ad0e17a8b9a982edcdbf33cf92e1f4b798de32e2ca0bc74b030"),
            ModelFile(
                path: "Encoder.mlmodelc/metadata.json", size: 2_926,
                sha256: "58222fbc48c13c49d9715567803cd50cb9c23e4360462e0f8ffcea59a2c73c63"),
            ModelFile(
                path: "Encoder.mlmodelc/model.mil", size: 959_769,
                sha256: "ed7b19156ca29fa7dfd6891deb9fda4b0e8893f68597c985d135736546a43808"),
            ModelFile(
                path: "Encoder.mlmodelc/weights/weight.bin", size: 445_187_200,
                sha256: "4adc7ad44f9d05e1bffeb2b06d3bb02861a5c7602dff63a6b494aed3bf8a6c3e"),
            ModelFile(
                path: "JointDecision.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "f1183ba213bb94a918c8d2cad19ab045320618f97f6ca662245b3936d7b090f7"),
            ModelFile(
                path: "JointDecision.mlmodelc/coremldata.bin", size: 534,
                sha256: "e2c6752f1c8cf2d3f6f26ec93195c9bfa759ad59edf9f806696a138154f96f11"),
            ModelFile(
                path: "JointDecision.mlmodelc/metadata.json", size: 2_936,
                sha256: "ba8d309417b9acd4a175fdb15687de6a941db2f5b06666a60e7cf3cc8e2d3c3c"),
            ModelFile(
                path: "JointDecision.mlmodelc/model.mil", size: 9_722,
                sha256: "93bf82042235127cb81ab537dcae47a1c2e7e242ce4ffdaf772981b45eedc4f0"),
            ModelFile(
                path: "JointDecision.mlmodelc/weights/weight.bin", size: 3_453_388,
                sha256: "ca22a65903a05e64137677da608077578a8606090a598abf4875fa6199aaa19d"),
            ModelFile(
                path: "Preprocessor.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "03ab3c1327a054c54c07a40325db967ec574f2c91dcc8192bfa44aa561bcf2d8"),
            ModelFile(
                path: "Preprocessor.mlmodelc/coremldata.bin", size: 494,
                sha256: "d88ea1fc349459c9e100d6a96688c5b29a1f0d865f544be103001724b986b6d6"),
            ModelFile(
                path: "Preprocessor.mlmodelc/metadata.json", size: 2_974,
                sha256: "fb16c581ff5e1b962e7cb2181ed892cd32f9f84c12b6e80ff3e089f28e35bcbb"),
            ModelFile(
                path: "Preprocessor.mlmodelc/model.mil", size: 27_166,
                sha256: "3e06d16fd061294c8a75be68c43a3b1ed1f593d4a9c35249e9cdbccadc59721e"),
            ModelFile(
                path: "Preprocessor.mlmodelc/weights/weight.bin", size: 298_880,
                sha256: "a5f7df6c7f47147ae9486fe18cc7792f9a44d093ec3c6a11e91ef2dc363c48dc"),
            ModelFile(
                path: "parakeet_vocab.json", size: 18_762,
                sha256: "57019fe3c745772ca83a1b048a4bb951cd51329504ea33d4d83316b96e279a97"),
        ],
        license: "CC-BY-4.0",
        attribution:
            "Parakeet TDT 0.6B v2 by NVIDIA (nvidia/parakeet-tdt-0.6b-v2), Core ML conversion by FluidInference. CC BY 4.0."
    )

    /// Silero VAD v6.2.1 (unified, 256 ms), Core ML: the meeting voice detector, loaded CPU-only from its verified
    /// install with `MLModel(contentsOf:)` (add-meeting-capture D10, D17). In `meetings`, not in `all`.
    public static let sileroVad = ModelSpec(
        id: "silero-vad-coreml",
        repo: "FluidInference/silero-vad-coreml",
        revision: "b419383c55c110e2c9271fa6ee0ea83d03c70d96",
        files: [
            ModelFile(
                path: "silero-vad-unified-256ms-v6.2.1.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "8067594eb3126ab8318af507f0c00cabfed40d5fedb8a0ee5075dd02e903d909"),
            ModelFile(
                path: "silero-vad-unified-256ms-v6.2.1.mlmodelc/coremldata.bin", size: 625,
                sha256: "7db35a4fd995222a7fb0129713473b15d1462572ab4a2e5e4d56bcaad9e40f41"),
            ModelFile(
                path: "silero-vad-unified-256ms-v6.2.1.mlmodelc/metadata.json", size: 3_335,
                sha256: "2740be542c611e1ba358e1849b4e265c65cdf0b17192767e1e5de86a31ac94d6"),
            ModelFile(
                path: "silero-vad-unified-256ms-v6.2.1.mlmodelc/model.mil", size: 176_918,
                sha256: "c6a9d1bf22d413265da0a07a1d14151c3ea2fad296b3aa5859275b33ef1c3270"),
            ModelFile(
                path: "silero-vad-unified-256ms-v6.2.1.mlmodelc/weights/weight.bin", size: 882_304,
                sha256: "53ecc8b5081146140ab654c89109cf001f2183abddd7a2411c5081feeffff063"),
        ],
        license: "MIT",
        attribution:
            "Silero VAD by Silero Team (snakers4/silero-vad), Core ML conversion by FluidInference. MIT License."
    )

    /// LocalVQE v1.3 (4.8M, 256 ms), Core ML: the echo remover for the Me track on speakers, loaded CPU-only from its
    /// verified install (add-meeting-capture D10, D17). In `meetings`, not in `all`.
    public static let localVqe = ModelSpec(
        id: "localvqe-coreml",
        repo: "FluidInference/localvqe-coreml",
        revision: "4205430781c240397073d6f7bf676fb4c732fc12",
        files: [
            ModelFile(
                path: "localvqe-v1.3-4.8M-256ms.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "a0e97d957f54c9a144993bfbb9d3d8320def9de35a77844e20fbf0703fa461c6"),
            ModelFile(
                path: "localvqe-v1.3-4.8M-256ms.mlmodelc/coremldata.bin", size: 3_531,
                sha256: "9ac719cbfbc018ce1f1168062ee1629b77bd86f4881567bca8668591817f402f"),
            ModelFile(
                path: "localvqe-v1.3-4.8M-256ms.mlmodelc/model.mil", size: 349_829,
                sha256: "11da4803a13bcc357550904fcbfeb4a169b0c4b38e529787aeed8a9b233c528c"),
            ModelFile(
                path: "localvqe-v1.3-4.8M-256ms.mlmodelc/weights/weight.bin", size: 19_281_728,
                sha256: "fc5f290cbfb497718d9d9568ee965c352bfe4663bab49b30a10e91f8fcfff826"),
        ],
        license: "Apache-2.0",
        attribution:
            "LocalVQE by LocalAI (localai-org/LocalVQE), Core ML conversion by FluidInference. Apache License 2.0."
    )

    /// pyannote community-1 speaker separation, Core ML: segmentation, fbank, WeSpeaker embedding and PLDA, loaded
    /// by `SpeakerSeparator` from its verified install through `OfflineDiarizerModels`' memberwise initializer, never
    /// its downloading loader (add-meeting-speakers D1, D2). In `meetings`, not in `all`; downloaded only by hand.
    public static let speakerSeparation = ModelSpec(
        id: "speaker-diarization-coreml",
        repo: "FluidInference/speaker-diarization-coreml",
        revision: "df2625ac79a7ac6b65ad868fee6d80f320da4232",
        files: [
            ModelFile(
                path: "Embedding.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "8d6706436639b53830b4dbe8aaf9c9a843f7f582d63e16f3cb8bb7c6ccd58682"),
            ModelFile(
                path: "Embedding.mlmodelc/coremldata.bin", size: 704,
                sha256: "4a705bac27d151d9642f37609296042a15602a42253039e0921dc9e75da7e004"),
            ModelFile(
                path: "Embedding.mlmodelc/metadata.json", size: 2_818,
                sha256: "1854371eb6b438fb8aeac96afb45c999af7902581c06afdfcd7ff3cb1ce66be5"),
            ModelFile(
                path: "Embedding.mlmodelc/model.mil", size: 78_432,
                sha256: "22fa958aef72a561c21f874a07cbdcd30fdf40ee961c0bc2fb67c119273b46d3"),
            ModelFile(
                path: "Embedding.mlmodelc/weights/weight.bin", size: 13_412_288,
                sha256: "99356b2985b8d43880a657024d941d450b38820451ccff903f76ed4e52d1868b"),
            ModelFile(
                path: "FBank.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "0e8bd3a8b82ac123580989f490e4d9245127c535857630b543311268accc3f0a"),
            ModelFile(
                path: "FBank.mlmodelc/coremldata.bin", size: 853,
                sha256: "57ac436bb0671cbb5527a339134d695f752eb77f7a18966b93c6835335595759"),
            ModelFile(
                path: "FBank.mlmodelc/metadata.json", size: 3_409,
                sha256: "2623785f5d186893b82d01e84aa33a7704ef763c3309e02055f22dc9d871ce9a"),
            ModelFile(
                path: "FBank.mlmodelc/model.mil", size: 15_667,
                sha256: "27aaeb21569e81bdbe2eef87789f50a37cfea800039bd134448a9417de2f30ed"),
            ModelFile(
                path: "FBank.mlmodelc/weights/weight.bin", size: 1_776_896,
                sha256: "9e83fdd3ea78064b078069e4d9141603c61c47a27fd19e7e3142ff7476f8db36"),
            ModelFile(
                path: "PldaRho.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "8940ea6044dbcbefa22da8cc41e0b485e1fb5ed89aecaf37c6e0c483a97ddcd7"),
            ModelFile(
                path: "PldaRho.mlmodelc/coremldata.bin", size: 763,
                sha256: "4d9741477f721c79b09fcdfe455110c4b7d4272e2de3496bf1729d966d3ee418"),
            ModelFile(
                path: "PldaRho.mlmodelc/metadata.json", size: 2_749,
                sha256: "b314cf25a93e46b4076883a6f5a2f8848b73c3851bd9d36074d067f35a1c7945"),
            ModelFile(
                path: "PldaRho.mlmodelc/model.mil", size: 7_613,
                sha256: "83aee2e5310d19b5f202aea97d07a0e12102556d1b32ef3ed08b36f7f9725041"),
            ModelFile(
                path: "PldaRho.mlmodelc/weights/weight.bin", size: 200_192,
                sha256: "80f7d229202636d372428c90596f11a91545f07da77259f07153aaf225914a36"),
            ModelFile(
                path: "Segmentation.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "64265f8e7ad41a5f68d630c15288c2499cca5892ad49e20096819cdeac004cdb"),
            ModelFile(
                path: "Segmentation.mlmodelc/coremldata.bin", size: 812,
                sha256: "ea51481b8bd3e496ad3cf16f066ddaa37f20e8772eaac76b3393c28de20e06bc"),
            ModelFile(
                path: "Segmentation.mlmodelc/metadata.json", size: 3_410,
                sha256: "88dbf0b07208fe142e1729c2b4c974ad3599fcb2ae5d5f18fce782b225384124"),
            ModelFile(
                path: "Segmentation.mlmodelc/model.mil", size: 43_063,
                sha256: "d37e4ce30b406a6b34f765f769b9baed3178cc0c2b2e299c641daa43a052dd3f"),
            ModelFile(
                path: "Segmentation.mlmodelc/weights/weight.bin", size: 5_959_360,
                sha256: "c3189a64946c75bc24fcb98afe89ad78c52bdbadfdf65e857fb1b81e2cc9fbb2"),
            ModelFile(
                path: "plda-parameters.json", size: 89_416,
                sha256: "38ee28d4269c076cef254ee760bbd811f0738a92e0f01f9699ad372828c5de8f"),
        ],
        license: "CC-BY-4.0",
        attribution:
            "Speaker separation: pyannote community-1 segmentation, WeSpeaker embedding and PLDA by BUT Speech@FIT, "
            + "converted to Core ML and modified by FluidInference. CC BY 4.0."
    )

    /// `mlx-community/Qwen3.5-4B-MLX-4bit`, MLX 4-bit: only the files the text path reads
    /// (add-llm-service D4). In `languageModels`, not in `all` or `onboarding`.
    // swift-format-ignore: AlwaysUseLowerCamelCase
    public static let qwen35_4B = ModelSpec(
        id: HardwareModelTiers.qwen4B,
        repo: "mlx-community/Qwen3.5-4B-MLX-4bit",
        revision: "32f3e8ecf65426fc3306969496342d504bfa13f3",
        files: [
            ModelFile(
                path: "chat_template.jinja", size: 7_756,
                sha256: "a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715"),
            ModelFile(
                path: "config.json", size: 3_366,
                sha256: "f3efc81b2ea8d96a45301037d3ccccbcccdef44a961845c87f286aaddbc6eaaa"),
            ModelFile(
                path: "model.safetensors", size: 3_034_300_695,
                sha256: "5fb9acd0246866381cf8c5c354c6db1019f6498eec4ccb4f5edcc71ffeacb2db"),
            ModelFile(
                path: "model.safetensors.index.json", size: 101_944,
                sha256: "52e534c41f7b97708329c85f762e5882bf48bd5955a422c6ae74eba321e6048a"),
            ModelFile(
                path: "tokenizer.json", size: 19_989_343,
                sha256: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
            ModelFile(
                path: "tokenizer_config.json", size: 1_139,
                sha256: "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
        ],
        license: "Apache-2.0",
        attribution:
            "Qwen3.5-4B by the Qwen team, Alibaba Cloud, Apache-2.0. MLX 4-bit conversion by mlx-community."
    )

    /// `mlx-community/Qwen3.5-9B-4bit`, MLX 4-bit: only the files the text path reads
    /// (add-llm-service D4). In `languageModels`, not in `all` or `onboarding`.
    // swift-format-ignore: AlwaysUseLowerCamelCase
    public static let qwen35_9B = ModelSpec(
        id: HardwareModelTiers.qwen9B,
        repo: "mlx-community/Qwen3.5-9B-4bit",
        revision: "8b2b98c00a6b4d291155e4890773ca8f769aee53",
        files: [
            ModelFile(
                path: "chat_template.jinja", size: 7_756,
                sha256: "a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715"),
            ModelFile(
                path: "config.json", size: 3_331,
                sha256: "a96942cb6a8a1d3f1d17514d81a1925d04362a6a3233b389d13012211baaa9f8"),
            ModelFile(
                path: "model-00001-of-00002.safetensors", size: 5_349_771_222,
                sha256: "a68b87558c6ef43f74c2bd63ce7e9092ceddc3101f3def0030774bae5f42aadd"),
            ModelFile(
                path: "model-00002-of-00002.safetensors", size: 600_449_850,
                sha256: "b0a770bf8469c7f3f18756a0e0283f1c1174344a83e059a4e483f6af4907352d"),
            ModelFile(
                path: "model.safetensors.index.json", size: 123_592,
                sha256: "dd023913fb87cfdae27fb11dcf695117c925833796ccac3c64117d6652d8ff1e"),
            ModelFile(
                path: "tokenizer.json", size: 19_989_343,
                sha256: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
            ModelFile(
                path: "tokenizer_config.json", size: 1_139,
                sha256: "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
        ],
        license: "Apache-2.0",
        attribution:
            "Qwen3.5-9B by the Qwen team, Alibaba Cloud, Apache-2.0. MLX 4-bit conversion by mlx-community."
    )

    /// `mlx-community/Qwen3.6-35B-A3B-4bit`, MLX 4-bit: only the files the text path reads
    /// (add-llm-service D4). In `languageModels`, not in `all` or `onboarding`.
    // swift-format-ignore: AlwaysUseLowerCamelCase
    public static let qwen36_35BA3B = ModelSpec(
        id: HardwareModelTiers.qwen35B,
        repo: "mlx-community/Qwen3.6-35B-A3B-4bit",
        revision: "38740b847e4cb78f352aba30aa41c76e08e6eb46",
        files: [
            ModelFile(
                path: "chat_template.jinja", size: 7_764,
                sha256: "e84f32a23fdda27689f868aa4a1a5621f41133e51a48d7f3efcbea2839574259"),
            ModelFile(
                path: "config.json", size: 23_591,
                sha256: "a822a9e48b0aafbe3144ec37d4fb067e178ed96615ce6e4420b3149893cc5767"),
            ModelFile(
                path: "generation_config.json", size: 202,
                sha256: "e70c136c1b78ddc1fb0905bac8e733a4dc448d4f852a5dd75143fffc70be550e"),
            ModelFile(
                path: "model-00001-of-00004.safetensors", size: 5_288_196_018,
                sha256: "09f3e6ecb0b7af6e6a38bc8169a134c821b0924c2679b2bb8f4426ad38d032b8"),
            ModelFile(
                path: "model-00002-of-00004.safetensors", size: 5_368_472_749,
                sha256: "31dcdb1c49eebdb1505bd14e3cb33f9cf900bd2546b638f2464694ae763a033f"),
            ModelFile(
                path: "model-00003-of-00004.safetensors", size: 5_368_324_139,
                sha256: "3e66de06a1f03dade16a612a368cfce4a4c9caa4efd7d28185454384082cec03"),
            ModelFile(
                path: "model-00004-of-00004.safetensors", size: 4_377_211_365,
                sha256: "a5d0cf03519c26f8b506df6b0ba60526e5c08c8cea22d0c21ce92950e58a5422"),
            ModelFile(
                path: "model.safetensors.index.json", size: 215_755,
                sha256: "0b28df60e33753a14e816d3b31577ae2c93884c58430a4a6de6ae9ea483842ea"),
            ModelFile(
                path: "tokenizer.json", size: 19_989_343,
                sha256: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
            ModelFile(
                path: "tokenizer_config.json", size: 1_139,
                sha256: "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
        ],
        license: "Apache-2.0",
        attribution:
            "Qwen3.6-35B-A3B by the Qwen team, Alibaba Cloud, Apache-2.0. MLX 4-bit conversion by mlx-community."
    )

    /// `Thuul/Qwen4-35B-A3B-mlx-3bit-dwq`, MLX: 3-bit experts tuned by distillation, 6-bit for the rest, and 4-bit
    /// lookup tables that Halo reads from the file. Only the files the text path reads (update-model-picks D1).
    // swift-format-ignore: AlwaysUseLowerCamelCase
    public static let qwen4_35BA3B3bit = ModelSpec(
        id: HardwareModelTiers.qwen4Compact,
        repo: "Thuul/Qwen4-35B-A3B-mlx-3bit-dwq",
        revision: "1340543274dcdf88e1f43613c3b801619e3585b1",
        files: [
            ModelFile(
                path: "chat_template.jinja", size: 11_897,
                sha256: "33d8fe1cbc49b3320af4afe54b00b9cb14dbf26745e2284fa601bbf46eb958e0"),
            ModelFile(
                path: "config.json", size: 168_723,
                sha256: "686177748582497374d84ae9b7923d1740b97631c4cc1d3af98379f41f4261a3"),
            ModelFile(
                path: "generation_config.json", size: 201,
                sha256: "fd7aeda4b1c5c23c80381ab32a06bde66a1da9a0266a3ae75eff7395c83a09fc"),
            ModelFile(
                path: "model-00001-of-00007.safetensors", size: 4_932_517_367,
                sha256: "b3d3605d58923adac79fc844d995cb4016f146e06ea7d1ce74288dbeafe9d6af"),
            ModelFile(
                path: "model-00002-of-00007.safetensors", size: 4_932_517_385,
                sha256: "39dcfb9c08a49f57c0609c3efdcc40dd7a00fcca2b7745bb42a30fd48f37cbbe"),
            ModelFile(
                path: "model-00003-of-00007.safetensors", size: 4_995_957_759,
                sha256: "7a651a8affb6469672f2e05fb2aca3ff5733aba5726adfd0b3c027b01e280caf"),
            ModelFile(
                path: "model-00004-of-00007.safetensors", size: 2_447_870_048,
                sha256: "e1da7b8f9d9ebf47e8c7ff6ff70e18a1c184291e0c35688c198eb79377e559f5"),
            ModelFile(
                path: "model-00005-of-00007.safetensors", size: 4_320_045_832,
                sha256: "5bbcd682c2b4b4b588013b4b6d72f4d85dd491a3ca80387d1e77b84386449909"),
            ModelFile(
                path: "model-00006-of-00007.safetensors", size: 4_320_096_812,
                sha256: "418e551db3ef1ca2d4e714164dad89764bd31bdcdf953e4550c5d9e8d5badaaf"),
            ModelFile(
                path: "model-00007-of-00007.safetensors", size: 2_880_086_206,
                sha256: "988588331e0361090f508797e1a22d23ea5a9e79d664e1b5352cbfcebb78b112"),
            ModelFile(
                path: "model.safetensors.index.json", size: 251_324,
                sha256: "258bc439519e80481d184acd6f9541026e1da6f91526ae100d4bc5ce166a3430"),
            ModelFile(
                path: "tokenizer.json", size: 13_305_274,
                sha256: "acfb8b5f1aefe5b6705cb33f4bd82e0525efcd6c26658f26a15397696983262e"),
            ModelFile(
                path: "tokenizer_config.json", size: 8_645,
                sha256: "316eca8075beddb07a7b31357de252d0a208b9e550d44ec723459e46c8dafda9"),
        ],
        license: "Apache-2.0",
        attribution:
            "Qwen4-35B-A3B by the Qwen team, Alibaba Cloud, Apache-2.0. MLX 3-bit conversion by Thuul."
    )

    /// `mlx-community/Qwen4-35B-A3B-4bit-text`, MLX 4-bit without the vision tower; Halo reads its lookup tables from
    /// the file. Only the files the text path reads (update-model-picks D1).
    // swift-format-ignore: AlwaysUseLowerCamelCase
    public static let qwen4_35BA3B = ModelSpec(
        id: HardwareModelTiers.qwen4,
        repo: "mlx-community/Qwen4-35B-A3B-4bit-text",
        revision: "a273992c21ffb7ce7fdfd67c360a6497d5bb364f",
        files: [
            ModelFile(
                path: "chat_template.jinja", size: 11_897,
                sha256: "33d8fe1cbc49b3320af4afe54b00b9cb14dbf26745e2284fa601bbf46eb958e0"),
            ModelFile(
                path: "config.json", size: 4_273,
                sha256: "6c98d643d765f5629cde25220040d47a4deced089c567901e10e6a0b3f575f45"),
            ModelFile(
                path: "generation_config.json", size: 201,
                sha256: "fd7aeda4b1c5c23c80381ab32a06bde66a1da9a0266a3ae75eff7395c83a09fc"),
            ModelFile(
                path: "model-00001-of-00007.safetensors", size: 4_840_536_296,
                sha256: "5e92b2bce2d6d16b1109e88368a5a9719742e28a30ff00ebe3d8fa8715ffaa46"),
            ModelFile(
                path: "model-00002-of-00007.safetensors", size: 5_040_107_375,
                sha256: "6394247eb54b945dd0d29cd29fc77a26573575d419c73c8b8075d63b89e89cbd"),
            ModelFile(
                path: "model-00003-of-00007.safetensors", size: 5_309_039_490,
                sha256: "677267e5808516df50aacf7ea9b388156901aac6b70c77a781708c6fe4c421bd"),
            ModelFile(
                path: "model-00004-of-00007.safetensors", size: 5_269_865_294,
                sha256: "cab1e494c925968c31be7502034576f4046c26e71fc23ee6f59a40063317c229"),
            ModelFile(
                path: "model-00005-of-00007.safetensors", size: 5_266_925_558,
                sha256: "cce33105d02b5ce64e8d4d45ddda0e90c760be25c1c683255510d903691ba8c2"),
            ModelFile(
                path: "model-00006-of-00007.safetensors", size: 5_249_237_216,
                sha256: "b5d7e2e6108abaa40c663dda2b61ea10a34e82e9e82387db1c611dddbe5213cd"),
            ModelFile(
                path: "model-00007-of-00007.safetensors", size: 286_064_946,
                sha256: "e67148039afee90972be78f4b73f0adcdbfc5d78d30561e8c5d018380d0ce8f9"),
            ModelFile(
                path: "model.safetensors.index.json", size: 220_793,
                sha256: "189aef351de2337359ca5f46db86de309162ced960caa1d306a557ce14d20ac2"),
            ModelFile(
                path: "tokenizer.json", size: 13_305_274,
                sha256: "acfb8b5f1aefe5b6705cb33f4bd82e0525efcd6c26658f26a15397696983262e"),
            ModelFile(
                path: "tokenizer_config.json", size: 8_645,
                sha256: "316eca8075beddb07a7b31357de252d0a208b9e550d44ec723459e46c8dafda9"),
        ],
        license: "Apache-2.0",
        attribution:
            "Qwen4-35B-A3B by the Qwen team, Alibaba Cloud, Apache-2.0. MLX 4-bit conversion by mlx-community."
    )

    /// The language models Halo offers (add-llm-service D4, synthesis D10), smallest download first: the tier defaults,
    /// and Qwen3.6-35B-A3B, the 48 GB default until Qwen4. Installed through the Language models rows, never by
    /// onboarding.
    public static let languageModels = [qwen35_4B, qwen35_9B, qwen36_35BA3B, qwen4_35BA3B3bit, qwen4_35BA3B]

    /// Parakeet CTC 110M, Core ML: the keyword spotter for word boosting (add-personalization D6). Only the files
    /// `CtcModels.loadDirect(from:)` and the boosting tokenizer read; `CtcHead` is never downloaded. In `all` and
    /// `personalization`, never in `onboarding`.
    public static let parakeetCtc110m = ModelSpec(
        id: "parakeet-ctc-110m-coreml",
        repo: "FluidInference/parakeet-ctc-110m-coreml",
        revision: "accdafd8cf8a2ff1cabe3c11e54416b405d409aa",
        files: [
            ModelFile(
                path: "AudioEncoder.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "8906c823e9bb3bf6b16d9f0308f98cd70573526333ad85dd767dc3f9ae6b25fa"),
            ModelFile(
                path: "AudioEncoder.mlmodelc/coremldata.bin", size: 505,
                sha256: "a88b002b58193b4c31211754cdfdf220a85f9651dc61caf336ab84400cbc191a"),
            ModelFile(
                path: "AudioEncoder.mlmodelc/metadata.json", size: 3_456,
                sha256: "4f288bfe5cbe867ef1e592cdae33578b2fe59ada69182fc12209879558f985c2"),
            ModelFile(
                path: "AudioEncoder.mlmodelc/model.mil", size: 1_060_924,
                sha256: "2f84ef93a69115e55f3b5d8ce695b3c937de1833d4d229620634fae967cd587e"),
            ModelFile(
                path: "AudioEncoder.mlmodelc/weights/weight.bin", size: 100_778_304,
                sha256: "af0734b4a5d7465ad9e8bb170f0c53c5e6b91ebb75a9bdf88d3f59ae4ad6aebd"),
            ModelFile(
                path: "MelSpectrogram.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "22f2a8cba1de25c984050566b534a1d8caf22a82f9fe6c1c6f3149a0dd7e8ae3"),
            ModelFile(
                path: "MelSpectrogram.mlmodelc/coremldata.bin", size: 330,
                sha256: "3a32ec67c76aa0aa2faef518413c311493e89aeb7fa11289fa4b8653ab8a160c"),
            ModelFile(
                path: "MelSpectrogram.mlmodelc/metadata.json", size: 1_962,
                sha256: "5e11d21a65c02bcfc37db43e941978e5d60d59e0efeadfda08e41f33b4f835d3"),
            ModelFile(
                path: "MelSpectrogram.mlmodelc/model.mil", size: 12_584,
                sha256: "0a7cb5693b39667295218bac5c7c09053f6bcd4b32699a83d06ac35d14ac6b79"),
            ModelFile(
                path: "MelSpectrogram.mlmodelc/weights/weight.bin", size: 567_712,
                sha256: "0a89c055bfde9022029d3cc59a23e949385e063974460d8eaec3a7614c3eaaa8"),
            ModelFile(
                path: "tokenizer.json", size: 360_106,
                sha256: "9f7c517c0bf644b1b690ab037bab4d4c53aecd38e047e7154d011013ab9160db"),
            ModelFile(
                path: "vocab.json", size: 16_086,
                sha256: "319d386eead79aadc80df9c3ecc8340d1a727efb7c02a8847eb940380dd61e1f"),
        ],
        license: "CC-BY-4.0",
        attribution:
            "Parakeet CTC 110M by NVIDIA (nvidia/parakeet-tdt_ctc-110m), Core ML conversion by FluidInference. CC BY 4.0."
    )

    /// Qwen3-Embedding 0.6B, 4-bit MLX: finds notes, meetings and dictations by meaning (add-context-retrieval D8).
    /// Optional, downloaded from Settings › Models; without it, search matches words.
    public static let qwen3Embedding = ModelSpec(
        id: "qwen3-embedding-0.6b-4bit-dwq",
        repo: "mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ",
        revision: "6c3ae70858513f1a78e9cdca3cae330d9075cd2a",
        files: [
            ModelFile(
                path: "config.json", size: 937,
                sha256: "e7dfa5b73fb2a03cbc8fb40c394e95b99f03348e237f7f28e7a1daf56a2169bb"),
            ModelFile(
                path: "model.safetensors", size: 335_296_756,
                sha256: "3d773d5ee582eda445daeee23f7a2b76124011796df244ddb45e22638fdb7cde"),
            ModelFile(
                path: "tokenizer.json", size: 11_423_705,
                sha256: "def76fb086971c7867b829c23a26261e38d9d74e02139253b38aeb9df8b4b50a"),
            ModelFile(
                path: "tokenizer_config.json", size: 5_404,
                sha256: "443bfa629eb16387a12edbf92a76f6a6f10b2af3b53d87ba1550adfcf45f7fa0"),
        ],
        license: "Apache-2.0",
        attribution:
            "Qwen3-Embedding-0.6B by the Qwen team, Alibaba Cloud, Apache-2.0. MLX 4-bit conversion by mlx-community."
    )

    /// The model that finds text by meaning; never part of onboarding.
    public static let retrieval = [qwen3Embedding]

    /// The models onboarding installs, in order.
    public static let onboarding = [parakeetUltra, s1MiniQ4KM]

    /// The models the Dictionary pane downloads for word boosting; never part of onboarding.
    public static let personalization = [parakeetCtc110m]

    /// Every registry model Settings › Models lists. The meeting models are in `meetings` instead.
    public static let all = [parakeetUltra, s1MiniQ4KM, parakeetV2, parakeetCtc110m, qwen3Embedding]

    /// The meeting models (add-meeting-capture D17): downloaded from the meeting first-use window or Settings ›
    /// Meetings, never from onboarding or the Models checklist.
    public static let meetings = [sileroVad, localVqe, speakerSeparation]
}
