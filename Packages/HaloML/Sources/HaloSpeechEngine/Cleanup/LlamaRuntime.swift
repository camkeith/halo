import CLlama

/// The CPU-only llama.cpp runtime for the cleanup model (add-dictation-cleanup D7). With `CleanupEngine.swift`, the only
/// Swift file that imports `CLlama`.
public enum LlamaRuntime {
    /// Silences llama.cpp and ggml, then initializes the backend. Runs once per process: nothing from the library
    /// reaches the unified log (model metadata and timings are not user text, but the policy matches
    /// `SpeechLibraryLogging`).
    private static let started: Void = {
        llama_log_set({ _, _, _ in }, nil)
        ggml_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()

    public static func start() {
        started
    }

    /// The registered backends' features, for example `CPU : NEON = 1 | DOTPROD = 1 | ... | REPACK = 1 |`.
    static var systemInfo: String {
        String(cString: llama_print_system_info())
    }

    /// Every ggml backend device. A CPU-only build has exactly one, the CPU.
    static func backendDevices() -> [(name: String, isCPU: Bool)] {
        (0..<ggml_backend_dev_count()).map { index in
            let device = ggml_backend_dev_get(index)
            let name = String(cString: ggml_backend_dev_name(device))
            return (name, ggml_backend_dev_type(device) == GGML_BACKEND_DEVICE_TYPE_CPU)
        }
    }
}
