"""Compile client probes against the actual HaloCore package, without signing or launching Halo."""

from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class PeerBoundaryTests(unittest.TestCase):
    def test_export_and_runtime_require_the_same_halo_peer_identities(self):
        from release_export import developer_id_requirement

        team = "ABCDE12345"
        source_dir = ROOT / "Packages/HaloCore/Sources/HaloCore"
        with tempfile.TemporaryDirectory(prefix="release-peer-contract-") as temporary:
            probe = Path(temporary) / "main.swift"
            executable = probe.with_suffix("")
            probe.write_text(f'''
let policy = PeerSigningPolicy(teamIdentifier: "{team}")!
print(policy.appRequirement)
print(policy.serviceRequirement(.speech))
print(policy.serviceRequirement(.llm))
''')
            subprocess.run([
                "/usr/bin/swiftc", "-DHALO_DISTRIBUTION", "-target", "arm64-apple-macosx26.0",
                str(source_dir / "PeerSigningPolicy.swift"), str(source_dir / "ServiceContract.swift"),
                str(probe), "-o", str(executable),
            ], cwd=ROOT, check=True)
            requirements = subprocess.check_output([executable], text=True).splitlines()
        self.assertEqual(requirements, [developer_id_requirement(team, identifier) for identifier in (
            "io.github.camkeith.halo", "io.github.camkeith.halo.speech", "io.github.camkeith.halo.llm",
        )])

    def test_distribution_module_removes_development_constructors(self):
        from release_preflight import xcode_command

        archive = subprocess.check_output(["make", "-n", "release-lane-archive"], cwd=ROOT, text=True)
        for command in (shlex.split(archive), xcode_command(ROOT / "Halo.xcodeproj", ROOT / "build",
                                                          ROOT / "build/SourcePackages")):
            settings = [argument for argument in command if argument.startswith("OTHER_SWIFT_FLAGS=")]
            self.assertEqual(len(settings), 1)
            self.assertEqual(settings[0].split("=", 1)[1].split()[:2], ["$(inherited)", "-DHALO_DISTRIBUTION"])
            # Both archives leave out MLX's debug checks (speed-up-answers D9).
            self.assertEqual([argument for argument in command if argument.startswith("GCC_PREPROCESSOR_DEFINITIONS")],
                             ["GCC_PREPROCESSOR_DEFINITIONS=$(inherited) NDEBUG=1"])
        scratch = ROOT / "build/release-peer-boundary"
        build = ["swift", "build", "--package-path", "Packages/HaloCore", "--scratch-path", str(scratch),
                 "--configuration", "release", "--jobs", "6", "-Xswiftc", "-DHALO_DISTRIBUTION"]
        subprocess.run(build, cwd=ROOT, check=True)
        # Xcode 27's SwiftPM keeps modules beside its products, older ones in Modules.
        products = Path(subprocess.check_output([*build, "--show-bin-path"], cwd=ROOT, text=True).strip())

        def typecheck(expression):
            return subprocess.run([
                "swiftc", "-typecheck", "-target", "arm64-apple-macosx26.0",
                "-I", str(products), "-I", str(products / "Modules"), "-",
            ], input=("import Foundation\nimport HaloCore\n"
                      "func probe(_ policy: PeerSigningPolicy, _ endpoint: NSXPCListenerEndpoint, "
                      "_ ping: PingResponder) {\n" + expression + "\n}\n"),
                text=True, capture_output=True, cwd=ROOT)

        interface = "{ NSXPCInterface(with: HaloServiceXPC.self) }"
        for expression in (
            "_ = PeerSigningPolicy.distribution()",
            "_ = ServiceClient.embedded(.speech, peerSigning: policy)",
            "_ = SpeechServiceClient.embedded(peerSigning: policy)",
            "_ = LLMServiceClient.embedded(peerSigning: policy)",
            f"ServiceHost.run(kind: .speech, peerSigning: policy, interface: {interface}, makeResponder: {{ $0 }})",
            f"ServiceHost.run(kind: .llm, peerSigning: policy, interface: {interface}, "
            "makeResponderFactory: { ping in { ping } })",
            f"_ = ServiceListenerDelegate(makeResponder: {{ ping }}, peerSigning: policy, makeInterface: {interface})",
        ):
            with self.subTest(allowed=expression):
                result = typecheck(expression)
                self.assertEqual(result.returncode, 0, result.stderr)

        for expression in (
            "_ = ServiceClient.embedded(.speech)",
            "_ = SpeechServiceClient.embedded()",
            "_ = LLMServiceClient.embedded()",
            "_ = ServiceClient.embedded(.speech, peerSigning: nil)",
            "_ = SpeechServiceClient.embedded(peerSigning: nil)",
            "_ = LLMServiceClient.embedded(peerSigning: nil)",
            "_ = ServiceClient(kind: .speech, endpoint: endpoint)",
            "_ = SpeechServiceClient(endpoint: endpoint)",
            "_ = LLMServiceClient(endpoint: endpoint)",
            "ServiceHost.run(kind: .speech)",
            f"ServiceHost.run(kind: .speech, interface: {interface}, makeResponder: {{ $0 }})",
            f"ServiceHost.run(kind: .llm, interface: {interface}, makeResponderFactory: {{ ping in {{ ping }} }})",
            f"ServiceHost.run(kind: .llm, peerSigning: nil, interface: {interface}, "
            "makeResponderFactory: { ping in { ping } })",
            "_ = ServiceListenerDelegate(responder: ping)",
            f"_ = ServiceListenerDelegate(makeResponder: {{ ping }}, makeInterface: {interface})",
            f"_ = ServiceListenerDelegate(makeResponder: {{ ping }}, peerSigning: nil, makeInterface: {interface})",
        ):
            with self.subTest(refused=expression):
                result = typecheck(expression)
                self.assertNotEqual(result.returncode, 0, f"Distribution accepted {expression}")
                self.assertIn("error:", result.stderr)