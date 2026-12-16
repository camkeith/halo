// swift-tools-version: 6.2
// CPU-only, static llama.cpp for HaloSpeech.xpc (add-dictation-cleanup design.md D6).
// The sources are written by Scripts/vendor-llama.sh; VENDOR.md records the tag, commit and defines.
// No Metal, no GGML_BACKEND_DL, no dynamic product: Xcode links CLlama into HaloSpeech only.
import PackageDescription

// The union of the reference configure's per-target defines (VENDOR.md), plus the version pair
// from the generated ggml-version.h (identical values, so the header's definitions are not redefinitions).
let defines: [(name: String, value: String?)] = [
    ("ACCELERATE_LAPACK_ILP64", nil),
    ("ACCELERATE_NEW_LAPACK", nil),
    ("GGML_SCHED_MAX_COPIES", "4"),
    ("GGML_USE_ACCELERATE", nil),
    ("GGML_USE_CPU", nil),
    ("GGML_USE_CPU_REPACK", nil),
    ("GGML_USE_LLAMAFILE", nil),
    ("NDEBUG", nil),
    ("_DARWIN_C_SOURCE", nil),
    ("_XOPEN_SOURCE", "600"),
    ("GGML_VERSION", "\"1.1.1\""),
    ("GGML_COMMIT", "\"e89795b\""),
]
let headerPaths = ["include-cpp", "ggml/src", "ggml/src/ggml-cpu", "src"]
// Optimize the kernels in Debug too; without it ggml_vec_dot_q4_K_q8_K is not sdot code.
let optimize = ["-O3"]

let package = Package(
    name: "LlamaCPU",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "CLlama", targets: ["CLlama"])
    ],
    targets: [
        .target(
            name: "CLlama",
            path: ".",
            sources: ["ggml/src", "src"],
            publicHeadersPath: "include",
            cSettings: defines.map { .define($0.name, to: $0.value) }
                + headerPaths.map { .headerSearchPath($0) }
                + [.unsafeFlags(optimize)],
            cxxSettings: defines.map { .define($0.name, to: $0.value) }
                + headerPaths.map { .headerSearchPath($0) }
                + [.unsafeFlags(optimize)],
            linkerSettings: [.linkedFramework("Accelerate")]
        )
    ],
    cLanguageStandard: .c11,
    cxxLanguageStandard: .cxx17
)
