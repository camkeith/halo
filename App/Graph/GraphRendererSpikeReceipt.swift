#if DEBUG
    import AppKit
    import HaloCore
    import HaloPlatform

    /// One bounded, standalone display check of the signed spike window.
    enum GraphRendererSpikeReceipt {
        static let flag = "-HaloGraphRendererSpikeReceipt"

        private struct Result: Encodable {
            let nodes: Int
            let refreshRate: Int?
            let keyWindow: Bool
            let visible: Bool
            let appActive: Bool
            let applicationHidden: Bool
            let activeSpace: Bool
            let submitted: Int
            let completed: Int
            let callbacksWithNoTime: Int
            let passiveSubmissions: Int
            let passivePresented: Int
            let activePresented: Int
            let activeIntervalP95Milliseconds: Double?
            let firstPresentMilliseconds: Double?
            let idleSubmissions: Int
            let idlePresents: Int
        }

        static func requestedURL(_ arguments: [String]) -> URL? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1),
                arguments[index + 1].hasPrefix("/")
            else { return nil }
            return URL(fileURLWithPath: arguments[index + 1])
        }

        static func run(canvas: GraphRendererSpikeView, window: NSWindow, output: URL) {
            var presents: [(request: TimeInterval, time: TimeInterval)] = []
            var untimed = 0
            canvas.onPresented = { request, time in
                if time > 0 {
                    presents.append((request, time))
                } else {
                    untimed += 1
                }
            }
            Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(2))
                    let passiveSubmissions = canvas.submittedFrames
                    let passive = presents.count
                    canvas.setActive(true)
                    try await Task.sleep(for: .seconds(4))
                    canvas.setActive(false)
                    let active = Array(presents.dropFirst(passive).map(\.time)).sorted()
                    let gaps = zip(active, active.dropFirst()).map { ($1 - $0) * 1_000 }.sorted()
                    let p95 = gaps.isEmpty ? nil : gaps[Int(ceil(Double(gaps.count) * 0.95)) - 1]
                    try await Task.sleep(for: .milliseconds(300))
                    let idleSubmissions = canvas.submittedFrames
                    let idlePresents = presents.count
                    try await Task.sleep(for: .milliseconds(500))
                    let result = Result(
                        nodes: canvas.scene.count, refreshRate: window.screen?.maximumFramesPerSecond,
                        keyWindow: window.isKeyWindow, visible: window.occlusionState.contains(.visible),
                        appActive: NSApp.isActive, applicationHidden: NSApp.isHidden,
                        activeSpace: window.isOnActiveSpace,
                        submitted: canvas.submittedFrames, completed: canvas.completedFrames,
                        callbacksWithNoTime: untimed,
                        passiveSubmissions: passiveSubmissions, passivePresented: passive,
                        activePresented: active.count, activeIntervalP95Milliseconds: p95,
                        firstPresentMilliseconds: presents.first.map { ($0.time - $0.request) * 1_000 },
                        idleSubmissions: canvas.submittedFrames - idleSubmissions,
                        idlePresents: presents.count - idlePresents)
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try encoder.encode(result).write(to: output, options: .atomic)
                } catch {
                    HaloLog.ui.error("graph renderer spike receipt failed")
                }
                canvas.setActive(false)
                Relaunch.terminate()
            }
        }
    }
#endif
