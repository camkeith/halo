import Foundation
import HaloData
import Testing

@Suite struct StoreLocationTests {
    @Test func debugAndReleaseRootsDiffer() {
        let support = URL(filePath: "/tmp/support", directoryHint: .isDirectory)
        let debug = StoreLocation.root(
            applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev")
        let release = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo")
        #expect(debug.path.hasSuffix("io.github.camkeith.halo.dev/HaloData.noindex"))
        #expect(release.path.hasSuffix("io.github.camkeith.halo/HaloData.noindex"))
        #expect(debug.path != release.path)
    }

    @Test func rootCreatesNothing() throws {
        let manager = FileManager.default
        let support = manager.temporaryDirectory.appending(
            path: "halo-location-\(UUID().uuidString)", directoryHint: .isDirectory)
        let root = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev")
        let real = StoreLocation.defaultRoot()
        let realExisted = manager.fileExists(atPath: real.path)
        #expect(!manager.fileExists(atPath: support.path))
        #expect(!manager.fileExists(atPath: root.path))
        #expect(manager.fileExists(atPath: real.path) == realExisted)
    }

    @Test func sourcesDoNotUseTheAppGroup() throws {
        let root = repoRoot()
        let needles = ["containerURL(forSecurityApplicationGroupIdentifier:"]
        for relative in ["Packages/HaloData/Sources", "App"] {
            let directory = root.appending(path: relative)
            guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                for needle in needles {
                    #expect(!text.contains(needle), "\(url.path) contains \(needle)")
                }
            }
        }
    }

    @Test func storeSourcesDoNotCallUsePassphrase() throws {
        let directory = repoRoot().appending(path: "Packages/HaloData/Sources")
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(!text.contains("usePassphrase"), "\(url.lastPathComponent) calls usePassphrase")
        }
    }

    @Test func cipherLogStaysOff() throws {
        let directory = repoRoot().appending(path: "Packages/HaloData/Sources")
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(!text.contains("enableCipherLogging"))
            for line in text.split(separator: "\n") where line.contains("cipher_log") {
                #expect(line.contains("cipher_log_level = NONE"), "\(url.lastPathComponent): \(line)")
            }
        }
    }
}
