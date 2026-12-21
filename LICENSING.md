# Licensing

This page explains, in plain words, who may use Halo for free and who needs a commercial license. The [LICENSE](LICENSE) file is the license itself.

## Halo's license

Halo's own code is owned by CSK Venture Holdings, Inc., the licensor, and licensed under the [PolyForm Small Business License 1.0.0](LICENSE). That covers everything in this repository that Halo's authors wrote: the app, its services and packages, the scripts, the documentation and the website sources. Components from other projects keep their own licenses (see [Third-party components](#third-party-components)).

Halo is source-available: you can read, build and change the code under the license. It is not open source, because the license limits who may use it for free.

## Free use

You may use Halo for free in these cases:

1. **Personal use.** An individual using Halo for their own personal use, not for the benefit of a business or other organization, under the permission in the [Terms of Service](docs/legal/terms.md).
2. **Small businesses.** Use for the benefit of a company that qualifies under the license. The license says, in its Small Business section:

   > Use of the software for the benefit of your company is use for a permitted purpose if your company has fewer than 100 total individuals working as employees and independent contractors, and less than 1,000,000 USD (2019) total revenue in the prior tax year.

   The license adjusts that revenue figure for inflation by the United States consumer price index for all urban consumers, as it describes. "Your company" is broader than one business: it includes a sole proprietorship and every organization that controls it, is controlled by it, or is under common control with it. The license defines it as follows:

   > **Your company** is any legal entity, sole proprietorship, or other kind of organization that you work for, plus all organizations that have control over, are under the control of, or are under common control with that organization.

### Common cases

These answers are part of the draft for counsel review, and the quoted license text above decides every case.

- **Personal notes, messages and writing for yourself:** free, under the personal permission in the Terms of Service.
- **A freelancer or sole proprietor:** free for work for your own business while the sole proprietorship, together with any organization it controls or is controlled by, is under both thresholds. A task for a client is work for that client too, so a client at or over either threshold needs a commercial license (see the next case).
- **A work task for an organization at or over either threshold** (100 or more people, or the revenue figure), including a nonprofit, school or government body: needs a commercial license, even on your own Mac, because the license looks at the organization you work for, and the Terms' personal permission excludes use for its benefit.

## Commercial license

A company that does not qualify as a small business needs a commercial license before it uses Halo for its benefit.

To ask for one, open an issue on the [Halo issues page](https://github.com/camkeith/halo/issues) titled "Commercial license request" that says only "please contact me". Issues are public, so do not include a company name, size, revenue or any other details. CSK Venture Holdings, Inc., which grants commercial licenses, replies there with a private way to continue. This holds until the owner publishes a contact address.

## Contributions

Pull requests are accepted only under a contributor license agreement that the owner provides. It lets CSK Venture Holdings, Inc. offer the commercial license over contributed code. Until that agreement is published, the project accepts issues only. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Third-party components

Components from other projects keep their own licenses. Models are downloaded on first run and are never in this repository or the app bundle; Settings › About shows each model's attribution. Each row below was read from the pins in this repository (`Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`, the vendored source trees, `ModelRegistry`, the bundled fonts and `website/package-lock.json`) and checked against the component's license file at that version on 2026-12-07.

| Component | Version | Ships in | License | License text |
|---|---|---|---|---|
| FluidAudio | 0.18.5 (`84f3724a`) | HaloSpeech.xpc | Apache-2.0 | `LICENSE` in [FluidInference/FluidAudio](https://github.com/FluidInference/FluidAudio) |
| fastcluster (inside FluidAudio's `FastClusterWrapper`, used by its diarizer) | as in FluidAudio 0.18.5 | HaloSpeech.xpc | BSD-2-Clause | `ThirdPartyLicenses/fastcluster-LICENSE.md` in [FluidInference/FluidAudio](https://github.com/FluidInference/FluidAudio) |
| VBx clustering (ported in FluidAudio's diarizer, built with its `Diarizer` trait) | as in FluidAudio 0.18.5 | HaloSpeech.xpc | Apache-2.0 | `ThirdPartyLicenses/vbx-LICENSE.md` in [FluidInference/FluidAudio](https://github.com/FluidInference/FluidAudio) |
| mlx-swift | 0.33.1 (`4838dd67`) | HaloLLM.xpc | MIT | `LICENSE` in [ml-explore/mlx-swift](https://github.com/ml-explore/mlx-swift) |
| Swift Numerics | 1.1.1 (`0c0290ff`) | HaloLLM.xpc (through mlx-swift) | Apache-2.0 | `LICENSE.txt` in [apple/swift-numerics](https://github.com/apple/swift-numerics) |
| mlx-swift-lm | main at 2026-12-18 (`3e079583`) | HaloLLM.xpc | MIT | `LICENSE` in [ml-explore/mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) |
| swift-transformers | 1.4.0 (`402a8a11`) | HaloLLM.xpc (Tokenizers and its Hub dependency) | Apache-2.0 | `LICENSE` in [huggingface/swift-transformers](https://github.com/huggingface/swift-transformers) |
| swift-jinja | 3.3.0 (`cf4b7a9e`) | HaloLLM.xpc | Apache-2.0 | `LICENSE` in [huggingface/swift-jinja](https://github.com/huggingface/swift-jinja) |
| swift-collections | 1.7.7 (`1fafba02`) | HaloLLM.xpc (through swift-transformers and swift-jinja) | Apache-2.0 | `LICENSE.txt` in [apple/swift-collections](https://github.com/apple/swift-collections) |
| yyjson | 0.13.0 (`64475360`) | HaloLLM.xpc (through swift-transformers) | MIT | `LICENSE` in [ibireme/yyjson](https://github.com/ibireme/yyjson) |
| swift-syntax | 603.0.2 (`79e4b74a`) | build only (macro dependency of mlx-swift-lm) | Apache-2.0 | `LICENSE.txt` in [swiftlang/swift-syntax](https://github.com/swiftlang/swift-syntax) |
| swift-huggingface | 1.0.1 (`84ced3d4`) | Halo.app and HaloLLM.xpc (linked through Hub, not used for downloads by the service) | Apache-2.0 | `LICENSE` in [huggingface/swift-huggingface](https://github.com/huggingface/swift-huggingface) |
| EventSource | 1.6.1 (`c3c9534a`) | Halo.app and HaloLLM.xpc (through swift-huggingface) | MIT | `LICENSE.md` in [mattt/EventSource](https://github.com/mattt/EventSource) |
| swift-crypto | 4.5.2 (`da9d28d6`) | Halo.app and HaloLLM.xpc (through swift-huggingface) | Apache-2.0 | `LICENSE.txt` in [apple/swift-crypto](https://github.com/apple/swift-crypto) |
| swift-asn1 | 1.7.6 (`811e7af3`) | not linked (resolved only for swift-crypto's `CryptoExtras`, which Halo does not use) | Apache-2.0 | `LICENSE.txt` in [apple/swift-asn1](https://github.com/apple/swift-asn1) |
| KeyboardShortcuts | 3.1.0 (`772133d9`) | Halo.app | MIT | `license` in [sindresorhus/KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) |
| Sparkle | 2.10.1 (`ab7d7129`) | Halo.app in the Distribution build only (the `HaloDistribution` target); not in Debug, Release or either service | MIT, with the bundled notices of the code it includes (bsdiff, sais-lite, Ed25519, `SUSignatureVerifier.m`) | [docs/third-party/Sparkle-LICENSE.txt](docs/third-party/Sparkle-LICENSE.txt), also in the Distribution app bundle |
| GRDB (vendored fork) | v7.12.1 (`ba709ef3`) | Halo.app | MIT | [Packages/HaloData/Vendor/GRDB/LICENSE](Packages/HaloData/Vendor/GRDB/LICENSE) |
| SQLCipher (vendored) | v4.20.0 (`355d4db9`) | Halo.app | BSD-3-Clause | [Packages/HaloData/Vendor/SQLCipher/LICENSE.txt](Packages/HaloData/Vendor/SQLCipher/LICENSE.txt) |
| llama.cpp and ggml (vendored) | b12887 (`e89795bf`) | HaloSpeech.xpc | MIT | [Packages/HaloML/Vendor/LlamaCPU/LICENSE](Packages/HaloML/Vendor/LlamaCPU/LICENSE), also in the app bundle |
| Archivo and Martian Mono (fonts) | the google/fonts files in HaloUI, subset for the website | Halo.app, website | SIL OFL 1.1 | [OFL-Archivo.txt](Packages/HaloUI/Sources/HaloUI/Resources/Fonts/OFL-Archivo.txt), [OFL-MartianMono.txt](Packages/HaloUI/Sources/HaloUI/Resources/Fonts/OFL-MartianMono.txt), also in the app bundle and the website |
| Parakeet Ultra (Core ML) | `FluidInference/parakeet-ultra-coreml@95eaa59a` | downloaded | CC-BY-4.0 | the model card on Hugging Face |
| Parakeet TDT 0.6B v2 (Core ML) | `FluidInference/parakeet-tdt-0.6b-v2-coreml@ee09c569` | downloaded (optional) | CC-BY-4.0 | the model card on Hugging Face |
| S1-mini Q4_K_M | `superwhisper/s1-mini-GGUF@34add00a` | downloaded | Apache-2.0 with an additional naming term ("S1-mini" by "Superwhisper") | `LICENSE` and `NOTICE`, downloaded with the weights |
| Parakeet CTC 110M (Core ML) | `FluidInference/parakeet-ctc-110m-coreml@accdafd8` | downloaded (optional) | CC-BY-4.0 | the model card on Hugging Face |
| Speaker separation (Core ML): pyannote community-1 segmentation, WeSpeaker embedding and BUT Speech@FIT PLDA, converted to Core ML and modified by FluidInference | `FluidInference/speaker-diarization-coreml@df2625ac` | downloaded (optional) | CC-BY-4.0 | the [model card](https://huggingface.co/FluidInference/speaker-diarization-coreml) and its `NOTICE.md` on Hugging Face |
| Qwen3-Embedding 0.6B | `mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ@6c3ae708` | downloaded (optional) | Apache-2.0 | the model card on Hugging Face |
| Qwen3.5-4B | `mlx-community/Qwen3.5-4B-MLX-4bit@32f3e8ec` | downloaded (optional) | Apache-2.0 | the model card on Hugging Face |
| Qwen3.5-9B | `mlx-community/Qwen3.5-9B-4bit@8b2b98c0` | downloaded (optional) | Apache-2.0 | the model card on Hugging Face |
| Qwen3.6-35B-A3B | `mlx-community/Qwen3.6-35B-A3B-4bit@38740b84` | downloaded (optional) | Apache-2.0 | the model card on Hugging Face |
| Qwen4-35B-A3B, 3-bit | `Thuul/Qwen4-35B-A3B-mlx-3bit-dwq@13405432` | downloaded (optional) | Apache-2.0 | `LICENSE` and the model card on Hugging Face |
| Qwen4-35B-A3B, 4-bit | `mlx-community/Qwen4-35B-A3B-4bit-text@a273992c` | downloaded (optional) | Apache-2.0 | the model card on Hugging Face |
| Website: astro 7.4.13, @astrojs/react 7.1.9, @astrojs/markdown-remark 7.3.10, @astrojs/check 0.9.12, motion 14.14.0, react 19.3.1, react-dom 19.3.1, @types/react 19.3.3, @types/react-dom 19.3.0 | `website/package-lock.json` | React and Motion ship in the site's interactive demonstrations; the rest is build only | MIT | each package's `LICENSE` in `website/node_modules/` |
| Website: typescript 6.0.3 | `website/package-lock.json` | build only | Apache-2.0 | `website/node_modules/typescript/LICENSE.txt` |

The website's lock file pins 477 packages in all, by license: MIT 398, Apache-2.0 17, ISC 14, MPL-2.0 12, LGPL-3.0-or-later 10, BSD-2-Clause 9, BSD-3-Clause 7, Apache-2.0 AND LGPL-3.0-or-later 3, BlueOak-1.0.0 3, CC0-1.0 2, Apache-2.0 AND LGPL-3.0-or-later AND MIT 1, 0BSD 1. The LGPL entries are the image tool's (sharp's) libvips platform binaries and the MPL entries are the CSS tool lightningcss and its platform binaries; both are used only to build the site and never shipped. The full list is in `website/package-lock.json`.

Code nested inside a listed component is covered by that component's own notices: FluidAudio's `ThirdPartyLicenses/` folder and mlx-swift's `ACKNOWLEDGMENTS.md`, for example. The full license and notice texts of everything in the app are in [App/Resources/Legal/ThirdPartyNotices.txt](App/Resources/Legal/ThirdPartyNotices.txt), which ships in every build (Settings › About › Third-Party Licenses) and in the disk image. Build-only tools (XcodeGen, Terraform and its AWS provider, the GitHub Actions) are not listed there.

Apple's frameworks that Halo uses, such as `SpeechTranscriber` and Core ML, are part of macOS.

## Not legal advice

This summary is a draft for counsel review, not legal advice; the license text controls.
