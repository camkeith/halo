"""Release fixtures, including opt-in sandboxed probes of unsigned products."""

from contextlib import redirect_stderr, redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree
from typing import Any
import zipfile

import release_fixtures
from release_fixtures import suite_problems


ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "Halo.xcodeproj"

# Canonical JSON of the non-Sparkle pins at the reviewed D1 baseline, sorted by identity.
BASELINE_PINS_SHA256 = "5f888f5ba30229828bb4ae5c911b65a6e2da147aa8c2a5568a9c088ecdaa13e3"
SPARKLE_REVISION = "ab7d71291238df6e0492143b120c9b696a35f603"
SPARKLE_LICENSE_SHA256 = "389a4e4e9a32f059775b13a06e25a591445ba229d2838d26dd3e7c0c45127cfe"
RUNTIME = "Sparkle-for-Swift-Package-Manager.zip"
TOOLS = "Sparkle-2.10.1.tar.xz"


class DistributionPinTests(unittest.TestCase):
    def test_only_sparkle_pin_added(self):
        lock = PROJECT / "project.xcworkspace" / "xcshareddata" / "swiftpm" / "Package.resolved"
        pins = json.loads(lock.read_text())["pins"]
        self.assertEqual([pin for pin in pins if pin["identity"] == "sparkle"], [{
            "identity": "sparkle",
            "kind": "remoteSourceControl",
            "location": "https://github.com/sparkle-project/Sparkle",
            "state": {"revision": SPARKLE_REVISION, "version": "2.10.1"},
        }])
        other = sorted((pin for pin in pins if pin["identity"] != "sparkle"), key=lambda pin: pin["identity"])
        canonical = json.dumps(other, sort_keys=True, separators=(",", ":")).encode()
        self.assertEqual(hashlib.sha256(canonical).hexdigest(), BASELINE_PINS_SHA256, "unrelated lock delta")

    def test_resolved_checkout_matches_the_reviewed_revision_and_license(self):
        checkout = ROOT / ".spm" / "checkouts" / "Sparkle"
        self.assertTrue(checkout.is_dir(), "run make resolve SCHEME=Distribution")
        revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=checkout, text=True).strip()
        self.assertEqual(revision, SPARKLE_REVISION)
        self.assertEqual(hashlib.sha256((checkout / "LICENSE").read_bytes()).hexdigest(), SPARKLE_LICENSE_SHA256)

    def test_staged_sparkle_assets_match_reviewed_hashes_and_licenses(self):
        staged = ROOT / "build" / "release-pins"
        for name, expected in (
            (RUNTIME, "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"),
            (TOOLS, "1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27"),
        ):
            with self.subTest(asset=name):
                path = staged / name
                self.assertTrue(path.is_file(), f"stage {name} from D1's release under {staged}")
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), expected, name)
                if name == RUNTIME:
                    with zipfile.ZipFile(path) as archive:
                        license_bytes = archive.read("LICENSE")
                else:
                    with tarfile.open(path, "r:xz") as archive:
                        entry = archive.extractfile("./LICENSE")
                        if entry is None:
                            self.fail(f"missing regular LICENSE in {name}")
                        with entry:
                            license_bytes = entry.read()
                self.assertEqual(hashlib.sha256(license_bytes).hexdigest(), SPARKLE_LICENSE_SHA256, name)


class DistributionGraphTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        project = json.loads(subprocess.check_output([
            "/usr/bin/plutil", "-convert", "json", "-o", "-", PROJECT / "project.pbxproj",
        ]))
        cls.objects = project["objects"]
        cls.project = cls.objects[project["rootObject"]]

    def scheme(self, name):
        path = PROJECT / "xcshareddata" / "xcschemes" / f"{name}.xcscheme"
        self.assertTrue(path.is_file(), f"missing generated {name} scheme; run make generate")
        return ElementTree.parse(path).getroot()

    def test_distribution_archives_only_the_shipping_app(self):
        scheme = self.scheme("Distribution")
        self.assertEqual(scheme.find("ArchiveAction").get("buildConfiguration"), "Distribution")
        entries = scheme.findall("./BuildAction/BuildActionEntries/BuildActionEntry")
        refs = [entry.find("BuildableReference") for entry in entries if entry.get("buildForArchiving") == "YES"]
        self.assertEqual(len(refs), 1)
        ref = refs[0]
        self.assertEqual(ref.get("ReferencedContainer"), "container:Halo.xcodeproj")
        app = self.objects[ref.get("BlueprintIdentifier")]
        self.assertEqual(app["isa"], "PBXNativeTarget")
        self.assertEqual(app["productType"], "com.apple.product-type.application")
        self.assertEqual(app["name"], "HaloDistribution")
        self.assertEqual(ref.get("BuildableName"), "Halo.app")
        self.assertEqual(self.objects[app["productReference"]]["path"], "Halo.app")

        def settings(owner):
            configs = self.objects[owner["buildConfigurationList"]]["buildConfigurations"]
            return next(self.objects[key]["buildSettings"] for key in configs
                        if self.objects[key]["name"] == "Distribution")

        condition = "SWIFT_ACTIVE_COMPILATION_CONDITIONS"
        inherited = settings(self.project).get(condition, "")
        active = settings(app).get(condition, "$(inherited)").replace("$(inherited)", inherited)
        self.assertIn("HALO_DISTRIBUTION", active.split())
        self.assertFalse(scheme.findall("./TestAction/Testables/TestableReference"))
        self.assertEqual(self.scheme("Halo").find("ArchiveAction").get("buildConfiguration"), "Release")

    def test_only_shipping_app_links_and_embeds_sparkle(self):
        def is_sparkle(product_id):
            return self.objects.get(product_id, {}).get("productName") == "Sparkle"

        links, embeds, declares = [], [], []
        for target in self.objects.values():
            if target["isa"] != "PBXNativeTarget":
                continue
            if any(is_sparkle(key) for key in target.get("packageProductDependencies", [])):
                declares.append(target["name"])
            for key in target["buildPhases"]:
                phase = self.objects[key]
                for file_id in phase.get("files", []):
                    build_file = self.objects[file_id]
                    if not is_sparkle(build_file.get("productRef")):
                        continue
                    if phase["isa"] == "PBXFrameworksBuildPhase":
                        links.append(target["name"])
                    if phase["isa"] == "PBXCopyFilesBuildPhase":
                        self.assertEqual(str(phase["dstSubfolderSpec"]), "10")  # Frameworks
                        embeds.append(target["name"])
        self.assertEqual(declares, ["HaloDistribution"])
        self.assertEqual(links, ["HaloDistribution"])
        # Xcode embeds linked binary SwiftPM frameworks. XcodeGen's explicit copy phase
        # instead tries to copy a nonexistent bare product named Sparkle during archive.
        self.assertEqual(embeds, [])

    def test_only_distribution_copies_the_pinned_sparkle_license(self):
        notice = ROOT / "docs/third-party/Sparkle-LICENSE.txt"
        targets = []
        for target in self.objects.values():
            if target["isa"] != "PBXNativeTarget":
                continue
            for key in target["buildPhases"]:
                phase = self.objects[key]
                if phase["isa"] != "PBXResourcesBuildPhase":
                    continue
                for file_id in phase.get("files", []):
                    reference = self.objects[self.objects[file_id]["fileRef"]]
                    if Path(reference.get("path", "")).name == notice.name:
                        targets.append(target["name"])
        self.assertEqual(targets, ["HaloDistribution"])
        self.assertEqual(hashlib.sha256(notice.read_bytes()).hexdigest(), SPARKLE_LICENSE_SHA256)

    def test_peer_admission_sources_compile_in_the_halo_test_host(self):
        host_tests = next(target for target in self.objects.values()
                          if target["isa"] == "PBXNativeTarget" and target["name"] == "HaloAppTests")
        sources = next(self.objects[key] for key in host_tests["buildPhases"]
                       if self.objects[key]["isa"] == "PBXSourcesBuildPhase")
        filenames = {Path(self.objects[self.objects[key]["fileRef"]]["path"]).name
                     for key in sources.get("files", [])}
        self.assertLessEqual({"PeerSigningPolicyTests.swift", "SpeechServiceClientTests.swift",
                              "LLMServiceClientTests.swift"}, filenames)
        configs = self.objects[host_tests["buildConfigurationList"]]["buildConfigurations"]
        debug = next(self.objects[key]["buildSettings"] for key in configs if self.objects[key]["name"] == "Debug")
        self.assertEqual(debug["TEST_HOST"], "$(BUILT_PRODUCTS_DIR)/Halo.app/Contents/MacOS/Halo")

    def test_resolve_accepts_distribution_without_changing_default(self):
        for override, scheme in [("", "Halo"), ("SCHEME=Distribution", "Distribution")]:
            with self.subTest(scheme=scheme):
                command = ["make", "-n", "resolve"] + ([override] if override else [])
                recipe = subprocess.check_output(command, cwd=ROOT, text=True)
                arguments = shlex.split(recipe)
                self.assertEqual(arguments[arguments.index("-scheme") + 1], scheme)
                if scheme == "Distribution":
                    self.assertEqual(arguments[arguments.index("-packageAuthorizationProvider") + 1], "netrc")
                else:
                    self.assertNotIn("-packageAuthorizationProvider", arguments)


class FixtureGateTests(unittest.TestCase):
    def test_unknown_suite(self):
        self.assertEqual(suite_problems("not-a-suite", {}), ["unknown suite: not-a-suite"])

    def test_missing_case(self):
        problems = suite_problems("harness", {})
        self.assertIn(f"{self.id()}: missing", problems)

    def test_skipped_case(self):
        case = self.id()
        self.assertIn(f"{case}: skipped", suite_problems("harness", {case: "skipped"}))

    def test_failed_case(self):
        case = self.id()
        self.assertIn(f"{case}: failed", suite_problems("harness", {case: "failed"}))

    def test_complete_passing_suite(self):
        results = dict.fromkeys(release_fixtures.SUITES["harness"], "passed")
        self.assertEqual(suite_problems("harness", results), [])

    def test_pr_runs_only_the_selected_headless_release_suites_after_bootstrap(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text().splitlines()
        bootstrap = workflow.index("      - run: make bootstrap")
        self.assertIn("      - run: make release-fixtures-ci", workflow[bootstrap + 1:])
        recipe = subprocess.check_output(["/usr/bin/make", "-n", "release-fixtures-ci"], cwd=ROOT, text=True)
        suites = [shlex.split(line)[-1] for line in recipe.splitlines() if "Scripts/release_fixtures.py" in line]
        self.assertEqual(suites, ["harness", "distribution-graph", "lane-policy", "location-confinement", "keychain"])


class HostedPeerGateTests(unittest.TestCase):
    def test_package_peer_command_uses_a_network_fence_and_disables_resolution(self):
        run = subprocess.run

        def probe_network(command, **kwargs):
            self.assertTrue(kwargs["check"])
            self.assertEqual(command[:2], ["/usr/bin/sandbox-exec", "-p"])
            self.assertIn("--disable-automatic-resolution", command[3:])
            # Exercise the actual fence, with no external network or Swift build in PR CI.
            probe = (
                "import socket\n"
                "with socket.socket() as listener:\n"
                "    try:\n"
                "        listener.bind(('127.0.0.1', 0))\n"
                "    except PermissionError:\n"
                "        pass\n"
                "    else:\n"
                "        raise AssertionError('peer subprocess: network allowed')\n"
            )
            run([*command[:3], "/usr/bin/python3", "-I", "-B", "-c", probe], check=True)
            Path(command[command.index("--event-stream-output-path") + 1]).touch()

        with patch.object(release_fixtures.subprocess, "run", side_effect=probe_network) as launch:
            self.assertEqual(release_fixtures.run_peers(), {})
        launch.assert_called_once()

    def test_peer_gate_requires_guard_admission_and_cleanup_cases(self):
        cases = {
            "LLMServiceResponderTests/firstActivationWaitsForAppliedGuard(retire:)",
            "LLMServiceResponderTests/closingAnUnrelatedConnectionDoesNotReleaseTheGuard()",
            "LLMServiceResponderTests/refusedPeerCannotReleaseTheGuard()",
            "GPUGateTests/replacementHoldSurvivesOldOwnerTeardown()",
            "GPUGateTests/replacementHoldIgnoresItsOwnStaleRelease()",
            "GPUGateTests/aDifferentConnectionCannotRenewAnExpiredHold()",
        }
        expected = {f"HaloLLMEngineTests.{case}" for case in cases}
        self.assertLessEqual(expected, set(release_fixtures.SUITES["peers"]))
        report = self.passing_report()
        result = release_fixtures.complete_hosted_report(json.dumps(report))
        self.assertLessEqual(expected, {case for case, state in result.items() if state == "passed"})
        engine = next(bundle for bundle in report["testNodes"][0]["children"]
                      if bundle["name"] == "HaloLLMEngineTests")
        admission = next(case for suite in engine["children"] for case in suite["children"]
                         if "firstActivationWaitsForAppliedGuard" in case["nodeIdentifier"])
        admission["children"].pop()
        with self.assertRaisesRegex(ValueError, "missing passing cases or arguments"):
            release_fixtures.complete_hosted_report(json.dumps(report))

    def passing_report(self):
        cases = [{"nodeType": "Test Case", "nodeIdentifier": case, "result": "Passed", "children": [
            {"nodeType": "Arguments", "name": arm, "result": "Passed"} for arm in ("true", "false")
        ] if "checkOnClient:" in case else []} for case in release_fixtures.HOSTED_PEER_CASES]
        bundle = {"name": "HaloAppTests", "nodeType": "Unit test bundle", "children": [{"children": cases}]}
        engine_cases = [{"nodeType": "Test Case", "nodeIdentifier": case, "result": "Passed", "children": [
            {"nodeType": "Arguments", "name": arm, "result": "Passed"} for arm in ("false", "true")
        ] if "(retire:)" in case else []} for case in release_fixtures.ENGINE_PEER_CASES]
        engine = {"name": "HaloLLMEngineTests", "nodeType": "Unit test bundle",
                  "children": [{"children": engine_cases}]}
        return {"testNodes": [{"children": [bundle, engine]}]}

    def products(self, stage):
        products = stage / "DerivedData/Build/Products"
        app = products / "Debug/Halo.app"
        bundle = app / "Contents/PlugIns/HaloAppTests.xctest"
        host_file = app / "Contents/MacOS/Halo"
        test_file = bundle / "Contents/MacOS/HaloAppTests"
        engine_file = products / "Debug/HaloLLMEngineTests.xctest/Contents/MacOS/HaloLLMEngineTests"
        for file in (host_file, test_file, engine_file):
            file.parent.mkdir(parents=True)
            file.write_bytes(file.name.encode())
        plan = products / "Halo_macosx26.0-arm64.xctestrun"
        plan.write_bytes(plistlib.dumps({
            "__xctestrun_metadata__": {"FormatVersion": 1},
            "HaloAppTests": {"BlueprintName": "HaloAppTests", "IsAppHostedTestBundle": True,
                             "TestHostPath": "__TESTROOT__/Debug/Halo.app",
                             "TestBundlePath": "__TESTHOST__/Contents/PlugIns/HaloAppTests.xctest"},
            "HaloLLMEngineTests": {"BlueprintName": "HaloLLMEngineTests",
                                   "TestHostPath": "__PLATFORMS__/MacOSX.platform/Developer/Library/Xcode/Agents/xctest",
                                   "TestBundlePath": "__TESTROOT__/Debug/HaloLLMEngineTests.xctest"},
        }))
        compiler = stage / "DerivedData/mlx-Debug-build-for-testing.json"
        compiler.write_bytes(b"verified compiler evidence")
        return plan, host_file, test_file, engine_file, compiler

    def test_package_success_cannot_substitute_for_a_hosted_peer_run(self):
        package_results = {case: "passed" for case in release_fixtures.SUITES["peers"]
                           if case.startswith("HaloCoreTests.")}
        with patch.object(release_fixtures, "run_peers", return_value=package_results) as package, \
             patch.dict(os.environ, {"PEER_HOSTED_XCRESULT": ""}), \
             redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()) as stderr:
            self.assertEqual(release_fixtures.main("peers"), 1)
        package.assert_not_called()
        self.assertIn("PEER_HOSTED_XCRESULT", stderr.getvalue())

    def test_hosted_receipt_binds_commit_and_result(self):
        commit = "a" * 40
        with tempfile.TemporaryDirectory() as folder:
            stage = Path(folder)
            result = stage / "Stale.xcresult"
            result.mkdir()
            info = result / "Info.plist"
            info.write_bytes(b"result one")
            receipt = result.with_suffix(".peer-receipt.json")
            receipt.write_text(json.dumps({"commit": commit, "result_sha256": "0" * 64}))
            with patch.object(release_fixtures, "clean_source", return_value="b" * 40), \
                 patch.dict(os.environ, {"PEER_HOSTED_XCRESULT": str(result)}), \
                 patch.object(release_fixtures.subprocess, "check_output", return_value='{"testNodes": []}'), \
                 patch.object(release_fixtures, "run_peers") as package, \
                 redirect_stderr(io.StringIO()) as stderr:
                self.assertEqual(release_fixtures.main("peers"), 1)
                package.assert_not_called()
            self.assertIn("hosted peer result is not for the current commit", stderr.getvalue())
            self.products(stage)
            (stage / "build-receipt.json").write_text(json.dumps({
                "commit": commit, "products": release_fixtures.hosted_products(stage),
            }))
            report = json.dumps(self.passing_report())
            result = stage / "Fresh.xcresult"
            receipt = release_fixtures.hosted_receipt_path(result)
            info = result / "Info.plist"

            def write_result(*args, **kwargs):
                result.mkdir()
                info.write_bytes(b"result two")

            with patch.object(release_fixtures, "clean_source", return_value=commit), \
                 patch.object(release_fixtures, "hosted_report", return_value=report), \
                 patch.object(release_fixtures.subprocess, "run", side_effect=write_result) as hosted:
                release_fixtures.run_hosted(result)
                command = hosted.call_args.args[0]
                self.assertIn("test-without-building", command)
                self.assertEqual(command[command.index("-xctestrun") + 1],
                                 str(stage / "DerivedData/Build/Products/Halo_macosx26.0-arm64.xctestrun"))
                self.assertEqual(set(release_fixtures.verify_hosted(result).values()), {"passed"})
                saved = receipt.read_bytes()
                with self.assertRaisesRegex(ValueError, "unused result path"):
                    release_fixtures.run_hosted(result)
                hosted.assert_called_once()
                self.assertEqual(receipt.read_bytes(), saved)
                info.write_bytes(b"result one")
                with self.assertRaisesRegex(ValueError, "does not match its receipt"):
                    release_fixtures.verify_hosted(result)

    def test_fresh_hosted_result_cannot_relabel_stale_products(self):
        old_commit = "a" * 40
        new_commit = "b" * 40
        with tempfile.TemporaryDirectory() as folder:
            stage = Path(folder)
            result = stage / "Test.xcresult"
            (stage / "build-receipt.json").write_text(json.dumps({"commit": old_commit}))
            report = json.dumps(self.passing_report())

            def write_result(*args, **kwargs):
                result.mkdir()
                (result / "Info.plist").write_bytes(b"fresh result from old products")

            with patch.object(release_fixtures, "clean_source", return_value=new_commit), \
                 patch.object(release_fixtures, "hosted_report", return_value=report), \
                 patch.object(release_fixtures.subprocess, "run", side_effect=write_result) as hosted:
                with self.assertRaisesRegex(ValueError, "hosted peer build is not for the current commit"):
                    release_fixtures.run_hosted(result)
                hosted.assert_not_called()
                self.assertFalse(release_fixtures.hosted_receipt_path(result).exists())

    def test_build_receipt_fingerprints_the_plan_host_and_test_bundle(self):
        commit = "a" * 40
        with tempfile.TemporaryDirectory() as folder:
            stage = Path(folder) / "fresh"
            files = []

            def fake_build(command, **kwargs):
                if "build-for-testing" in command:
                    self.assertFalse((stage / "DerivedData").exists())
                    files.extend(self.products(stage))

            with patch.object(release_fixtures, "clean_source", return_value=commit), \
                 patch.object(release_fixtures.subprocess, "run", side_effect=fake_build):
                release_fixtures.build_hosted(stage)
                bound = release_fixtures.verify_hosted_build(stage, commit)
                self.assertEqual(bound[0], files[0])
                with self.assertRaises(FileExistsError):
                    release_fixtures.build_hosted(stage)
                for file in files:
                    with self.subTest(file=file.name):
                        original = file.read_bytes()
                        file.write_bytes(original + b"\n")
                        with self.assertRaisesRegex(ValueError, "products do not match"):
                            release_fixtures.verify_hosted_build(stage, commit)
                        file.write_bytes(original)

                result = stage / "Changed.xcresult"

                def change_product(*args, **kwargs):
                    files[-1].write_bytes(b"changed during test")
                    result.mkdir()
                    (result / "Info.plist").write_bytes(b"new result")

                with patch.object(release_fixtures.subprocess, "run", side_effect=change_product), \
                     patch.object(release_fixtures, "hosted_report") as report:
                    with self.assertRaisesRegex(ValueError, "products do not match"):
                        release_fixtures.run_hosted(result)
                    report.assert_not_called()
                self.assertFalse(release_fixtures.hosted_receipt_path(result).exists())

    def test_package_result_requires_each_argument(self):
        identifier = "HaloCoreTests.PeerSigningPolicyTests/refusesUntrustedPingPeer(checkOnClient:)"
        test_id = identifier + "/PeerSigningPolicyTests.swift:9:6"

        def event(kind, **payload):
            return {"kind": "event", "version": 0, "payload": {"kind": kind, "testID": test_id, **payload}}

        arms = [event("testCaseEnded", _testCase={"displayName": value}) for value in ("true", "false")]
        end = event("testEnded", messages=[{"symbol": "pass"}])
        self.assertEqual(release_fixtures.package_peer_statuses([*arms, end]), {identifier: "passed"})
        for invalid in (arms[:1], arms[:1] * 2, [*arms, event("issueRecorded")], [*arms, end]):
            with self.subTest(invalid=invalid):
                self.assertEqual(release_fixtures.package_peer_statuses([*invalid, end]), {identifier: "failed"})

    def test_hosted_result_requires_each_case_to_pass(self):
        identifiers = release_fixtures.HOSTED_PEER_CASES
        cases: list[dict[str, Any]] = [
            {"nodeType": "Test Case", "nodeIdentifier": case, "result": "Passed", "children": [
                {"nodeType": "Arguments", "name": value, "result": "Passed"} for value in ("true", "false")
            ] if "checkOnClient:" in case else []} for case in identifiers
        ]
        bundle = {"name": "HaloAppTests", "nodeType": "Unit test bundle", "children": [{"children": cases}]}
        report = self.passing_report()
        report["testNodes"][0]["children"][0] = bundle
        package_results = {case: "passed" for case in release_fixtures.SUITES["peers"]
                           if case.startswith("HaloCoreTests.")}

        def problems():
            return suite_problems("peers", {**package_results, **release_fixtures.hosted_peer_statuses(report)})

        self.assertEqual(problems(), [])
        arms = cases[0]["children"]
        for invalid in ([], arms[:1], arms[:1] * 2, [arms[0], {**arms[1], "result": "Skipped"}],
                        [arms[0], {**arms[1], "result": "Failed"}]):
            with self.subTest(invalid=invalid):
                cases[0]["children"] = invalid
                self.assertEqual(problems(), [f"HaloAppTests.{identifiers[0]}: failed"])
        cases[0]["children"] = arms
        cases.append(cases[0].copy())
        self.assertEqual(problems(), [f"HaloAppTests.{identifiers[0]}: failed"])
        cases.pop()
        cases.pop(0)
        self.assertEqual(problems(), [f"HaloAppTests.{identifiers[0]}: missing"])
        bundle["name"] = "HaloCoreTests"
        self.assertEqual(problems(), [f"HaloAppTests.{case}: missing" for case in identifiers])


class HostedLocationGateTests(unittest.TestCase):
    @staticmethod
    def report():
        suites = {
            "DistributionLaunchTests": {
                "liveShippingProviderRemainsUnavailable()": (),
                "startsWithAnOpenCommittedWriter()": (),
                "deniesStartupWithoutCommittedWriter(denial:)": ("denial: .lockedKeys", ".missingReceipt"),
            },
            "ShippingLocationTests": {
                "deniesStartupBeforeStoreAdmission(denial:)": (".peerPolicy", ".privateContainer", ".modelRoot"),
            },
            "ReleaseTestHostStartupTests": {"hostedLaunchDoesNotStartLiveWork()": ()},
        }
        children = []
        for suite, methods in suites.items():
            children.append({"children": [
                {"nodeType": "Test Case", "nodeIdentifier": f"{suite}/{method}", "result": "Passed", "children": [
                    {"nodeType": "Arguments", "name": value, "result": "Passed"} for value in arguments
                ]}
                for method, arguments in methods.items()
            ]})
        app = {"name": "HaloAppTests", "nodeType": "Unit test bundle", "children": children}
        return {"testNodes": [{"children": [app]}]}

    def test_requires_each_location_case_and_argument(self):
        report = self.report()

        def problems():
            statuses = release_fixtures.hosted_location_statuses(report)
            return suite_problems("location", statuses)

        self.assertEqual(problems(), [])
        app = report["testNodes"][0]["children"][0]
        for suite in app["children"]:
            for case in tuple(suite["children"]):
                key = f"HaloAppTests.{case['nodeIdentifier']}"
                suite["children"].remove(case)
                self.assertEqual(problems(), [f"{key}: missing"])
                suite["children"].extend([case, case])
                self.assertEqual(problems(), [f"{key}: failed"])
                suite["children"].pop()
                case["result"] = "Skipped"
                self.assertEqual(problems(), [f"{key}: failed"])
                case["result"] = "Passed"
                arms = case["children"]
                if arms:
                    for invalid in (
                        arms[:-1],
                        [*arms[:-1], arms[0]],
                        [*arms[:-1], {**arms[-1], "name": "unexpected"}],
                        [*arms[:-1], {**arms[-1], "result": "Skipped"}],
                        [*arms[:-1], {**arms[-1], "result": "Failed"}],
                    ):
                        case["children"] = invalid
                        self.assertEqual(problems(), [f"{key}: failed"])
                    case["children"] = arms
        app["name"] = "HaloLLMEngineTests"
        self.assertEqual(len(problems()), len(release_fixtures.HOSTED_LOCATION_CASES))

    def test_runs_exact_selection_from_a_verified_build(self):
        with tempfile.TemporaryDirectory() as folder:
            stage = Path(folder)
            result = stage / "Location.xcresult"
            plan = stage / "DerivedData/Build/Products/Halo_macosx26.0-arm64.xctestrun"
            with patch.dict(os.environ, {"LOCATION_HOSTED_XCRESULT": str(result), "XCODE_XCCONFIG_FILE": ""}), \
                 patch.object(release_fixtures, "clean_source", return_value="test-commit") as source, \
                 patch.object(release_fixtures, "verify_hosted_build", return_value=(plan, "digest")) as build, \
                 patch.object(release_fixtures.subprocess, "run") as hosted, \
                 patch.object(release_fixtures, "hosted_report", return_value=json.dumps(self.report())) as read, \
                 redirect_stdout(io.StringIO()):
                self.assertEqual(release_fixtures.main("location"), 0)
                self.assertEqual(source.call_count, 2)
                self.assertEqual([call.args for call in build.call_args_list], [(stage, "test-commit")] * 2)
                hosted.assert_called_once()
                command = hosted.call_args.args[0]
                self.assertIn("/tmp/halo-hermes-snapshots.lock", command)
                self.assertIn("test-without-building", command)
                self.assertEqual(command[command.index("-xctestrun") + 1], str(plan))
                self.assertEqual(command[command.index("-resultBundlePath") + 1], str(result))
                self.assertEqual([option for option in command if option.startswith("-only-testing:")], [
                    "-only-testing:HaloAppTests/DistributionLaunchTests",
                    "-only-testing:HaloAppTests/ShippingLocationTests",
                    "-only-testing:HaloAppTests/ReleaseTestHostStartupTests",
                ])
                self.assertTrue(hosted.call_args.kwargs["check"])
                read.assert_called_once_with(result)

    def test_refuses_missing_stale_or_changed_hosted_evidence(self):
        with tempfile.TemporaryDirectory() as folder:
            stage = Path(folder)
            result = stage / "Location.xcresult"
            with patch.dict(os.environ, {"LOCATION_HOSTED_XCRESULT": "", "XCODE_XCCONFIG_FILE": ""}), \
                 patch.object(release_fixtures.subprocess, "run") as hosted, \
                 patch.object(release_fixtures, "hosted_report") as report:
                with self.assertRaisesRegex(ValueError, "set LOCATION_HOSTED_XCRESULT"):
                    release_fixtures.run_location()
                os.environ["LOCATION_HOSTED_XCRESULT"] = str(stage / "Location.json")
                with self.assertRaisesRegex(ValueError, "unused .xcresult"):
                    release_fixtures.run_location()
                os.environ["LOCATION_HOSTED_XCRESULT"] = str(result)
                result.mkdir()
                with self.assertRaisesRegex(ValueError, "unused .xcresult"):
                    release_fixtures.run_location()
                result.rmdir()
                result.symlink_to(stage / "missing")
                with self.assertRaisesRegex(ValueError, "unused .xcresult"):
                    release_fixtures.run_location()
                result.unlink()
                with patch.object(release_fixtures, "clean_source", return_value="test-commit"):
                    with self.assertRaisesRegex(ValueError, "missing hosted peer build receipt"):
                        release_fixtures.run_location()
                    (stage / "build-receipt.json").write_text(json.dumps({"commit": "other-commit"}))
                    with self.assertRaisesRegex(ValueError, "not for the current commit"):
                        release_fixtures.run_location()
                hosted.assert_not_called()
                plan = stage / "Plan.xctestrun"
                with patch.object(release_fixtures, "clean_source", return_value="test-commit"), \
                     patch.object(release_fixtures, "verify_hosted_build", side_effect=[(plan, "before"), (plan, "after")]):
                    with self.assertRaisesRegex(ValueError, "changed during the hosted location run"):
                        release_fixtures.run_location()
                with patch.object(release_fixtures, "clean_source", side_effect=["test-commit", "other-commit"]), \
                     patch.object(release_fixtures, "verify_hosted_build", return_value=(plan, "digest")):
                    with self.assertRaisesRegex(ValueError, "changed during the hosted location run"):
                        release_fixtures.run_location()
                self.assertEqual(hosted.call_count, 2)
                report.assert_not_called()


class LanePolicyTests(unittest.TestCase):
    def fixture(self, lane):
        production_id = "io.github.camkeith.halo"
        identifier = production_id + (".dev" if lane == "Debug" else "")
        metadata = {
            name: {
                "CFBundleIdentifier": identifier + suffix,
                "CFBundleShortVersionString": "0.1.0",
                "CFBundleVersion": "1",
                "LSMinimumSystemVersion": "26.0",
            }
            for name, suffix in (("Halo", ""), ("HaloSpeech", ".speech"), ("HaloLLM", ".llm"))
        }
        metadata["Halo"]["NSMicrophoneUsageDescription"] = "Fixture purpose string"
        nested = {"Contents/XPCServices/HaloSpeech.xpc", "Contents/XPCServices/HaloLLM.xpc"}
        images = {
            "Halo": ([], ""), "HaloSpeech": ([], ""), "HaloLLM": ([], ""),
        }
        framework = "Contents/Frameworks/Sparkle.framework"
        if lane == "Distribution":
            nested.update({framework, f"{framework}/Versions/B/Updater.app",
                           f"{framework}/Versions/B/XPCServices/Installer.xpc",
                           f"{framework}/Versions/B/XPCServices/Downloader.xpc"})
            images["Halo"] = (["@rpath/Sparkle.framework/Versions/B/Sparkle"], "")
            for name in ("Sparkle", "Autoupdate", "Updater.app/Contents/MacOS/Updater",
                         "XPCServices/Installer.xpc/Contents/MacOS/Installer",
                         "XPCServices/Downloader.xpc/Contents/MacOS/Downloader"):
                images[f"{framework}/Versions/B/{name}"] = ([], "")
        elif lane == "Debug":
            images["Halo.debug.dylib"] = ([], "XCTestConfigurationFilePath\n-HaloSnapshotWindows")
            images["HaloLLM"] = ([], "-HaloGateCatalog")
        else:
            images["Halo"] = ([], "XCTestConfigurationFilePath")
        return metadata, nested, images

    def problems(self, lane, fixture):
        from release_lanes import lane_problems

        return lane_problems(lane, *fixture)

    def test_one_developer_id_signing_and_notarizing_path(self):
        """Design D10: Scripts/release-local.sh signs the app, release_package.py notarizes, staples and signs the DMG."""
        sources = [ROOT / "Makefile", *(ROOT / ".github/workflows").glob("*.yml"),
                   *(path for path in (ROOT / "Scripts").iterdir()
                     if path.suffix in {".py", ".sh"} and not path.name.startswith("test_"))]
        # Arguments as shell words or Python literals.
        for pattern, owners in (
            (r'notarytool"?,? "?submit\b', ["release_package.py"]),
            (r'stapler"?,? "?staple\b', ["release_package.py"]),
            (r"--options[ =]runtime", ["release-local.sh"]),
        ):
            with self.subTest(pattern=pattern):
                self.assertEqual([path.name for path in sources if re.search(pattern, path.read_text())], owners)

    def test_three_clean_lanes(self):
        for lane in ("Debug", "Release", "Distribution"):
            with self.subTest(lane=lane):
                self.assertEqual(self.problems(lane, self.fixture(lane)), [])

    def test_distribution_rejects_xctest_environment_path(self):
        fixture = self.fixture("Distribution")
        links, _ = fixture[2]["Halo"]
        fixture[2]["Halo"] = (links, "XCTestConfigurationFilePath")
        self.assertIn("Halo: compiled XCTestConfigurationFilePath", self.problems("Distribution", fixture))

    def test_development_retains_xctest_environment_path(self):
        fixture = self.fixture("Release")
        fixture[2]["Halo"] = ([], "")
        self.assertIn("Halo: missing XCTestConfigurationFilePath", self.problems("Release", fixture))

    def test_rejects_service_link_and_nested_test_bundle(self):
        fixture = self.fixture("Debug")
        nested_test = "Contents/XPCServices/HaloLLM.xpc/Contents/PlugIns/HaloTests.xctest"
        fixture[1].add(nested_test)
        image = "Contents/XPCServices/HaloLLM.xpc/Contents/MacOS/HaloLLM.debug.dylib"
        fixture[2][image] = (["@rpath/Sparkle.framework/Versions/B/Sparkle"], "")
        problems = self.problems("Debug", fixture)
        self.assertIn(f"{image}: unexpected Sparkle linkage", problems)
        self.assertIn(f"{nested_test}: unexpected test bundle", problems)

    def test_plain_lanes_reject_test_runtime_linkage(self):
        for lane in ("Debug", "Release", "Distribution"):
            for link in (
                "@rpath/XCTest.framework/Versions/A/XCTest",
                "@rpath/libXCTestSwiftSupport.dylib",
                "@rpath/Testing.framework/Versions/A/Testing",
            ):
                with self.subTest(lane=lane, link=link):
                    fixture = self.fixture(lane)
                    links, markers = fixture[2]["Halo"]
                    fixture[2]["Halo"] = ([*links, link], markers)
                    self.assertIn(f"Halo: unexpected test runtime linkage: {link}", self.problems(lane, fixture))

    def test_requires_distribution_link_and_helpers(self):
        fixture = self.fixture("Distribution")
        fixture[2]["Halo"] = ([], "")
        helper = "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc"
        fixture[1].remove(helper)
        self.assertIn("Halo: missing Sparkle linkage", self.problems("Distribution", fixture))
        self.assertIn(f"{helper}: missing bundle", self.problems("Distribution", fixture))

    def test_plain_lanes_reject_unlinked_test_runtime_images(self):
        for lane in ("Debug", "Release", "Distribution"):
            for library in ("libXCTestBundleInject.dylib", "libXCTestSwiftSupport.dylib"):
                with self.subTest(lane=lane, library=library):
                    fixture = self.fixture(lane)
                    image = f"Contents/Frameworks/{library}"
                    fixture[2][image] = ([], "")
                    self.assertIn(f"{image}: unexpected test runtime image", self.problems(lane, fixture))

    def test_rejects_debug_entry_points_and_update_metadata(self):
        fixture = self.fixture("Release")
        fixture[0]["Halo"]["SUFeedURL"] = "https://example.invalid/appcast.xml"
        fixture[2]["HaloLLM"] = ([], "-HaloGateCatalog")
        problems = self.problems("Release", fixture)
        self.assertIn("Halo: unexpected SUFeedURL", problems)
        self.assertIn("HaloLLM: compiled -HaloGateCatalog", problems)


class LocationConfinementTests(unittest.TestCase):
    def test_xcodegen_product_alias_is_retained_for_lint(self):
        with tempfile.TemporaryDirectory() as temporary:
            spec = Path(temporary) / "project.yml"
            spec.write_text(
                "name: Fixture\n"
                "packages:\n  Libraries:\n    path: Libraries\n"
                "targets:\n  Speech:\n    type: xpc-service\n    platform: macOS\n"
                "    dependencies:\n      - package: Libraries\n        product: HaloData\n",
                encoding="utf-8",
            )
            result = subprocess.run([
                "/usr/bin/python3", "-I", ROOT / "Scripts/release_storage_lint.py", spec,
            ], capture_output=True, text=True)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("Speech: HaloData dependency", result.stderr)

    def lint_project(self, targets):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "App.entitlements").write_bytes(plistlib.dumps({
                "keychain-access-groups": ["TESTTEAM.io.github.camkeith.halo"],
            }))
            (root / "Service.entitlements").write_bytes(plistlib.dumps({
                "keychain-access-groups": ["TESTTEAM.io.github.camkeith.halo"],
            }))
            (root / "Models.entitlements").write_bytes(plistlib.dumps({
                "com.apple.security.application-groups": ["group.example.models"],
            }))
            spec = root / "project.json"
            spec.write_text(json.dumps({"targets": targets}), encoding="utf-8")
            return subprocess.run([
                "/usr/bin/python3", "-I", ROOT / "Scripts/release_storage_lint.py", spec,
            ], capture_output=True, text=True)

    def test_app_only_library_key_and_service_model_group_are_allowed(self):
        result = self.lint_project({
            "Halo": {"type": "application", "dependencies": [{"package": "HaloData"}],
                     "settings": {"base": {"CODE_SIGN_ENTITLEMENTS": "App.entitlements"}}},
            "Speech": {"type": "xpc-service",
                       "settings": {"base": {"CODE_SIGN_ENTITLEMENTS": "Models.entitlements"}}},
        })
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_service_cannot_receive_a_keychain_group(self):
        for settings in (
            {"settings": {"base": {"CODE_SIGN_ENTITLEMENTS": "Service.entitlements"}}},
            {"settings": {"configs": {"Distribution": {"CODE_SIGN_ENTITLEMENTS": "Service.entitlements"}}}},
            {"entitlements": {"path": "Generated.entitlements", "properties": {
                "keychain-access-groups": ["$(AppIdentifierPrefix)io.github.camkeith.halo"],
            }}},
        ):
            with self.subTest(settings=settings):
                result = self.lint_project({"LLM": {"type": "xpc-service", **settings}})
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("LLM: keychain-access-groups", result.stderr)

    def test_service_cannot_depend_on_halo_data(self):
        for dependency in ({"package": "HaloData"}, {"package": "Libraries", "product": "HaloData"}):
            with self.subTest(dependency=dependency):
                result = self.lint_project({
                    "LLM": {"type": "xpc-service", "dependencies": [dependency]},
                })
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("LLM: HaloData dependency", result.stderr)

    def test_unreadable_service_entitlements_fail_closed(self):
        result = self.lint_project({"Speech": {"type": "xpc-service",
            "settings": {"base": {"CODE_SIGN_ENTITLEMENTS": "Missing.entitlements"}},
        }})
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("Speech: cannot inspect entitlements", result.stderr)


class ReleaseStagePinsTests(unittest.TestCase):
    def setUp(self):
        build = ROOT / "build"
        build.mkdir(exist_ok=True)
        directory = tempfile.TemporaryDirectory(dir=build)
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.destination = self.root / "release-pins" / "input.zip"
        self.url = "https://example.invalid/input.zip"
        self.checksum = hashlib.sha256(b"reviewed bytes").hexdigest()

    def test_downloads_then_reuses_a_verified_archive(self):
        from release_stage_pins import stage_asset

        calls = []

        def download(url, output):
            calls.append(url)
            self.assertFalse(self.destination.exists())
            output.write(b"reviewed bytes")

        for _ in range(2):
            stage_asset(self.url, self.destination, self.checksum, download=download)
        self.assertEqual(calls, [self.url])
        self.assertEqual(self.destination.read_bytes(), b"reviewed bytes")
        self.assertEqual(list(self.destination.parent.iterdir()), [self.destination])

    def assert_refuses_redirect(self):
        from release_stage_pins import stage_asset

        calls = []

        def download(url, output):
            calls.append(url)
            output.write(b"reviewed bytes")

        with self.assertRaisesRegex(ValueError, "unsafe pin staging path"):
            stage_asset(self.url, self.destination, self.checksum, download=download)
        self.assertEqual(calls, [])

    def test_refuses_symlinked_ancestor_before_fetch(self):
        outside = self.root / "outside"
        outside.mkdir()
        sentinel = outside / "sentinel"
        sentinel.write_bytes(b"leave alone")
        (self.root / "redirected").symlink_to(outside, target_is_directory=True)
        self.destination = self.root / "redirected" / "release-pins" / "input.zip"

        self.assert_refuses_redirect()
        self.assertEqual(list(outside.iterdir()), [sentinel])
        self.assertEqual(sentinel.read_bytes(), b"leave alone")

    def test_refuses_matching_and_dangling_leaf_symlinks_before_fetch(self):
        self.destination.parent.mkdir()
        sentinel = self.root / "outside.zip"
        sentinel.write_bytes(b"reviewed bytes")
        missing = self.root / "missing.zip"
        for target in (sentinel, missing):
            with self.subTest(target=target.name):
                self.destination.symlink_to(target)
                try:
                    self.assert_refuses_redirect()
                    self.assertEqual(self.destination.readlink(), target)
                finally:
                    self.destination.unlink()
        self.assertEqual(sentinel.read_bytes(), b"reviewed bytes")
        self.assertFalse(missing.exists())

    def test_refuses_parent_redirect_during_fetch_and_cleans_original_directory(self):
        from release_stage_pins import stage_asset

        outside = self.root / "outside"
        outside.mkdir()
        sentinel = outside / self.destination.name
        sentinel.write_bytes(b"reviewed bytes")
        parked = self.root / "parked"

        def download(url, output):
            self.destination.parent.rename(parked)
            self.destination.parent.symlink_to(outside, target_is_directory=True)
            output.write(b"reviewed bytes")

        with self.assertRaisesRegex(ValueError, "unsafe pin staging path"):
            stage_asset(self.url, self.destination, self.checksum, download=download)
        self.assertEqual(list(parked.iterdir()), [])
        self.assertEqual(list(outside.iterdir()), [sentinel])
        self.assertEqual(sentinel.read_bytes(), b"reviewed bytes")

    def test_refuses_a_corrupt_cached_archive_without_fetching(self):
        from release_stage_pins import stage_asset

        self.destination.parent.mkdir()
        self.destination.write_bytes(b"tampered")

        def download(url, path):
            self.fail("must not replace an existing archive")

        with self.assertRaisesRegex(ValueError, "corrupt staged input"):
            stage_asset(self.url, self.destination, self.checksum, download=download)
        self.assertEqual(self.destination.read_bytes(), b"tampered")

    def test_discards_a_download_that_fails_verification(self):
        from release_stage_pins import stage_asset

        def download(url, output):
            output.write(b"tampered")

        with self.assertRaisesRegex(ValueError, "corrupt staged input"):
            stage_asset(self.url, self.destination, self.checksum, download=download)
        self.assertEqual(list(self.destination.parent.iterdir()), [])


class OfflinePreflightTests(unittest.TestCase):
    def setUp(self):
        fixtures = ROOT / "build"
        fixtures.mkdir(exist_ok=True)
        directory = tempfile.TemporaryDirectory(dir=fixtures)
        self.addCleanup(directory.cleanup)
        self.stage = Path(directory.name)
        self.digest = hashlib.sha256(b"reviewed bytes").hexdigest()

    def test_extracted_cache_must_match_pinned_archive(self):
        from release_preflight import verify_extracted

        tree = self.stage / "cache"
        tree.mkdir()
        path = tree / "input"
        path.write_bytes(b"reviewed bytes")
        archive = self.stage / "input.zip"
        with zipfile.ZipFile(archive, "w") as zipped:
            zipped.writestr("cache/input", b"reviewed bytes")
        verify_extracted(archive, "cache", self.stage)
        path.write_bytes(b"different bytes")
        with self.assertRaisesRegex(ValueError, "corrupt extracted input"):
            verify_extracted(archive, "cache", self.stage)

    def test_extracted_cache_rejects_changed_execute_bits(self):
        from release_preflight import verify_extracted

        tree = self.stage / "cache"
        tree.mkdir()
        path = tree / "tool"
        path.write_bytes(b"reviewed bytes")
        archive = self.stage / "input.zip"
        entry = zipfile.ZipInfo("cache/tool")
        entry.create_system = 3
        entry.external_attr = (stat.S_IFREG | 0o644) << 16
        with zipfile.ZipFile(archive, "w") as zipped:
            zipped.writestr(entry, b"reviewed bytes")
        path.chmod(0o644)
        verify_extracted(archive, "cache", self.stage)
        path.chmod(0o744)
        with self.assertRaisesRegex(ValueError, "corrupt extracted input"):
            verify_extracted(archive, "cache", self.stage)

    def test_extracted_cache_rejects_symlinked_root(self):
        from release_preflight import verify_extracted

        tree = self.stage / "real-cache"
        tree.mkdir()
        (tree / "input").write_bytes(b"reviewed bytes")
        (self.stage / "cache").symlink_to(tree, target_is_directory=True)
        archive = self.stage / "input.zip"
        with zipfile.ZipFile(archive, "w") as zipped:
            zipped.writestr("cache/input", b"reviewed bytes")
        with self.assertRaisesRegex(ValueError, "corrupt extracted input root"):
            verify_extracted(archive, "cache", self.stage)

    def run_sandbox_probe(self, probe, *args):
        import release_preflight

        # Keep the real sandbox launch, replacing only its Python child entry point.
        run = subprocess.run

        def launch_probe(command, **kwargs):
            if command[0] != "/usr/bin/sandbox-exec":
                return run(command, **kwargs)
            entry = command.index("-c") + 1
            return run([*command[:entry], probe, *args], **kwargs)

        with patch.object(subprocess, "run", side_effect=launch_probe) as launches:
            release_preflight.sandboxed("release-preflight")
        self.assertTrue(any(call.args[0][0] == "/usr/bin/sandbox-exec" for call in launches.call_args_list))

    def test_offline_sandbox_denies_network_before_reading_source(self):
        self.run_sandbox_probe(
            "import socket\n"
            "with socket.socket() as listener:\n"
            "    try:\n"
            "        listener.bind(('127.0.0.1', 0))\n"
            "    except PermissionError:\n"
            "        pass\n"
            "    else:\n"
            "        raise AssertionError('source subprocess: network allowed')\n"
        )

    def test_offline_make_ignores_caller_tool_and_git_overrides(self):
        fake_git = self.stage / "git"
        fake_git.write_text("#!/bin/sh\nprintf 'unexpected caller Git\\n' >&2\nexit 1\n")
        fake_git.chmod(0o755)
        result = subprocess.run(
            ["/usr/bin/make", "release-offline", "MODE=offline", "TAG=v0.1.0", "BUILD=1", "COMMIT=" + "0" * 40],
            cwd=ROOT, env={**os.environ, "PATH": f"{self.stage}:{os.environ['PATH']}",
                           "GIT_DIR": str(self.stage / "not-a-repository")}, capture_output=True, text=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("COMMIT must match the current HEAD", result.stderr)
        self.assertNotIn("unexpected caller Git", result.stderr)

    def test_offline_sandbox_does_not_receive_unlisted_caller_variables(self):
        with patch.dict(os.environ, HALO_SYNTHETIC_TOKEN="fixture secret", TAG="v0.1.0", BUILD="1",
                        COMMIT="a" * 40, RELEASE_PLAN="fixture plan.json", USER="fixture-user",
                        LOGNAME="fixture-user", DEVELOPER_DIR="/fixture/xcode"):
            self.run_sandbox_probe(
                "import os, pwd; "
                "assert 'HALO_SYNTHETIC_TOKEN' not in os.environ; "
                "assert 'DEVELOPER_DIR' not in os.environ; "
                "assert os.environ['USER'] == os.environ['LOGNAME'] == pwd.getpwuid(os.getuid()).pw_name; "
                "assert os.environ['TAG'] == 'v0.1.0'; "
                "assert os.environ['BUILD'] == '1'; "
                "assert os.environ['COMMIT'] == 'a' * 40; "
                "assert os.environ['RELEASE_PLAN'] == 'fixture plan.json'"
            )

    def test_offline_updater_is_present_only_in_the_staged_info(self):
        from base64 import b64decode
        import plistlib
        from release_preflight import stage_source

        commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        original = subprocess.check_output(["git", "show", f"{commit}:App/Info.plist"], cwd=ROOT)
        staged = self.stage / "source"
        stage_source(commit, staged)

        self.assertEqual((ROOT / "App/Info.plist").read_bytes(), original)
        for component in ("App/Resources", "Services", "Packages", "Design"):
            self.assertTrue((staged / component).is_dir())
            self.assertFalse((staged / component).is_symlink())
        staged_info = plistlib.loads((staged / "App/Info.plist").read_bytes())
        self.assertEqual(staged_info["NSServices"], plistlib.loads(original)["NSServices"])
        self.assertEqual(staged_info["SUFeedURL"], "https://example.invalid/halo-offline/appcast.xml")
        self.assertEqual(len(b64decode(staged_info["SUPublicEDKey"], validate=True)), 32)
        for key in ("SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction"):
            self.assertIs(staged_info[key], True)
        for key in ("SUAllowsAutomaticUpdates", "SUEnableAutomaticChecks"):
            self.assertIs(staged_info[key], False)
        self.assertIs(type(staged_info["SUSignedFeedFailureExpirationInterval"]), int)
        self.assertEqual(staged_info["SUSignedFeedFailureExpirationInterval"], 0)

    def test_offline_subprocess_cannot_write_shared_inputs(self):
        sentinel = self.stage / "shared-cache"
        sentinel.write_bytes(b"untouched")
        self.run_sandbox_probe(
            "import sys, tempfile\n"
            "from pathlib import Path\n"
            "with tempfile.TemporaryFile() as scratch:\n"
            "    scratch.write(b'private scratch works')\n"
            "try:\n"
            "    Path(sys.argv[1]).write_bytes(b'changed')\n"
            "except PermissionError:\n"
            "    pass\n"
            "else:\n"
            "    raise AssertionError('source subprocess: shared write allowed')\n",
            str(sentinel),
        )
        self.assertEqual(sentinel.read_bytes(), b"untouched")

    def test_verify_cache_rejects_malformed_workspace_state(self):
        from unittest.mock import patch
        import release_preflight

        (self.stage / "workspace-state.json").write_text('{"object": []}')
        with patch.object(release_preflight, "CACHE", self.stage):
            with self.assertRaisesRegex(ValueError, "corrupt SwiftPM workspace cache"):
                release_preflight.verify_cache(b'{"pins": []}')

    def test_verify_cache_rejects_checkout_bytes_hidden_from_git_status(self):
        import release_preflight

        def git(path, *args):
            return subprocess.check_output(["/usr/bin/git", *args], cwd=path, stderr=subprocess.PIPE)

        def repository(path):
            path.mkdir(parents=True)
            git(path, "init", "--quiet")
            (path / "source.swift").write_bytes(b"let value = 1\n")
            git(path, "add", "source.swift")
            return path

        def commit(path):
            git(path, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "--quiet", "-m", "pin")
            return git(path, "rev-parse", "HEAD").decode().strip()

        cache = self.stage / "cache"
        checkout = repository(cache / "checkouts/Package")
        submodule = repository(checkout / "Vendor/Module")
        submodule_pin = commit(submodule)
        git(checkout, "update-index", "--add", "--cacheinfo", f"160000,{submodule_pin},Vendor/Module")
        pin = commit(checkout)
        state = {"object": {"dependencies": [{"packageRef": {"identity": "package"}, "subpath": "Package"}],
                            "artifacts": [], "prebuilts": []}}
        (cache / "workspace-state.json").write_text(json.dumps(state))
        lock = json.dumps({"pins": [{"identity": "package", "state": {"revision": pin}}]}).encode()

        with patch.object(release_preflight, "ARTIFACTS", {}), patch.object(release_preflight, "verified_asset"), \
                patch.object(release_preflight, "verify_extracted"):
            release_preflight.verify_cache(lock, cache)
            for repo, flag in ((checkout, "--skip-worktree"), (submodule, "--assume-unchanged")):
                with self.subTest(repo=repo.name):
                    git(repo, "update-index", flag, "source.swift")
                    file = repo / "source.swift"
                    file.write_bytes(b"let value = 2\n")
                    self.assertEqual(git(checkout, "status", "--porcelain", "--ignored", "--untracked-files=all"), b"")
                    try:
                        with self.assertRaisesRegex(ValueError, r"corrupt or dirty checkout: package.*source\.swift"):
                            release_preflight.verify_cache(lock, cache)
                    finally:
                        file.write_bytes(b"let value = 1\n")
            release_preflight.verify_cache(lock, cache)

    def test_private_cache_rebases_checkout_objects_without_editing_seed(self):
        from unittest.mock import patch
        import release_preflight

        seed = self.stage / ".spm"
        objects = seed / "repositories/Package/objects"
        objects.mkdir(parents=True)
        alternates = Path("checkouts/Package/.git/objects/info/alternates")
        (seed / alternates).parent.mkdir(parents=True)
        (seed / alternates).write_text(f"{objects}\n")
        (seed / alternates).chmod(0o444)
        copy = self.stage / "private-cache"
        with patch.object(release_preflight, "ROOT", self.stage):
            release_preflight.stage_cache(copy)
        self.assertEqual((seed / alternates).read_text(), f"{objects}\n")
        self.assertEqual((copy / alternates).read_text(), f"{copy / 'repositories/Package/objects'}\n")

    def test_cache_refuses_redirected_root_and_intermediate_directories(self):
        from unittest.mock import patch
        import release_preflight

        seed = self.stage / "seed"
        seed.mkdir()
        cached = self.stage / ".spm"
        cached.symlink_to(seed, target_is_directory=True)
        with patch.object(release_preflight, "ROOT", self.stage):
            with self.assertRaisesRegex(ValueError, "symlinked release input"):
                release_preflight.stage_cache(self.stage / "first-copy")
            self.assertFalse((self.stage / "first-copy").exists())
            cached.unlink()
            cached.mkdir()
            (cached / "checkouts").symlink_to(seed, target_is_directory=True)
            with self.assertRaisesRegex(ValueError, "symlinked release cache input: checkouts"):
                release_preflight.stage_cache(self.stage / "second-copy")

    def test_missing_cache(self):
        from release_preflight import verified_asset

        with self.assertRaisesRegex(ValueError, "missing staged input"):
            verified_asset(self.stage / "input.zip", self.digest)

    def test_corrupt_cache(self):
        from release_preflight import verified_asset

        path = self.stage / "input.zip"
        path.write_bytes(b"reviewed bytes")
        verified_asset(path, self.digest)
        path.write_bytes(b"different bytes")
        with self.assertRaisesRegex(ValueError, "corrupt staged input"):
            verified_asset(path, self.digest)

    def test_changed_lock(self):
        from release_preflight import check_lock

        lock = self.stage / "Package.resolved"
        lock.write_bytes(b"reviewed lock bytes")
        check_lock(lock, b"reviewed lock bytes")
        lock.write_bytes(b"changed lock bytes")
        with self.assertRaisesRegex(ValueError, "Package.resolved differs"):
            check_lock(lock, b"reviewed lock bytes")

    def assert_offline_input_refused(self, *, archive_bytes=None, changed_lock=False, diagnostic):
        from release_preflight import ARTIFACTS, CACHE, LOCK, STAGED

        # Use the real Make target and sandbox on disposable inputs. An empty pin
        # list and minimal workspace state reach archive verification without Xcode.
        checkout = self.stage / "checkout"
        scripts = checkout / "Scripts"
        scripts.mkdir(parents=True)
        shutil.copyfile(ROOT / "Makefile", checkout / "Makefile")
        for module in ("preflight", "inputs", "lanes", "appcast", "plan"):
            name = f"release_{module}.py"
            shutil.copyfile(ROOT / "Scripts" / name, scripts / name)
        for name in ("mlx_backport.py", "prepare-mlx-build.py"):
            shutil.copyfile(ROOT / "Scripts" / name, scripts / name)
        shutil.copytree(ROOT / "Scripts/patches/mlx-0.31.4", scripts / "patches/mlx-0.31.4")
        lock = checkout / LOCK
        lock.parent.mkdir(parents=True)
        reviewed = b'{"pins": []}\n'
        lock.write_bytes(reviewed)
        git = ["/usr/bin/git", "-c", "core.hooksPath=/dev/null"]
        subprocess.run([*git, "init", "--quiet"], cwd=checkout, check=True)
        subprocess.run([*git, "add", "--", LOCK, "Scripts/mlx_backport.py", "Scripts/prepare-mlx-build.py",
                        "Scripts/patches"], cwd=checkout, check=True)
        subprocess.run([*git, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                        "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "pin"], cwd=checkout, check=True)
        commit = subprocess.check_output([*git, "rev-parse", "HEAD"], cwd=checkout, text=True).strip()
        if changed_lock:
            lock.write_bytes(b'{"pins": [], "version": 3}\n')
        before = lock.read_bytes()

        state = checkout / CACHE / "workspace-state.json"
        state.parent.mkdir()
        state.write_text(json.dumps({"object": {
            "dependencies": [], "prebuilts": [],
            "artifacts": [{"packageRef": {"identity": identity}} for identity in ARTIFACTS],
        }}))
        archive = checkout / STAGED / RUNTIME
        archive.parent.mkdir(parents=True)
        if archive_bytes is not None:
            archive.write_bytes(archive_bytes)
        if not changed_lock:
            diagnostic = f"{diagnostic}: {archive}"

        result = subprocess.run(["/usr/bin/make", "release-offline", "TAG=v0.1.0", "BUILD=1",
                                 f"COMMIT={commit}", "MODE=offline", "RELEASE_PLAN=", "XCODE_XCCONFIG_FILE="],
                                cwd=checkout, capture_output=True, text=True, timeout=30)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(f"error: {diagnostic}", result.stderr.splitlines())
        self.assertNotIn("offline archive:", result.stdout)
        self.assertNotIn("ok release-offline:", result.stdout)
        self.assertEqual(list((checkout / "build/release-offline").iterdir()), [])
        self.assertEqual(lock.read_bytes(), before)
        self.assertEqual(subprocess.check_output([*git, "show", f"HEAD:{LOCK}"], cwd=checkout), reviewed)

    def test_offline_make_rejects_missing_archive(self):
        self.assert_offline_input_refused(diagnostic="missing staged input")

    def test_offline_make_rejects_corrupt_archive(self):
        self.assert_offline_input_refused(archive_bytes=b"corrupt fixture bytes", diagnostic="corrupt staged input")

    def test_offline_make_rejects_changed_lock(self):
        self.assert_offline_input_refused(changed_lock=True, diagnostic="Package.resolved differs from the requested commit")

    def test_wrong_build(self):
        from release_inputs import ReleaseInputs, check_build

        result = subprocess.run(["make", "release-offline", "TAG=v0.1.0", "BUILD=0", "COMMIT=" + "0" * 40],
                                cwd=ROOT, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("BUILD must be a positive decimal integer", result.stderr)
        inputs = ReleaseInputs("v0.1.0", "1", "0" * 40)
        check_build(inputs, "HaloSpeech", "0.1.0", "1")
        with self.assertRaisesRegex(ValueError, "HaloSpeech: wrong TAG or BUILD"):
            check_build(inputs, "HaloSpeech", "0.1.0", "2")

    def test_offline_rejects_positive_build_different_from_distribution_settings(self):
        from contextlib import redirect_stdout
        from io import StringIO
        import release_preflight as offline

        commit = subprocess.check_output(["/usr/bin/git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        lock = (ROOT / offline.LOCK).read_bytes()
        destination = self.stage / "offline"
        stdout = StringIO()
        settings_reads = []
        run = subprocess.run
        output = offline.output

        def show_settings(*command, cwd=ROOT):
            if command[0] != "/usr/bin/xcodebuild":
                return output(*command, cwd=cwd)
            self.assertEqual(command[command.index("-scheme") + 1], "Distribution")
            self.assertEqual(command[command.index("-configuration") + 1], "Distribution")
            self.assertEqual(command[-2:], ("-showBuildSettings", "-json"))
            self.assertFalse(any(arg.startswith(("CURRENT_PROJECT_VERSION=", "MARKETING_VERSION="))
                                 for arg in command))
            settings_reads.append(cwd)
            return json.dumps([{"target": "HaloDistribution", "buildSettings": {
                "MARKETING_VERSION": "0.1.0", "CURRENT_PROJECT_VERSION": "1",
            }}]).encode()

        def invoke(command, **kwargs):
            executable = Path(command[0]).name
            if executable == "sandbox-exec":
                # Exercise both dispatchers and real retention, but never launch Xcode in this fixture.
                offline.run(command[-2], Path(command[-1]))
                return subprocess.CompletedProcess(command, 0)
            if executable == "xcodegen":
                (kwargs["cwd"] / "Halo.xcodeproj/project.pbxproj").write_text("")
                return subprocess.CompletedProcess(command, 0)
            if executable == "xcodebuild":
                self.fail("wrong build must stop before invoking any archive")
            return run(command, **kwargs)

        with patch.dict(os.environ, TAG="v0.1.0", BUILD="2", COMMIT=commit, MODE="offline", RELEASE_PLAN="",
                        XCODE_XCCONFIG_FILE=""), patch.object(offline, "OFFLINE", destination), \
                patch.object(offline, "stage_cache"), patch.object(offline, "verify_cache"), \
                patch.object(offline, "toolchain", return_value={"xcode": "fixture", "metal": "fixture"}), \
                patch.object(offline, "output", side_effect=show_settings), \
                patch.object(subprocess, "run", side_effect=invoke), redirect_stdout(stdout):
            with self.assertRaises(SystemExit) as error:
                offline.run("release-offline")

        self.assertEqual(error.exception.code,
                         "error: HaloDistribution: wrong TAG or BUILD; expected 0.1.0 / 2, got 0.1.0 / 1")
        self.assertEqual(len(settings_reads), 1)
        self.assertEqual(list(destination.iterdir()), [])
        self.assertEqual(stdout.getvalue(), "")
        self.assertEqual((ROOT / offline.LOCK).read_bytes(), lock)

    def test_live_modes_cannot_pass_on_offline_evidence(self):
        for mode in ("authorized", "promotion"):
            with self.subTest(mode=mode):
                result = subprocess.run(["make", "release-preflight", f"MODE={mode}"], cwd=ROOT,
                                        capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"MODE={mode} requires the owner-authorized release lane", result.stderr)


class BuiltLaneTests(unittest.TestCase):
    def test_recent_product_without_same_source_evidence_is_rejected(self):
        from unittest.mock import patch

        (ROOT / "build").mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as temporary:
            root = Path(temporary)
            app = root / "build/DerivedData/Build/Products/Release/Halo.app"
            app.parent.mkdir(parents=True)
            app.mkdir()
            with patch("release_lane_evidence.clean_commit", return_value="a" * 40), \
                 patch("release_lanes.inspect_lane", return_value=LanePolicyTests().fixture("Release")) as inspect:
                with self.assertRaisesRegex(ValueError, "no Release evidence"):
                    self.check_lane("Release", root=root)
                inspect.assert_not_called()

    def check_lane(self, lane, *, root=ROOT):
        from release_lane_evidence import verify_lane_evidence
        from release_lanes import inspect_lane, lane_problems

        path = verify_lane_evidence(root, lane)
        self.assertEqual(lane_problems(lane, *inspect_lane(path)), [])
        print(f"ok {lane}: inspected unsigned layout {path.relative_to(root)}", flush=True)

    def test_debug(self):
        self.check_lane("Debug")

    def test_unsigned_release_layout(self):
        self.check_lane("Release")

    def test_unsigned_distribution_archive(self):
        self.check_lane("Distribution")


class LoadedLaneTests(unittest.TestCase):
    app = Path("/fixture with spaces/Halo.app")
    executable = app / "Contents/MacOS/Halo"
    debug_image = app / "Contents/MacOS/Halo.debug.dylib"
    sparkle = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"

    def trace(self, *paths):
        return "\n".join(f"dyld[123]: <01234567-89AB-CDEF-0123-456789ABCDEF> {path}" for path in paths)

    def problems(self, lane, trace):
        from release_lane_runtime import loaded_image_problems
        return loaded_image_problems(self.app, lane, trace)

    def test_clean_loaded_images(self):
        system = "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit"
        for lane, local in (("Debug", self.debug_image), ("Distribution", self.sparkle)):
            with self.subTest(lane=lane):
                self.assertEqual(self.problems(lane, self.trace(self.executable, local, system)), [])

    def test_static_pass_cannot_hide_runtime_only_loads(self):
        policy = LanePolicyTests()
        self.assertEqual(policy.problems("Debug", policy.fixture("Debug")), [])
        for path in (
            self.sparkle,
            "/System/Library/Frameworks/Testing.framework/Versions/A/Testing",
            "/fixture/libXCTestBundleInject.dylib",
            "/fixture/Unlisted.dylib",
        ):
            with self.subTest(path=path):
                self.assertEqual(self.problems("Debug", self.trace(self.executable, self.debug_image, path)),
                                 [f"Debug: unexpected loaded image: {path}"])

    def test_missing_trace_or_wrong_sparkle_location_fails(self):
        self.assertIn(f"Distribution: missing loaded image: {self.executable}", self.problems("Distribution", ""))
        other_sparkle = "/other/Sparkle.framework/Versions/B/Sparkle"
        problems = self.problems("Distribution", self.trace(self.executable, other_sparkle))
        self.assertIn(f"Distribution: missing loaded image: {self.sparkle}", problems)
        self.assertIn(f"Distribution: unexpected loaded image: {other_sparkle}", problems)

    def test_premain_requires_exit_marker_and_complete_image_records(self):
        from release_lane_runtime import check_probe

        probe = Path("/fixture/stop.dylib")
        trace = self.trace(self.executable, probe) + "\n"
        good = subprocess.CompletedProcess([], 86, "halo lane probe: stopped before main\n", trace)
        check_probe(self.app, "Release", "Halo", good, probe)
        for result, reason in (
            (subprocess.CompletedProcess([], 0, good.stdout, trace), "startup stop"),
            (subprocess.CompletedProcess([], 86, "", trace), "startup stop"),
            (subprocess.CompletedProcess([], 86, good.stdout, self.trace(probe)), "missing loaded image"),
            (subprocess.CompletedProcess([], 86, good.stdout, trace + "dyld[123]: <0123"), "malformed dyld"),
            (subprocess.CompletedProcess([], 86, good.stdout, trace + self.trace(self.sparkle)),
             "unexpected loaded image"),
        ):
            with self.subTest(reason=reason):
                with self.assertRaisesRegex(ValueError, reason):
                    check_probe(self.app, "Release", "Halo", result, probe)

    def test_debug_loaded_images(self):
        from release_lane_runtime import verify_startup_images
        verify_startup_images(ROOT, "Debug")

    def test_distribution_loaded_images_at_maintenance_stop(self):
        from release_lane_runtime import verify_startup_images
        verify_startup_images(ROOT, "Distribution")

    def test_release_loaded_images_before_main(self):
        from release_lane_runtime import verify_startup_images
        verify_startup_images(ROOT, "Release")

    def test_services_loaded_images_before_main(self):
        from release_lane_runtime import verify_startup_images
        for lane in ("Debug", "Release", "Distribution"):
            for service in ("HaloSpeech", "HaloLLM"):
                with self.subTest(lane=lane, service=service):
                    verify_startup_images(ROOT, lane, service=service)


class ExportTests(unittest.TestCase):
    TEAM = "ABCDE12345"
    FEED_URL = "https://updates.example.com/halo/appcast.xml"
    PUBLIC_KEY = "PUAXw+hDiVqStwqnTRt+vJyYLM8uxJaMwM1V8Sr0Zgw="

    @classmethod
    def shipping_info(cls):
        return {
            "SUFeedURL": cls.FEED_URL,
            "SUPublicEDKey": cls.PUBLIC_KEY,
            "SURequireSignedFeed": True,
            "SUVerifyUpdateBeforeExtraction": True,
            "SUSignedFeedFailureExpirationInterval": 0,
            "SUAllowsAutomaticUpdates": False,
        }

    def check_export(self, *, mutation=None, bad_layout=None, peer_team_override=None, updater=None,
                     feed_url=FEED_URL, public_key=PUBLIC_KEY, payload=None):
        from release_export import PAYLOAD_MANIFEST, check_export
        from release_lanes import HALO_BUNDLES, SERVICE_DIR, SPARKLE, SPARKLE_IMAGES, SPARKLE_VERSION, inspect_lane

        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        app = Path(temporary.name) / "Halo.app"
        app.mkdir()
        layout = LanePolicyTests().fixture("Distribution")
        layout[0]["Halo"].update(self.shipping_info() if updater is None else updater)
        for info in layout[0].values():
            info["HaloXPCTeamIdentifier"] = self.TEAM
        if peer_team_override:
            bundle, team = peer_team_override
            if team is None:
                del layout[0][bundle]["HaloXPCTeamIdentifier"]
            else:
                layout[0][bundle]["HaloXPCTeamIdentifier"] = team
        helper = f"{SPARKLE_VERSION}/XPCServices/Installer.xpc"
        if bad_layout == "missing helper":
            layout[1].remove(helper)

        def write(relative, data):
            path = app / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)

        for relative in PAYLOAD_MANIFEST.read_text().splitlines():
            if relative and not relative.startswith(("#", "? ")):
                write(relative, b"fixture resource")
        fonts = "Contents/Resources/HaloUI_HaloUI.bundle/Contents/Resources/Fonts"
        for notice in ("OFL-Archivo.txt", "OFL-MartianMono.txt"):
            source = ROOT / "Packages/HaloUI/Sources/HaloUI/Resources/Fonts" / notice
            write(f"{fonts}/{notice}", source.read_bytes())
        speech_license = "Contents/XPCServices/HaloSpeech.xpc/Contents/Resources/LICENSE"
        write(speech_license, (ROOT / "Packages/HaloML/Vendor/LlamaCPU/LICENSE").read_bytes())
        write("Contents/Resources/ThirdPartyNotices.txt",
              (ROOT / "App/Resources/Legal/ThirdPartyNotices.txt").read_bytes())
        sparkle_license = "Contents/Resources/Sparkle-LICENSE.txt"
        sparkle_source = ROOT / "docs/third-party/Sparkle-LICENSE.txt"
        write(sparkle_license, sparkle_source.read_bytes())
        if payload == "missing Sparkle notice":
            (app / sparkle_license).unlink()
        elif payload == "Sparkle-LICENSE.txt":
            original = (app / sparkle_license).read_bytes()
            write(sparkle_license, bytes([original[0] ^ 1]) + original[1:])
        # Exercise the real filesystem inventory and static inspection for the payload cases.
        if payload is not None:
            for name, (location, _) in HALO_BUNDLES.items():
                write(Path(location) / "Contents/Info.plist",
                      plistlib.dumps({**layout[0][name], "CFBundleExecutable": name}))
                write(Path(location) / "Contents/MacOS" / name, bytes.fromhex("cffaedfe"))
            for path in SPARKLE_IMAGES:
                write(path, bytes.fromhex("cffaedfe"))
            write("Contents/Resources/ModelCatalog.json", b"{}")
            write(f"{SPARKLE_VERSION}/Resources/Base.lproj/Sparkle.strings", b"strings")
            (app / SPARKLE / "Versions/Current").symlink_to("B")
            (app / SPARKLE / "Resources").symlink_to("Versions/Current/Resources")
            (app / SPARKLE / "Updater.app").symlink_to("Versions/Current/Updater.app")
            if payload == "weights":
                write("Contents/Resources/weights.gguf", b"GGUF fixture, not a Mach-O")
            elif payload == "development":
                write(f"{SPARKLE_VERSION}/Resources/Base.lproj/debug.txt", b"development fixture")
            elif payload == "escaping alias":
                outside = Path(temporary.name) / "outside"
                outside.mkdir()
                alias = app / SPARKLE / "Resources"
                alias.unlink()
                alias.symlink_to(outside)
            elif payload == "resource substitution":
                resource = app / "Contents/Resources/ModelCatalog.json"
                resource.unlink()
                resource.symlink_to("../Info.plist")
            elif payload == "missing font notice":
                (app / "Contents/Resources/HaloUI_HaloUI.bundle/Contents/Resources/Fonts/OFL-Archivo.txt").unlink()
            elif payload == "missing service resource":
                resources = app / SERVICE_DIR / "HaloLLM.xpc/Contents/Resources"
                (resources / "mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib").unlink()
            elif payload in ("OFL-Archivo.txt", "OFL-MartianMono.txt", "LICENSE"):
                relative = speech_license if payload == "LICENSE" else f"{fonts}/{payload}"
                original = (app / relative).read_bytes()
                write(relative, bytes([original[0] ^ 1]) + original[1:])
        speech = f"{SERVICE_DIR}/HaloSpeech.xpc"
        calls = []

        def tool(executable, *args):
            if payload in ("OFL-Archivo.txt", "OFL-MartianMono.txt", "LICENSE",
                           "Sparkle-LICENSE.txt", "missing Sparkle notice"):
                self.fail("signature inspection ran on a candidate with a changed notice")
            calls.append((executable, *args))
            path = args[-1].relative_to(app).as_posix()
            if executable == "/usr/bin/lipo":
                if bad_layout == "architecture" and path.endswith("/Autoupdate"):
                    return "x86_64"
                return "arm64" if not path.startswith(SPARKLE_VERSION) else "x86_64 arm64"
            self.assertEqual(executable, "/usr/bin/codesign")
            if "--verify" in args:
                if mutation == "wrong team" and path == speech and "-R" in args:
                    raise subprocess.CalledProcessError(1, [executable, *args])
                return ""
            if "--entitlements" in args:
                if mutation == "wrong entitlements" and path == helper and args[args.index("--arch") + 1] == "x86_64":
                    return plistlib.dumps({"keychain-access-groups": ["fixture"]}).decode()
                if mutation == "cpu jit" and path == ".":
                    return plistlib.dumps({"com.apple.security.cs.allow-jit": True}).decode()
                return plistlib.dumps({"com.apple.security.device.audio-input": True} if path == "." else {}).decode()
            self.assertIn("--display", args)
            if mutation == "ad hoc" and path == ".":
                return "Signature=adhoc\nCodeDirectory v=20500 flags=0x10002(adhoc,runtime)\nTeamIdentifier=not set"
            return (f"TeamIdentifier={self.TEAM}\nCodeDirectory v=20500 flags=0x10000(runtime)\n"
                    "Timestamp=Dec 8, 2026 at 10:00:00 AM\n")

        def inspect_tool(executable, *args):
            if executable == "/usr/bin/lipo":
                return "arm64"
            if executable == "/usr/bin/otool" and args[-1] == app / "Contents/MacOS/Halo":
                return "\t@rpath/Sparkle.framework/Versions/B/Sparkle (compatibility version 1.0.0)\n"
            self.assertIn(executable, ("/usr/bin/otool", "/usr/bin/strings"))
            return ""

        with patch("release_lanes.tool_output", side_effect=inspect_tool):
            check_export(app, self.TEAM, feed_url=feed_url, public_key=public_key,
                         inspect=inspect_lane if payload is not None else lambda _: layout, tool=tool)
        return calls

    def test_export_identity_and_layout_pass(self):
        calls = self.check_export()
        requirements = [(call[-1].name, call[call.index("-R") + 1]) for call in calls if "-R" in call]
        self.assertEqual(len(requirements), 8)
        for _, requirement in requirements:
            self.assertIn('anchor apple generic', requirement)
            self.assertIn('certificate leaf[subject.OU] = "ABCDE12345"', requirement)
        self.assertIn(("HaloSpeech.xpc", '=identifier "io.github.camkeith.halo.speech"'),
                      [(name, requirement.split(" and ")[0]) for name, requirement in requirements])

    def test_codesign_reads_the_requirement_as_text_not_a_file(self):
        from release_export import requirement_argument

        # Apple's own tool is not signed by this team, so codesign must parse the requirement and then refuse the code.
        result = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "-R",
                                 requirement_argument(self.TEAM, "io.github.camkeith.halo"), "/usr/bin/true"],
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("failed to satisfy specified code requirement", result.stderr)

    def local_release_app(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        notices = Path(temporary.name) / "ThirdPartyNotices.txt"
        notices.write_bytes(b"licenses")
        app = Path(temporary.name) / "Halo.app"
        (app / "Contents/Resources").mkdir(parents=True)
        shutil.copyfile(notices, app / "Contents/Resources/ThirdPartyNotices.txt")
        return app, notices

    def test_local_release_check_requires_the_notices_inside_the_app(self):
        from release_export import check_local_release

        for change in ("missing", "stale"):
            app, notices = self.local_release_app()
            bundled = app / "Contents/Resources/ThirdPartyNotices.txt"
            if change == "missing":
                bundled.unlink()
            else:
                bundled.write_bytes(b"other licenses")
            with self.subTest(change=change), self.assertRaisesRegex(ValueError, "third-party notices are missing or differ"):
                check_local_release(app, self.TEAM, notices, inspect=lambda _: self.fail("layout ran first"))

    def test_local_release_check_accepts_only_the_signed_release_lane(self):
        from release_export import check_local_release

        app, notices = self.local_release_app()
        calls = []

        def tool(executable, *args):
            calls.append((executable, *args))
            if "--verify" in args:
                return ""
            if "--entitlements" in args:
                return plistlib.dumps({"com.apple.security.device.audio-input": True} if args[-1] == app else {}).decode()
            return f"TeamIdentifier={self.TEAM}\nCodeDirectory v=20500 flags=0x10000(runtime)\nTimestamp=fixture\n"

        def check(layout):
            check_local_release(app, self.TEAM, notices, inspect=lambda _: layout, tool=tool)

        check(LanePolicyTests().fixture("Release"))
        self.assertEqual([call[-1].name for call in calls if "-R" in call], ["Halo.app", "HaloSpeech.xpc", "HaloLLM.xpc"])
        calls.clear()
        for lane in ("Debug", "Distribution"):
            with self.subTest(lane=lane), self.assertRaisesRegex(ValueError, "^Release layout: "):
                check(LanePolicyTests().fixture(lane))
        extra = LanePolicyTests().fixture("Release")
        extra[2]["Contents/Resources/helper"] = ([], "")
        with self.assertRaisesRegex(ValueError, "unexpected code images: Contents/Resources/helper"):
            check(extra)
        self.assertEqual(calls, [])

    def test_shipping_rejects_missing_wrong_type_and_unexpected_updater_metadata(self):
        expected = self.shipping_info()
        for key in expected:
            with self.subTest(missing=key), self.assertRaisesRegex(ValueError, rf"wrong shipping {key}"):
                self.check_export(updater={name: value for name, value in expected.items() if name != key})
        for key, value in (
            ("SURequireSignedFeed", 1), ("SUVerifyUpdateBeforeExtraction", False),
            ("SUSignedFeedFailureExpirationInterval", False), ("SUSignedFeedFailureExpirationInterval", 0.0),
            ("SUAllowsAutomaticUpdates", 0), ("SUFeedURL", "https://other.example.com/appcast.xml"),
            ("SUPublicEDKey", "11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="),
        ):
            with self.subTest(key=key, value=value), self.assertRaisesRegex(ValueError, rf"wrong shipping {key}"):
                self.check_export(updater={**expected, key: value})
        for key in ("SUPublicDSAKey", "SUPublicDSAKeyFile", "SUEnableAutomaticChecks"):
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, rf"unexpected {key}"):
                self.check_export(updater={**expected, key: "fixture"})

    def test_shipping_rejects_offline_fixture_trust_as_expected_input(self):
        from release_lanes import OFFLINE_UPDATER

        for parameter, value, diagnostic in (
            ("feed_url", OFFLINE_UPDATER["SUFeedURL"], "HTTPS feed URL"),
            ("feed_url", "http://updates.example.com/appcast.xml", "HTTPS feed URL"),
            ("feed_url", "https://a@updates.example.com/appcast.xml", "HTTPS feed URL"),
            ("feed_url", "https://updates.example.com/appcast.xml#fragment", "HTTPS feed URL"),
            ("public_key", OFFLINE_UPDATER["SUPublicEDKey"], "Ed25519 public key"),
            ("public_key", "not a key", "Ed25519 public key"),
        ):
            with self.subTest(parameter=parameter, value=value), self.assertRaisesRegex(ValueError, diagnostic):
                self.check_export(**{parameter: value})

    def test_plain_and_offline_profiles_keep_their_distinct_metadata(self):
        from release_lanes import OFFLINE_UPDATER, lane_problems

        for lane in ("Debug", "Release", "Distribution"):
            fixture = LanePolicyTests().fixture(lane)
            fixture[0]["Halo"].update(self.shipping_info())
            with self.subTest(lane=lane):
                self.assertIn("Halo: unexpected SUFeedURL", lane_problems(lane, *fixture))
        fixture = LanePolicyTests().fixture("Distribution")
        fixture[0]["Halo"].update(OFFLINE_UPDATER)
        self.assertEqual(lane_problems("Distribution", *fixture, updater_profile="offline"), [])
        fixture[0]["Halo"]["SUFeedURL"] = self.FEED_URL
        self.assertIn("Halo: wrong offline fixture SUFeedURL",
                      lane_problems("Distribution", *fixture, updater_profile="offline"))

    def test_rejects_ad_hoc_and_wrong_team(self):
        for mutation in ("ad hoc", "wrong team"):
            with self.subTest(mutation=mutation), self.assertRaisesRegex(ValueError, "Developer ID"):
                self.check_export(mutation=mutation)

    def test_rejects_inconsistent_xpc_team_metadata(self):
        for bundle in ("Halo", "HaloSpeech", "HaloLLM"):
            for value in (None, "", "$(DEVELOPMENT_TEAM)", "ZYXWV98765"):
                with self.subTest(bundle=bundle, value=value), self.assertRaisesRegex(
                    ValueError, rf"^{bundle}: HaloXPCTeamIdentifier must match TEAM_ID$"
                ):
                    self.check_export(peer_team_override=(bundle, value))

    def test_rejects_forbidden_entitlements_on_every_slice(self):
        for mutation in ("wrong entitlements", "cpu jit"):
            with self.subTest(mutation=mutation), self.assertRaisesRegex(ValueError, "forbidden entitlement"):
                self.check_export(mutation=mutation)

    def test_rejects_missing_helper_and_wrong_architecture(self):
        for mutation, diagnostic in (("missing helper", "missing bundle"), ("architecture", "expected arm64")):
            with self.subTest(mutation=mutation), self.assertRaisesRegex(ValueError, diagnostic):
                self.check_export(bad_layout=mutation)

    def test_export_checks_real_payload_inventory(self):
        self.assertEqual(sum("-R" in call for call in self.check_export(payload="approved")), 8)
        for payload, diagnostic in (
            ("weights", "unexpected payload.*weights.gguf"),
            ("development", "unexpected payload.*debug.txt"),
            ("escaping alias", "unexpected symlink.*Sparkle.framework/Resources"),
            ("resource substitution", "unexpected symlink.*ModelCatalog.json"),
        ):
            with self.subTest(payload=payload), self.assertRaisesRegex(ValueError, diagnostic):
                self.check_export(payload=payload)

    def test_export_requires_built_payload_resources(self):
        self.assertEqual(sum("-R" in call for call in self.check_export(payload="approved")), 8)
        for payload, filename in (("missing font notice", "OFL-Archivo.txt"),
                                  ("missing service resource", "default.metallib")):
            with self.subTest(payload=payload), self.assertRaisesRegex(ValueError, rf"missing payload.*{filename}"):
                self.check_export(payload=payload)

    def test_export_requires_canonical_bundled_notices(self):
        self.assertEqual(sum("-R" in call for call in self.check_export(payload="approved")), 8)
        for notice in ("OFL-Archivo.txt", "OFL-MartianMono.txt", "LICENSE"):
            with self.subTest(notice=notice), self.assertRaisesRegex(ValueError, rf"bundled notice differs: .*/{notice}$"):
                self.check_export(payload=notice)

    def test_export_requires_the_pinned_sparkle_notice(self):
        with self.assertRaisesRegex(ValueError, r"missing payload: Contents/Resources/Sparkle-LICENSE\.txt$"):
            self.check_export(payload="missing Sparkle notice")
        with self.assertRaisesRegex(ValueError, r"bundled notice differs: Contents/Resources/Sparkle-LICENSE\.txt$"):
            self.check_export(payload="Sparkle-LICENSE.txt")
        self.assertEqual(sum("-R" in call for call in self.check_export(payload="approved")), 8)

    def test_make_export_verify_uses_candidate_directory_and_independent_inputs(self):
        with tempfile.TemporaryDirectory(prefix="export fixture ") as directory:
            app = Path(directory) / "Halo.app"
            app.mkdir()
            sentinel = app / "fixture-only.txt"
            sentinel.write_bytes(b"synthetic payload")
            inputs = {"RELEASE_DIR": directory, "TEAM_ID": self.TEAM,
                      "RELEASE_FEED_URL": self.FEED_URL, "RELEASE_PUBLIC_ED_KEY": self.PUBLIC_KEY}

            def verify(settings):
                return subprocess.run(
                    ["/usr/bin/make", "-s", "release-export", "MODE=verify",
                     *(f"{key}={value}" for key, value in settings.items())], cwd=ROOT,
                    capture_output=True, text=True,
                )

            result = verify(inputs)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("release-export-check: Distribution layout: unexpected payload: fixture-only.txt",
                          result.stderr)
            for key in inputs:
                with self.subTest(missing=key):
                    result = verify({**inputs, key: ""})
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(f"{key} is required", result.stderr)
            self.assertEqual(sentinel.read_bytes(), b"synthetic payload")
            self.assertEqual(list(Path(directory).iterdir()), [app])

    def test_make_archive_and_export_require_authorized_preflight(self):
        for target, mode in (("release-archive", ""), ("release-archive", "authorized"),
                             ("release-archive", "verify"), ("release-export", ""),
                             ("release-export", "authorized"), ("release-export", "offline")):
            with self.subTest(target=target, mode=mode):
                result = subprocess.run(
                    ["/usr/bin/make", "-s", target, f"MODE={mode}", "RELEASE_DIR=",
                     "RELEASE_AUTHORIZED_RECEIPT=fixture-receipt.json"], cwd=ROOT,
                    capture_output=True, text=True,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"{target}: requires the owner-authorized release preflight (task 7.1)",
                              result.stderr)


class PackageTests(unittest.TestCase):
    APP_ID = "00000000-0000-0000-0000-000000000001"
    DMG_ID = "00000000-0000-0000-0000-000000000002"

    def candidate_commit(self):
        return subprocess.check_output(["/usr/bin/git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()

    def canonical_document(self, commit, name):
        return subprocess.check_output(["/usr/bin/git", "show", f"{commit}:docs/legal/{name}"], cwd=ROOT)

    def write_package_binding(self, directory, *, wrong_build=None):
        from release_inputs import ReleaseInputs
        from release_lanes import HALO_BUNDLES
        from release_plan import fixture_plan

        inputs = ReleaseInputs("v0.1.0", "9", self.candidate_commit())
        for name, (location, _) in HALO_BUNDLES.items():
            plist = directory / "Halo.app" / location / "Contents/Info.plist"
            plist.parent.mkdir(parents=True, exist_ok=True)
            plist.write_bytes(plistlib.dumps({"CFBundleShortVersionString": "0.1.0",
                                             "CFBundleVersion": "8" if name == wrong_build else "9"}))
        source = directory / "source-receipt.json"
        source.write_text(json.dumps({"inputs": {"tag": "v0.1.0", "build": "9", "commit": inputs.commit},
                                      "lock_sha256": "0" * 64, "xcode": "fixture", "metal": "fixture"}))
        # The expectation lives outside the candidate and is not derived from its receipt.
        temporary = tempfile.TemporaryDirectory(dir=directory.parent)
        self.addCleanup(temporary.cleanup)
        plan = Path(temporary.name) / "plan.json"
        plan.write_text(json.dumps(fixture_plan(inputs)))
        return plan

    def test_make_local_verify_refuses_reservation_mismatches_before_mount(self):
        for mismatch, diagnostic in (
                ("build", "HaloSpeech: wrong TAG or BUILD; expected 0.1.0 / 9, got 0.1.0 / 8"),
                ("source", "source receipt does not match the release plan"),
                ("plan", "fixture plan does not match requested COMMIT"),
                ("missing plan", "RELEASE_PLAN is required for local package verification")):
            with self.subTest(mismatch=mismatch):
                release, path, _ = self.fixture()
                plan = self.write_package_binding(path, wrong_build="HaloSpeech" if mismatch == "build" else None)
                if mismatch in ("source", "plan"):
                    record = path / "source-receipt.json" if mismatch == "source" else plan
                    payload = json.loads(record.read_text())
                    inputs = payload["inputs"] if mismatch == "source" else payload
                    inputs["commit"] = "f" * 40
                    record.write_text(json.dumps(payload))
                release.notarize_app()
                release.package_dmg()
                result = subprocess.run(
                    ["/usr/bin/make", "-s", "release-verify", "MODE=local", f"RELEASE_DIR={path}",
                     "TEAM_ID=ABCDE12345", f"COMMIT={self.candidate_commit()}",
                     f"RELEASE_PLAN={'' if mismatch == 'missing plan' else plan}",
                     f"RELEASE_FEED_URL={ExportTests.FEED_URL}", f"RELEASE_PUBLIC_ED_KEY={ExportTests.PUBLIC_KEY}"],
                    cwd=ROOT, capture_output=True, text=True,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"release-verify: {diagnostic}", result.stderr)
                self.assertEqual(result.stdout, "")

    def fixture(self, failure=None, *, native_image=False):
        from release_package import PackageRelease, tool_output

        build = ROOT / "build"
        build.mkdir(exist_ok=True)
        # A worktree may link build/ to another volume; packaging refuses a directory reached through a link.
        temp = tempfile.TemporaryDirectory(dir=build.resolve())
        self.addCleanup(temp.cleanup)
        path = Path(temp.name)
        app = path / "Halo.app"
        app.mkdir()
        (app / "payload").write_bytes(b"signed synthetic app")
        resources = app / "Contents/Resources"
        resources.mkdir(parents=True)
        commit = self.candidate_commit()
        for name in ("privacy.md", "terms.md"):
            (resources / name).write_bytes(self.canonical_document(commit, name))
        (path / "ThirdPartyNotices.txt").write_bytes(b"fixture licenses")
        calls = []
        logs = {}

        def tool(*args):
            calls.append(args)
            tool_name = Path(args[0]).name
            if tool_name == "hdiutil" and native_image:
                if args[1] == "create" and failure == "changed image stage":
                    stage = args[args.index("-srcfolder") + 1]
                    (stage / "Halo.app/payload").write_bytes(b"other signed app")
                return tool_output(*args)
            if tool_name == "ditto":
                if "-c" in args:
                    args[-1].write_bytes(b"submission zip")
                elif args[-2].is_dir():
                    shutil.copytree(args[-2], args[-1], symlinks=True)
                else:
                    shutil.copyfile(args[-2], args[-1])
            elif args[1:3] == ("notarytool", "submit"):
                artifact = args[3]
                submission = self.APP_ID if artifact.suffix == ".zip" else self.DMG_ID
                if failure == ("unavailable", submission):
                    raise subprocess.CalledProcessError(1, args, stderr="fixture secret must not be printed")
                status = "Invalid" if failure == ("rejected", submission) else "Accepted"
                logs[submission] = {"status": status, "jobId": submission,
                                    "sha256": hashlib.sha256(artifact.read_bytes()).hexdigest()}
                return json.dumps({"id": submission, "status": status})
            elif args[1:3] == ("notarytool", "log"):
                if failure == "wrong log digest":
                    return json.dumps({**logs[args[3]], "sha256": "0" * 64})
                return json.dumps(logs[args[3]])
            elif args[1:3] == ("stapler", "staple"):
                output = args[-1]
                if output.is_dir():
                    (output / "ticket").write_bytes(b"app ticket")
                elif not native_image:
                    output.write_bytes(output.read_bytes() + b"+dmg ticket")
            elif args[1:3] == ("stapler", "validate"):
                if failure == ("missing ticket", args[-1].suffix):
                    raise subprocess.CalledProcessError(1, args)
            elif tool_name == "hdiutil" and args[1] == "create":
                origin = args[args.index("-srcfolder") + 1]
                self.assertTrue((origin / "Halo.app/ticket").is_file())
                self.assertEqual((origin / "Applications").readlink(), Path("/Applications"))
                self.assertEqual((origin / "ThirdPartyNotices.txt").read_bytes(), b"fixture licenses")
                args[-1].write_bytes(b"image")
            elif tool_name == "codesign" and args[1] == "--sign":
                if not native_image:
                    args[-1].write_bytes(args[-1].read_bytes() + b"+signature")
            elif tool_name == "codesign" and args[1] == "--display":
                return "TeamIdentifier=ABCDE12345\nTimestamp=fixture\n"
            elif tool_name == "hdiutil" and args[1] == "attach":
                mount = args[args.index("-mountpoint") + 1]
                shutil.copytree(app, mount / "Halo.app")
                (mount / "Applications").symlink_to("/Applications")
                shutil.copyfile(path / "ThirdPartyNotices.txt", mount / "ThirdPartyNotices.txt")
                if failure == "changed mounted app":
                    (mount / "Halo.app/payload").write_bytes(b"other signed app")
            return ""

        release = PackageRelease(path, "ABCDE12345", profile="fixture-profile", identity="fixture-identity",
                                 feed_url=ExportTests.FEED_URL, public_key=ExportTests.PUBLIC_KEY, tool=tool,
                                 check_app=lambda app, team, **trust: calls.append(("check export", app, team, trust)))
        return release, path, calls

    def test_make_targets_require_explicit_candidate_directory(self):
        for stage in ("release-app-notary", "release-dmg", "release-verify"):
            with self.subTest(stage=stage):
                result = subprocess.run(["/usr/bin/make", "-s", stage, "RELEASE_DIR="], cwd=ROOT,
                                        capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("RELEASE_DIR is required", result.stderr)

    def test_notary_commands_refuse_before_running_packaging_tools(self):
        from release_package import main

        _, path, _ = self.fixture()
        offline = path / "NON-PROMOTABLE.json"
        offline.write_text(json.dumps({"mode": "offline-fixture", "promotable": False}))
        credentials = {"RELEASE_DIR": str(path), "TEAM_ID": "ABCDE12345",
                       "NOTARY_PROFILE": "fixture-profile", "DMG_SIGN_IDENTITY": "fixture-identity"}
        for stage in ("release-app-notary", "release-dmg"):
            for receipt in ("", str(offline)):
                stderr = io.StringIO()
                with self.subTest(stage=stage, receipt=bool(receipt)), \
                        patch.dict(os.environ, {**credentials, "RELEASE_AUTHORIZED_RECEIPT": receipt}, clear=True), \
                        patch.object(sys, "argv", ["release_package.py", stage]), \
                        patch("release_package.PackageRelease") as release, redirect_stderr(stderr):
                    with self.assertRaises(SystemExit) as error:
                        main()
                    self.assertEqual(error.exception.code, 1)
                    self.assertIn("requires the owner-authorized release preflight", stderr.getvalue())
                    release.assert_not_called()

    def test_local_verify_refuses_redirected_candidate_directory(self):
        _, path, _ = self.fixture()
        external = path / "external"
        candidate = external / "candidate"
        candidate.mkdir(parents=True)
        sentinel = candidate / "sentinel"
        sentinel.write_bytes(b"untouched")
        alias = path / "alias"
        for target, suffix in ((candidate, ""), (external, "candidate")):
            with self.subTest(target=target):
                alias.symlink_to(target, target_is_directory=True)
                result = subprocess.run(
                    ["/usr/bin/make", "-s", "release-verify", "MODE=local", f"RELEASE_DIR={alias / suffix}",
                     "TEAM_ID=ABCDE12345", f"COMMIT={self.candidate_commit()}",
                     f"RELEASE_FEED_URL={ExportTests.FEED_URL}", f"RELEASE_PUBLIC_ED_KEY={ExportTests.PUBLIC_KEY}"],
                    cwd=ROOT, capture_output=True, text=True,
                )
                alias.unlink()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("RELEASE_DIR must not traverse symlinks", result.stderr)
                self.assertEqual(set(candidate.iterdir()), {sentinel})
                self.assertEqual(sentinel.read_bytes(), b"untouched")

    def test_package_writers_refuse_shared_or_replaced_candidate_root(self):
        for operation in ("notarize_app", "package_dmg"):
            with self.subTest(operation=operation):
                release, path, calls = self.fixture()
                path.chmod(0o770)
                with self.assertRaisesRegex(ValueError, "owned private candidate directory"):
                    getattr(release, operation)()
                self.assertEqual(calls, [])
                path.chmod(0o700)
                with tempfile.TemporaryDirectory(dir=path.parent) as parked:
                    original = Path(parked) / "original"
                    path.rename(original)
                    path.mkdir(mode=0o700)
                    with self.assertRaisesRegex(ValueError, "candidate directory changed"):
                        getattr(release, operation)()
                    self.assertEqual(calls, [])
                    self.assertEqual(list(path.iterdir()), [])

    def test_readback_refuses_scratch_inside_candidate(self):
        release, path, calls = self.fixture()
        plan = self.write_package_binding(path)
        release.notarize_app()
        release.package_dmg()
        calls.clear()
        entries = set(path.iterdir())
        with patch("release_package.tempfile.gettempdir", return_value=str(path)):
            with self.assertRaisesRegex(ValueError, "mount scratch must be outside RELEASE_DIR"):
                release.verify(commit=self.candidate_commit(), plan_path=plan)
        self.assertFalse(any(call[:2] == ("/usr/bin/hdiutil", "attach") for call in calls))
        self.assertEqual(set(path.iterdir()), entries)

    def test_local_verify_dispatches_without_notary_authorization(self):
        from release_package import app_fingerprint, main

        release, path, calls = self.fixture()
        plan = self.write_package_binding(path)
        release.notarize_app()
        release.package_dmg()
        calls.clear()
        stdout = io.StringIO()
        with patch.dict(os.environ, {"RELEASE_DIR": str(path), "TEAM_ID": "ABCDE12345",
                                     "COMMIT": self.candidate_commit(), "RELEASE_PLAN": str(plan),
                                     "RELEASE_FEED_URL": ExportTests.FEED_URL,
                                     "RELEASE_PUBLIC_ED_KEY": ExportTests.PUBLIC_KEY}, clear=True), \
                patch.object(sys, "argv", ["release_package.py", "release-verify"]), \
                patch("release_package.PackageRelease", return_value=release) as package, redirect_stdout(stdout):
            main()
        package.assert_called_once_with(path, "ABCDE12345", feed_url=ExportTests.FEED_URL,
                                        public_key=ExportTests.PUBLIC_KEY)
        export_calls = [call for call in calls if call[0] == "check export"]
        self.assertEqual(len(export_calls), 2)
        self.assertEqual(export_calls[0][1], path.resolve() / "Halo.app")
        mounted_app = export_calls[1][1]
        self.assertEqual(mounted_app.parent.name, "mount")
        self.assertNotIn(path.resolve(), mounted_app.parents)
        self.assertFalse(mounted_app.parent.parent.exists())
        for _, _, _, trust in export_calls:
            self.assertEqual(trust, {"feed_url": ExportTests.FEED_URL, "public_key": ExportTests.PUBLIC_KEY})
        self.assertIn("ok release-verify: local package only", stdout.getvalue())
        receipt = json.loads(stdout.getvalue().splitlines()[0])
        self.assertEqual(receipt["commit"], self.candidate_commit())
        self.assertEqual((receipt["tag"], receipt["build"]), ("v0.1.0", "9"))
        self.assertIs(receipt["promotable"], False)
        self.assertEqual(receipt["app_sha256"], app_fingerprint(release.app))
        self.assertEqual(receipt["dmg_sha256"], hashlib.sha256(release.dmg.read_bytes()).hexdigest())
        expected = {name: hashlib.sha256(self.canonical_document(receipt["commit"], name)).hexdigest()
                    for name in ("privacy.md", "terms.md")}
        self.assertEqual(receipt["legal_hashes"], {"canonical": expected, "mounted": expected})
        self.assertTrue(any(call[:2] == ("/usr/bin/hdiutil", "attach") for call in calls))
        self.assertFalse(any(call[1:2] == ("notarytool",) for call in calls))

    def test_two_notarizations_and_final_stapled_digest(self):
        release, path, calls = self.fixture()
        plan = self.write_package_binding(path)
        release.notarize_app()
        release.package_dmg()
        receipt = release.verify(commit=self.candidate_commit(), plan_path=plan)
        self.assertEqual(receipt["app_submission_id"], self.APP_ID)
        self.assertEqual(receipt["dmg_submission_id"], self.DMG_ID)
        self.assertEqual(receipt["dmg_sha256"], hashlib.sha256(b"image+signature+dmg ticket").hexdigest())
        self.assertEqual((path / "Halo.dmg").read_bytes(), b"image+signature+dmg ticket")
        self.assertEqual([call[3].suffix for call in calls if call[1:3] == ("notarytool", "submit")], [".zip", ".dmg"])
        self.assertEqual(sum(call[:2] == ("/usr/bin/hdiutil", "detach") for call in calls), 2)

    def local_release(self, release, path):
        from release_package import local_release

        return local_release(path, "ABCDE12345", "fixture-profile", "fixture-identity", tool=release.tool,
                             check_app=lambda app, team, notices: release.check_app(app, team))

    def test_local_release_packages_the_release_lane_and_resumes_without_resubmitting_the_app(self):
        for failure, submissions in ((None, [".zip", ".dmg"]), (("rejected", self.DMG_ID), [".zip", ".dmg", ".dmg"])):
            with self.subTest(failure=failure):
                release, path, calls = self.fixture(failure)
                (path / "Halo.app/Contents/Info.plist").write_bytes(
                    plistlib.dumps({"CFBundleShortVersionString": "0.0.1"}))
                if failure:
                    with self.assertRaisesRegex(ValueError, f"not accepted; .*notarytool log {self.DMG_ID}"):
                        self.local_release(release, path)
                    self.assertTrue(release.app_receipt.is_file())
                    self.assertFalse((path / "Halo-0.0.1.dmg").exists())
                    tool = release.tool

                    def accept(*args):
                        output = tool(*args)
                        # The retried image is accepted; its log answers for the bytes just submitted.
                        return output.replace("Invalid", "Accepted") if args[1:2] == ("notarytool",) else output

                    release.tool = accept
                image, receipt = self.local_release(release, path)
                self.assertEqual(image, release.directory / "Halo-0.0.1.dmg")
                self.assertTrue(image.samefile(release.dmg))
                self.assertEqual(receipt["dmg_sha256"], hashlib.sha256(image.read_bytes()).hexdigest())
                self.assertEqual([call[3].suffix for call in calls if call[1:3] == ("notarytool", "submit")], submissions)
                # The Release lane has no updater trust to check.
                self.assertTrue(all(call[3] == {} for call in calls if call[0] == "check export"))
                self.assertEqual(sum(call[0] == "/usr/sbin/spctl" for call in calls), 1)
                # Nothing marks the output as a promotable candidate.
                self.assertFalse((path / "source-receipt.json").exists())

    def test_local_signature_checks_without_notary_or_feed_inputs(self):
        from release_package import app_fingerprint, main

        release, path, _ = self.fixture()
        stdout = io.StringIO()
        with patch.dict(os.environ, {"RELEASE_DIR": str(path), "TEAM_ID": "ABCDE12345"}, clear=True), \
                patch.object(sys, "argv", ["release_package.py", "release-local-signature"]), \
                patch("release_package.check_local_release") as verify, \
                patch("release_package.PackageRelease.run") as run, \
                patch("release_package.local_release") as package, redirect_stdout(stdout):
            main()
        verify.assert_called_once_with(release.app, "ABCDE12345", release.notices)
        run.assert_called_once_with("/usr/bin/codesign", "--verify", "--deep", "--strict", release.app)
        package.assert_not_called()
        self.assertIn(f"sha256={app_fingerprint(release.app)}", stdout.getvalue())
        self.assertFalse(release.app_receipt.exists())
        self.assertFalse(release.dmg.exists())

    def test_sign_only_preserves_an_existing_output_directory(self):
        release, path, _ = self.fixture()
        before = set(path.iterdir())
        result = subprocess.run(
            [ROOT / "Scripts/release-local.sh", "--sign-only", release.app, path],
            env={"TEAM_ID": "ABCDE12345", "SIGN_IDENTITY": "fixture-identity"}, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("--sign-only requires a new output directory", result.stderr)
        self.assertEqual(set(path.iterdir()), before)

    def test_sign_only_rejects_an_empty_or_nested_output(self):
        release, _, _ = self.fixture()
        inside = release.app / "Contents" / "nested" / "out"
        outputs = [("", "requires a built Halo.app and a new output directory"),
                   (inside, "must be outside the source app")]
        alias = release.app.with_name(release.app.name.swapcase())
        if alias.exists() and alias.samefile(release.app):
            outputs.append((alias / inside.relative_to(release.app), "must be outside the source app"))
        for output, error in outputs:
            with self.subTest(output=output):
                result = subprocess.run(
                    [ROOT / "Scripts/release-local.sh", "--sign-only", release.app, output],
                    env={"TEAM_ID": "ABCDE12345", "SIGN_IDENTITY": "fixture-identity"},
                    capture_output=True, text=True)
                self.assertEqual(result.returncode, 1)
                self.assertIn(error, result.stderr)
        self.assertFalse((release.app / "Contents" / "nested").exists())

    def test_local_release_requires_credentials_and_a_version(self):
        release, path, calls = self.fixture()
        with self.assertRaisesRegex(ValueError, "cannot read Info.plist"):
            self.local_release(release, path)
        (path / "Halo.app/Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "0.0.1"}))
        result = subprocess.run(
            [sys.executable, "-I", "-B", ROOT / "Scripts/release_package.py", "release-local"],
            env={"RELEASE_DIR": str(path), "TEAM_ID": "ABCDE12345"}, capture_output=True, text=True)
        self.assertEqual((result.returncode, result.stdout), (1, ""))
        self.assertIn("release-local: NOTARY_PROFILE is required", result.stderr)
        self.assertFalse(any(call[1:2] == ("notarytool",) for call in calls))

    def test_app_retry_finishes_same_stapled_bundle_after_receipt_interruption(self):
        from release_package import PackageRelease, app_fingerprint

        release, _, calls = self.fixture()
        link = os.link

        def interrupt(source, destination, *args, **kwargs):
            if destination == release.app_receipt:
                raise OSError("fixture interrupted before app receipt publication")
            return link(source, destination, *args, **kwargs)

        with patch("release_package.os.link", side_effect=interrupt):
            with self.assertRaisesRegex(OSError, "fixture interrupted"):
                release.notarize_app()
        self.assertFalse(release.app_receipt.exists())
        with self.assertRaisesRegex(ValueError, "missing app-notary.json"):
            release.package_dmg()
        self.assertEqual((release.app / "ticket").read_bytes(), b"app ticket")
        stapled = (release.app.stat().st_ino, app_fingerprint(release.app))
        calls.clear()
        retry = PackageRelease(release.directory, release.team, profile=release.profile,
                               feed_url=release.feed_url, public_key=release.public_key,
                               tool=release.tool, check_app=release.check_app)
        receipt = retry.notarize_app()
        self.assertEqual((retry.app.stat().st_ino, app_fingerprint(retry.app)), stapled)
        self.assertEqual(receipt, retry.verified_app_receipt())
        self.assertEqual(receipt["submission_id"], self.APP_ID)
        self.assertFalse((retry.directory / ".app-pending").exists())
        with self.assertRaisesRegex(ValueError, "app-notary.json already exists"):
            retry.notarize_app()
        self.assertFalse(any(call[1:2] == ("notarytool",) or call[1:3] == ("stapler", "staple") for call in calls))

    def test_app_retry_refuses_same_bytes_from_another_bundle(self):
        release, path, calls = self.fixture()
        with patch("release_package.os.link", side_effect=OSError("fixture interrupted")):
            with self.assertRaisesRegex(OSError, "fixture interrupted"):
                release.notarize_app()
        release.app.rename(path / "displaced.app")
        shutil.copytree(path / "displaced.app", release.app, symlinks=True)
        replacement = release.app.stat().st_ino
        calls.clear()
        with self.assertRaisesRegex(ValueError, "does not belong to the pending app package"):
            release.notarize_app()
        self.assertEqual(release.app.stat().st_ino, replacement)
        self.assertFalse(release.app_receipt.exists())
        self.assertFalse(any(call[1:2] == ("notarytool",) or call[1:3] == ("stapler", "staple") for call in calls))

    def test_app_retry_uses_staged_bundle_if_install_was_interrupted(self):
        from release_package import app_fingerprint

        release, _, calls = self.fixture()
        original = (release.app.stat().st_ino, app_fingerprint(release.app))
        with patch("release_package.swap_bundles", side_effect=OSError("fixture interrupted")):
            with self.assertRaisesRegex(OSError, "fixture interrupted"):
                release.notarize_app()
        self.assertEqual((release.app.stat().st_ino, app_fingerprint(release.app)), original)
        self.assertFalse(release.app_receipt.exists())
        calls.clear()
        receipt = release.notarize_app()
        self.assertNotEqual(release.app.stat().st_ino, original[0])
        self.assertEqual((release.app / "ticket").read_bytes(), b"app ticket")
        self.assertEqual(receipt, release.verified_app_receipt())
        self.assertFalse(any(call[1:2] == ("notarytool",) or call[1:3] == ("stapler", "staple") for call in calls))

    def test_app_failed_staple_validation_preserves_original_export(self):
        from release_package import app_fingerprint

        release, _, calls = self.fixture(("missing ticket", ".app"))
        original = (release.app.stat().st_ino, app_fingerprint(release.app))
        with self.assertRaisesRegex(ValueError, "stapler validate failed"):
            release.notarize_app()
        self.assertEqual((release.app.stat().st_ino, app_fingerprint(release.app)), original)
        self.assertFalse(release.app_receipt.exists())
        self.assertFalse((release.directory / ".app-pending").exists())
        self.assertTrue(any(call[1:3] == ("stapler", "staple") for call in calls))

    def test_rejected_or_unavailable_notary_stops_before_stapling(self):
        for failure, diagnostic in (("rejected", "not accepted"), ("unavailable", "notarytool submit failed")):
            with self.subTest(failure=failure):
                release, path, calls = self.fixture((failure, self.APP_ID))
                with self.assertRaisesRegex(ValueError, diagnostic) as error:
                    release.notarize_app()
                # Only a submission ID leaves the tool's output, so the log can be read.
                self.assertEqual(f"notarytool log {self.APP_ID}" in str(error.exception), failure == "rejected")
                self.assertNotIn("secret", str(error.exception))
                self.assertFalse(any(call[1:3] == ("stapler", "staple") for call in calls))
                self.assertFalse((path / "app-notary.json").exists())

    def test_notary_log_for_different_bytes_prevents_stapling(self):
        release, path, calls = self.fixture("wrong log digest")
        with self.assertRaisesRegex(ValueError, "notary log does not match the submitted bytes"):
            release.notarize_app()
        self.assertFalse(any(call[1:3] == ("stapler", "staple") for call in calls))
        self.assertFalse((path / "app-notary.json").exists())

    def test_missing_ticket_prevents_receipt(self):
        release, path, _ = self.fixture(("missing ticket", ".dmg"))
        release.notarize_app()
        with self.assertRaisesRegex(ValueError, "stapler validate failed"):
            release.package_dmg()
        self.assertFalse((path / "Halo.dmg").exists())
        self.assertFalse((path / "dmg-notary.json").exists())

    def test_mounted_readback_mismatch_prevents_receipt(self):
        release, path, calls = self.fixture("changed mounted app")
        release.notarize_app()
        with self.assertRaisesRegex(ValueError, "mounted app does not match"):
            release.package_dmg()
        self.assertTrue(any(call[:2] == ("/usr/bin/hdiutil", "detach") for call in calls))
        self.assertFalse((path / "Halo.dmg").exists())

    def test_verify_rejects_self_consistent_legal_bytes_not_in_candidate_commit(self):
        from release_package import main

        release, path, calls = self.fixture(native_image=True)
        plan = self.write_package_binding(path)
        commit = self.candidate_commit()
        resources = path / "Halo.app/Contents/Resources"
        # The app and mounted copy agree, but both have the wrong Terms.
        (resources / "terms.md").write_bytes(b"Terms from a different candidate")
        release.notarize_app()
        release.package_dmg()
        calls.clear()
        stderr = io.StringIO()
        with patch.dict(os.environ, {"RELEASE_DIR": str(path), "TEAM_ID": "ABCDE12345", "COMMIT": commit,
                                     "RELEASE_PLAN": str(plan),
                                     "RELEASE_FEED_URL": ExportTests.FEED_URL,
                                     "RELEASE_PUBLIC_ED_KEY": ExportTests.PUBLIC_KEY}, clear=True), \
                patch.object(sys, "argv", ["release_package.py", "release-verify"]), \
                patch("release_package.PackageRelease", return_value=release), redirect_stderr(stderr), \
                redirect_stdout(io.StringIO()):
            with self.assertRaises(SystemExit) as error:
                main()
        self.assertEqual(error.exception.code, 1)
        self.assertIn("mounted legal document does not match candidate commit: terms.md", stderr.getvalue())
        self.assertTrue(any(call[:2] == ("/usr/bin/hdiutil", "detach") for call in calls))

    def test_verify_rejects_changed_dmg_without_renotarizing(self):
        release, path, calls = self.fixture()
        plan = self.write_package_binding(path)
        release.notarize_app()
        release.package_dmg()
        (path / "Halo.dmg").write_bytes(b"another payload")
        calls.clear()
        with self.assertRaisesRegex(ValueError, "DMG differs from"):
            release.verify(commit=self.candidate_commit(), plan_path=plan)
        self.assertFalse(any(call[1:2] == ("notarytool",) for call in calls))

    def test_native_image_retry_finishes_the_same_verified_bytes(self):
        from release_package import PackageRelease

        release, path, calls = self.fixture(native_image=True)
        plan = self.write_package_binding(path)
        release.notarize_app()
        link = os.link

        def interrupt(source, destination, *args, **kwargs):
            if destination == release.dmg_receipt:
                raise OSError("fixture interrupted before receipt publication")
            return link(source, destination, *args, **kwargs)

        with patch("release_package.os.link", side_effect=interrupt):
            with self.assertRaisesRegex(OSError, "fixture interrupted"):
                release.package_dmg()

        original = release.dmg.read_bytes()
        inode = release.dmg.stat().st_ino
        self.assertFalse(release.dmg_receipt.exists())
        with self.assertRaisesRegex(ValueError, "missing dmg-notary.json"):
            release.verify(commit=self.candidate_commit(), plan_path=plan)
        calls.clear()
        release = PackageRelease(release.directory, release.team, feed_url=release.feed_url,
                                 public_key=release.public_key, profile=release.profile,
                                 identity=release.identity, tool=release.tool, check_app=release.check_app)
        receipt = release.package_dmg()
        self.assertEqual(release.dmg.read_bytes(), original)
        self.assertEqual(release.dmg.stat().st_ino, inode)
        self.assertEqual(receipt["dmg_sha256"], hashlib.sha256(original).hexdigest())
        verified = release.verify(commit=self.candidate_commit(), plan_path=plan)
        self.assertEqual(verified["dmg_sha256"], receipt["dmg_sha256"])
        self.assertFalse((release.directory / ".dmg-pending").exists())
        self.assertFalse(any(call[1:2] in (("create",), ("--sign",), ("notarytool",))
                             or call[1:3] == ("stapler", "staple") for call in calls))

    def test_retry_refuses_an_existing_image_from_another_candidate(self):
        release, _, calls = self.fixture()
        release.notarize_app()
        link = os.link

        def collide(source, destination, *args, **kwargs):
            if destination == release.dmg:
                with destination.open("xb") as output:
                    # Same bytes, but not the staged artifact installed by this transaction.
                    output.write(source.read_bytes())
            return link(source, destination, *args, **kwargs)

        with patch("release_package.os.link", side_effect=collide):
            with self.assertRaises(FileExistsError):
                release.package_dmg()
        inode = release.dmg.stat().st_ino
        calls.clear()
        with self.assertRaisesRegex(ValueError, "does not belong to the pending package"):
            release.package_dmg()
        self.assertEqual(release.dmg.stat().st_ino, inode)
        self.assertFalse(release.dmg_receipt.exists())
        self.assertFalse(any(call[1:2] == ("notarytool",) for call in calls))

    def hold_the_mounted_volume(self, release):
        """Keep a file open on each volume the release mounts, as Gatekeeper or Spotlight can."""
        tool = release.tool
        mounts = []

        def holding(*args):
            output = tool(*args)
            if args[:2] == ("/usr/bin/hdiutil", "attach"):
                mounts.append(args[args.index("-mountpoint") + 1])
                held = (mounts[-1] / "ThirdPartyNotices.txt").open("rb")
                self.addCleanup(held.close)
            return output

        release.tool = holding
        return mounts

    def test_native_readback_ejects_a_volume_that_is_still_in_use(self):
        release, _, calls = self.fixture(native_image=True)
        release.notarize_app()
        mounts = self.hold_the_mounted_volume(release)
        with patch("release_package.DETACH_WAIT", 0):
            release.package_dmg()
        self.assertEqual([call[2:] for call in calls if call[:2] == ("/usr/bin/hdiutil", "detach")],
                         [(mounts[0],), ("-force", mounts[0])])
        self.assertFalse(mounts[0].parent.exists())
        self.assertTrue(release.dmg_receipt.is_file())

    def test_native_readback_names_a_volume_it_cannot_eject(self):
        release, _, _ = self.fixture(native_image=True)
        release.notarize_app()
        mounts = self.hold_the_mounted_volume(release)
        tool = release.tool

        def stuck(*args):
            if args[:2] == ("/usr/bin/hdiutil", "detach"):
                raise subprocess.CalledProcessError(16, args)
            return tool(*args)

        release.tool = stuck
        with patch("release_package.DETACH_WAIT", 0), \
                self.assertRaisesRegex(ValueError, "hdiutil detach failed; eject the volume at .*/mount by hand"):
            release.package_dmg()
        self.assertTrue(os.path.ismount(mounts[0]))
        subprocess.run(["/usr/bin/hdiutil", "detach", "-quiet", "-force", mounts[0]], check=True)
        shutil.rmtree(mounts[0].parent)

    def test_native_readback_rejects_bytes_changed_in_the_image_stage(self):
        release, _, calls = self.fixture("changed image stage", native_image=True)
        release.notarize_app()
        with self.assertRaisesRegex(ValueError, "mounted app does not match"):
            release.package_dmg()
        self.assertTrue(any(call[:2] == ("/usr/bin/hdiutil", "detach") for call in calls))
        self.assertFalse(release.dmg.exists())
        self.assertFalse(release.dmg_receipt.exists())


class AcceptanceTests(unittest.TestCase):
    checks = {
        "offline-feasibility": ("feed-quiescence", "enclosure-quiescence", "restart-policy"),
        "accessibility": ("approved-controls", "offline-disabled-state"),
        "protected-storage": ("storage-protections", "backup-restore", "key-recovery", "peer-admission"),
        "install": ("clean-subject", "quarantined-offline-launch", "service-model-loads", "permissions-update"),
        "updates": ("offline-egress", "producer-receipts", "staging-upgrade", "signed-feed-rejections",
                    "trust-rotation", "production-bytes"),
        "performance": ("launch", "idle-cpu", "first-relocation"),
    }

    def receipt(self, case):
        return {"schema": 1, "case": case, "status": "passed",
                "checks": dict.fromkeys(self.checks[case], "passed")}

    def test_dispatches_each_case_to_its_own_stub(self):
        from release_acceptance import Driver, run_acceptance

        calls = []

        def run(case):
            calls.append(case)
            return self.receipt(case)

        drivers = {case: Driver(lambda: (), lambda case=case: run(case)) for case in self.checks}
        for case in self.checks:
            with self.subTest(case=case):
                self.assertEqual(run_acceptance(case, drivers), self.receipt(case))
        self.assertEqual(calls, list(self.checks))

    def test_rejects_unknown_case_even_if_a_driver_is_registered(self):
        from release_acceptance import Driver, run_acceptance

        def unexpected():
            self.fail("unknown cases must not reach a driver")

        with self.assertRaisesRegex(ValueError, "unknown acceptance case"):
            run_acceptance("unknown", {"unknown": Driver(unexpected, unexpected)})

    def test_missing_prerequisite_stops_before_driver_runs(self):
        from release_acceptance import Driver, run_acceptance

        def unexpected():
            self.fail("missing prerequisites must prevent the acceptance run")

        driver = Driver(lambda: ("clean subject",), unexpected)
        with self.assertRaisesRegex(ValueError, "missing prerequisites: clean subject"):
            run_acceptance("install", {"install": driver})

    def test_rejects_incomplete_failed_and_cross_case_receipts(self):
        from release_acceptance import Driver, run_acceptance

        for case, checks in self.checks.items():
            for check in checks:
                receipt = self.receipt(case)
                del receipt["checks"][check]
                with self.subTest(case=case, missing=check), self.assertRaisesRegex(ValueError, "incomplete receipt"):
                    run_acceptance(case, {case: Driver(lambda: (), lambda: receipt)})
        for receipt in (
            None,
            self.receipt("updates"),
            {**self.receipt("install"), "schema": True},
            {**self.receipt("install"), "status": "skipped"},
            {**self.receipt("install"), "checks": {**self.receipt("install")["checks"], "clean-subject": "failed"}},
        ):
            with self.subTest(receipt=receipt), self.assertRaisesRegex(ValueError, "incomplete receipt"):
                run_acceptance("install", {"install": Driver(lambda: (), lambda: receipt)})

    def test_make_entry_point_refuses_live_cases_and_unknown_selectors(self):
        for case, message in (
            *((case, "no live driver registered") for case in self.checks),
            ("unknown", "unknown acceptance case"),
            ("", "unknown acceptance case"),
        ):
            with self.subTest(case=case):
                result = subprocess.run(["make", "release-acceptance", f"CASE={case}"], cwd=ROOT,
                                        capture_output=True, text=True, check=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)


class ReleaseInputTests(unittest.TestCase):
    def setUp(self):
        fixtures = ROOT / "build"
        fixtures.mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=fixtures)
        self.addCleanup(temporary.cleanup)
        self.stage = Path(temporary.name)
        self.commit = "a" * 40

    def run_plan(self, *, tag="v0.1.0", build="9", commit=None, watermark="8", mode="fixture", ledger=None):
        return subprocess.run(
            ["make", "--no-print-directory", "release-plan", f"MODE={mode}",
             f"TAG={tag}", f"BUILD={build}", f"COMMIT={commit if commit is not None else self.commit}",
             f"RELEASE_LEDGER={self.stage / 'candidate ledger.db' if ledger is None else ledger}",
             f"PUBLISHED_WATERMARK={watermark}"],
            cwd=ROOT, capture_output=True, text=True, check=False,
        )

    def test_plan_reserves_once_and_reuses_exact_bundle_and_feed_inputs(self):
        from contextlib import closing
        import sqlite3

        first = self.run_plan()
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertEqual(json.loads(first.stdout), {
            "mode": "fixture", "promotable": False, "tag": "v0.1.0", "build": "9", "commit": self.commit,
            "bundle_settings": {"MARKETING_VERSION": "0.1.0", "CURRENT_PROJECT_VERSION": "9"},
            "appcast": {"shortVersionString": "0.1.0", "version": "9"},
        })
        retry = self.run_plan(watermark="10")
        self.assertEqual(retry.returncode, 0, retry.stderr)
        self.assertEqual(retry.stdout, first.stdout)
        with closing(sqlite3.connect(self.stage / "candidate ledger.db")) as db:
            self.assertEqual(db.execute("SELECT tag, build, sha FROM reservations").fetchall(),
                             [("v0.1.0", "9", self.commit)])

    def test_offline_archive_uses_reserved_nondefault_bundle_settings(self):
        from contextlib import redirect_stdout
        from io import StringIO
        import os
        from unittest.mock import patch
        import release_preflight as offline

        tag, build = "v1.2.3", "49"
        reservation = self.run_plan(tag=tag, build=build)
        self.assertEqual(reservation.returncode, 0, reservation.stderr)
        plan = self.stage / "plan.json"
        plan.write_text(reservation.stdout)
        stage = self.stage / "workspace"
        lock = (ROOT / offline.LOCK).read_bytes()
        settings = ["MARKETING_VERSION=1.2.3", "CURRENT_PROJECT_VERSION=49"]
        metadata = {name: {"CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "49"}
                    for name in ("Halo", "HaloSpeech", "HaloLLM")}

        def stage_source(commit, source):
            self.assertEqual(commit, self.commit)
            (source / offline.LOCK).parent.mkdir(parents=True)
            (source / offline.LOCK).write_bytes(lock)
            (source / "Halo.xcodeproj/project.pbxproj").write_text("")

        def show_settings(*command, cwd):
            self.assertEqual(list(command[-4:]), [*settings, "-showBuildSettings", "-json"])
            return json.dumps([{"target": "HaloDistribution", "buildSettings": {
                "MARKETING_VERSION": "1.2.3", "CURRENT_PROJECT_VERSION": "49",
            }}]).encode()

        def invoke(command, **kwargs):
            if "-archivePath" in command:
                self.assertEqual(command[-7:-5], settings)
                self.assertIn("CODE_SIGNING_ALLOWED=NO", command)
                command[-1].mkdir()
            if "-dv" in command:
                return subprocess.CompletedProcess(command, 0, stderr="TeamIdentifier=not set\nSignature=adhoc")
            return subprocess.CompletedProcess(command, 1 if "--verify" in command else 0)

        with patch.dict(os.environ, TAG=tag, BUILD=build, COMMIT=self.commit, RELEASE_PLAN=str(plan)), \
                patch.object(offline, "compiler_inputs", return_value=lock), \
                patch.object(offline, "stage_cache"), patch.object(offline, "verify_cache"), \
                patch.object(offline, "toolchain", return_value={"xcode": "fixture", "metal": "fixture"}), \
                patch("mlx_backport.check_sources", return_value=False), patch("mlx_backport.apply_backport"), \
                patch("mlx_backport.build_receipt", return_value={"verified": True}), \
                patch.object(offline, "stage_source", side_effect=stage_source), \
                patch.object(offline, "output", side_effect=show_settings), \
                patch.object(offline, "inspect_lane", return_value=(metadata, {}, {})), \
                patch.object(offline, "lane_problems", return_value=[]), \
                patch.object(subprocess, "run", side_effect=invoke), redirect_stdout(StringIO()):
            offline.build_offline("release-offline", stage)
        receipt = json.loads((stage / "OfflineFixture.xcarchive/NON-PROMOTABLE.json").read_bytes())
        self.assertIs(receipt["promotable"], False)
        self.assertEqual(receipt["mlx"], {"verified": True})
        self.assertEqual((receipt["tag"], receipt["build"], receipt["commit"]), (tag, build, self.commit))

    def test_offline_refuses_plan_that_does_not_match_requested_reservation(self):
        import os
        from unittest.mock import patch
        import release_preflight as offline

        result = self.run_plan()
        self.assertEqual(result.returncode, 0, result.stderr)
        reserved = json.loads(result.stdout)
        plan = self.stage / "plan.json"
        for invalid in (reserved, {**reserved, "build": "10", "promotable": True},
                        {**reserved, "build": "10", "promotable": 0},
                        {**reserved, "build": "10"}):
            with self.subTest(plan=invalid):
                plan.write_text(json.dumps(invalid))
                with patch.dict(os.environ, TAG="v0.1.0", BUILD="10", COMMIT=self.commit, RELEASE_PLAN=str(plan)), \
                        patch.object(offline, "compiler_inputs", side_effect=AssertionError("preparation started")):
                    with self.assertRaisesRegex(ValueError, "fixture plan does not match"):
                        offline.build_offline("release-offline", self.stage / "workspace")

    def test_plan_refuses_retag_and_stale_build_without_emitting_candidate(self):
        first = self.run_plan()
        self.assertEqual(first.returncode, 0, first.stderr)
        for kwargs, message in (({"commit": "b" * 40}, "already reserved"),
                                ({"tag": "v0.1.1", "build": "9"}, "watermark"),
                                ({"tag": "v0.1.1", "build": "10", "watermark": "10"}, "watermark")):
            with self.subTest(kwargs=kwargs):
                result = self.run_plan(**kwargs)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertEqual(result.stdout, "")
        next_plan = self.run_plan(tag="v0.1.1", build="10", watermark="9")
        self.assertEqual(next_plan.returncode, 0, next_plan.stderr)

    def test_plan_requires_fixture_mode_and_explicit_ledger_and_watermark(self):
        for kwargs, message in (({"mode": "authorized"}, "only fixture mode"),
                                ({"ledger": ""}, "RELEASE_LEDGER is required"),
                                ({"watermark": ""}, "invalid published build watermark")):
            with self.subTest(kwargs=kwargs):
                result = self.run_plan(**kwargs)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertEqual(list(self.stage.iterdir()), [])

    def test_rejects_malformed_release_inputs(self):
        from release_inputs import ReleaseInputs

        for tag in ("0.1.0", "v01.1.0", "v1.01.0", "v1.1.01", "v1.2.3-rc.1", "v1.2.3+meta", "v1.2.3\n"):
            with self.subTest(tag=tag), self.assertRaisesRegex(ValueError, "TAG"):
                ReleaseInputs(tag, "1", self.commit)
        with self.assertRaisesRegex(ValueError, "BUILD"):
            ReleaseInputs("v1.0.0", "01", self.commit)
        with self.assertRaisesRegex(ValueError, "COMMIT"):
            ReleaseInputs("v1.0.0", "1", self.commit.upper())

    def test_exact_retry_keeps_the_persisted_reservation(self):
        from release_inputs import ReleaseInputs, reserve

        ledger = self.stage / "reservations.db"
        first = ReleaseInputs("v0.1.0", "9", self.commit)
        second = ReleaseInputs("v0.1.1", "10", "b" * 40)
        self.assertEqual(reserve(ledger, first, published_watermark="8"), first)
        self.assertEqual(reserve(ledger, second, published_watermark="9"), second)
        self.assertEqual(reserve(ledger, first, published_watermark="10"), first)

    def test_rejects_retags_and_stale_counters(self):
        from release_inputs import ReleaseInputs, reserve

        ledger = self.stage / "reservations.db"
        first = ReleaseInputs("v0.1.0", "10", self.commit)
        with self.assertRaisesRegex(ValueError, "watermark"):
            reserve(ledger, first, published_watermark="10")
        reserve(ledger, first, published_watermark="0")
        for build, sha in (("10", "b" * 40), ("11", self.commit)):
            with self.subTest(build=build), self.assertRaisesRegex(ValueError, "already reserved"):
                reserve(ledger, ReleaseInputs(first.tag, build, sha), published_watermark="0")
        for build in ("9", "10"):
            with self.subTest(build=build), self.assertRaisesRegex(ValueError, "watermark"):
                reserve(ledger, ReleaseInputs("v0.1.1", build, "b" * 40), published_watermark="0")
        self.assertEqual(reserve(ledger, first, published_watermark="0"), first)

    def test_rejects_mismatched_or_missing_bundle_metadata(self):
        from release_inputs import ReleaseInputs, check_bundle_builds

        inputs = ReleaseInputs("v0.1.0", "1", self.commit)
        metadata = {name: {"CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "1"}
                    for name in ("Halo", "HaloSpeech", "HaloLLM")}
        check_bundle_builds(inputs, metadata)
        for name, key in (("Halo", "CFBundleVersion"), ("HaloSpeech", "CFBundleShortVersionString"),
                          ("HaloLLM", "CFBundleVersion")):
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, f"{name}: wrong TAG or BUILD"):
                check_bundle_builds(inputs, {**metadata, name: {**metadata[name], key: "2"}})
        del metadata["HaloLLM"]
        with self.assertRaisesRegex(ValueError, "HaloLLM: missing"):
            check_bundle_builds(inputs, metadata)

    def test_rejects_mismatched_update_metadata(self):
        from release_appcast import approved_enclosure
        from release_inputs import ReleaseInputs

        inputs = ReleaseInputs("v0.1.0", "1", self.commit)
        url = "https://example.invalid/releases/v0.1.0/Halo.dmg"
        feed = f'''<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel><item><sparkle:shortVersionString>0.1.0</sparkle:shortVersionString>
          <sparkle:version>1</sparkle:version><sparkle:minimumSystemVersion>26.0.0</sparkle:minimumSystemVersion>
          <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
          <enclosure url="{url}" length="5"/></item></channel></rss>'''.encode()
        self.assertEqual(approved_enclosure(feed, inputs, 5), url)
        for original, replacement, field in (
            (b"<sparkle:version>1", b"<sparkle:version>2", "version"),
            (b"<sparkle:shortVersionString>0.1.0</sparkle:shortVersionString>", b"", "shortVersionString"),
        ):
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, rf"exactly one {field} matching"):
                approved_enclosure(feed.replace(original, replacement, 1), inputs, 5)

    def test_rejects_mismatched_source_or_artifact_receipts(self):
        from release_inputs import ReleaseInputs, SourceReceipt, artifact_receipt, check_receipts

        inputs = ReleaseInputs("v0.1.0", "1", self.commit)
        source = SourceReceipt(inputs, "b" * 64, "fixture-xcode", "fixture-metal")
        feed_url, public_key = "https://example.invalid/appcast.xml", "fixture-ed-key"
        dmg, feed = self.stage / "Halo.dmg", self.stage / "appcast.xml"
        dmg.write_bytes(b"fixture disk image")
        feed.write_bytes(b"fixture feed")
        expected = artifact_receipt(source, feed_url, public_key, dmg, feed)
        self.assertEqual(expected.dmg_sha256, hashlib.sha256(dmg.read_bytes()).hexdigest())
        self.assertEqual(expected.feed_sha256, hashlib.sha256(feed.read_bytes()).hexdigest())
        check_receipts(source, feed_url, public_key, dmg, feed, source, expected)

        changed = SourceReceipt(ReleaseInputs(inputs.tag, inputs.build, "c" * 40),
                                source.lock_sha256, source.xcode, source.metal)
        with self.assertRaisesRegex(ValueError, "source receipt"):
            check_receipts(source, feed_url, public_key, dmg, feed, changed, expected)
        with self.assertRaisesRegex(ValueError, "artifact receipt"):
            check_receipts(source, feed_url, public_key, dmg, feed, source,
                           artifact_receipt(changed, feed_url, public_key, dmg, feed))
        with self.assertRaisesRegex(ValueError, "artifact receipt"):
            check_receipts(source, feed_url, "another key", dmg, feed, source, expected)
        for artifact in (dmg, feed):
            original = artifact.read_bytes()
            artifact.write_bytes(b"changed bytes")
            with self.subTest(artifact=artifact.name), self.assertRaisesRegex(ValueError, "artifact receipt"):
                check_receipts(source, feed_url, public_key, dmg, feed, source, expected)
            artifact.write_bytes(original)


class ApprovalFixture(unittest.TestCase):
    def setUp(self):
        fixtures = ROOT / "build"
        fixtures.mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=fixtures)
        self.addCleanup(temporary.cleanup)
        self.stage = Path(temporary.name)
        source = {"inputs": {"tag": "v0.1.0", "build": "7", "commit": "a" * 40},
                  "lock_sha256": "b" * 64, "xcode": "fixture-xcode", "metal": "fixture-metal"}
        self.write("source-receipt.json", source)
        self.plist = self.stage / "Halo.app/Contents/Info.plist"
        self.info = {"CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "7",
                     "SUFeedURL": "https://example.invalid/appcast.xml", "SUPublicEDKey": "fixture-ed-key"}
        for path in (self.plist, self.plist.parent / "XPCServices/HaloSpeech.xpc/Contents/Info.plist",
                     self.plist.parent / "XPCServices/HaloLLM.xpc/Contents/Info.plist"):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(plistlib.dumps(self.info))
        for name in ("Halo.dmg", "appcast.xml"):
            (self.stage / name).write_bytes(f"synthetic {name}".encode())
        self.binding = {"source": source, "feed_url": self.info["SUFeedURL"],
                        "public_key": self.info["SUPublicEDKey"],
                        "dmg_sha256": hashlib.sha256((self.stage / "Halo.dmg").read_bytes()).hexdigest(),
                        "feed_sha256": hashlib.sha256((self.stage / "appcast.xml").read_bytes()).hexdigest()}
        hashes = {"privacy.md": "c" * 64, "terms.md": "d" * 64}
        self.write_gate("legal", legal_hashes={"canonical": hashes, "mounted": hashes})
        self.write_gate("qa")

    def write(self, name, payload):
        path = self.stage / name
        path.write_text(json.dumps(payload))
        return hashlib.sha256(path.read_bytes()).hexdigest()

    def write_gate(self, gate, **extra):
        evidence = self.write(f"{gate}-evidence.json", {
            "schema": 1, "gate": gate, "status": "passed", "binding": self.binding, **extra,
        })
        self.write(f"{gate}-approval.json", {
            "schema": 1, "gate": gate, "status": "approved", "binding": self.binding,
            "evidence_sha256": evidence,
        })


class ApprovalTests(ApprovalFixture):
    def run_gate(self, gate="", mode="fixture"):
        return subprocess.run(["make", "release-verify-approval", f"RELEASE_DIR={self.stage}",
                               f"MODE={mode}", f"GATE={gate}"], cwd=ROOT, capture_output=True, text=True)

    def assert_refused(self, result, reason):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(reason, result.stderr)

    def test_complete_candidate_checks_both_gates_without_writes(self):
        before = {p: p.read_bytes() for p in self.stage.rglob("*") if p.is_file()}
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("full fixture verified; no release authorization", result.stdout)
        self.assertEqual({p: p.read_bytes() for p in self.stage.rglob("*") if p.is_file()}, before)

    def test_selectors_do_not_substitute_for_full_verification(self):
        for gate, other in (("legal", "qa"), ("qa", "legal")):
            with self.subTest(gate=gate):
                approval = self.stage / f"{other}-approval.json"
                original = approval.read_bytes()
                approval.unlink()
                result = self.run_gate(gate)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"{gate} fixture verified", result.stdout)
                self.assert_refused(self.run_gate(), f"{other}-approval.json")
                approval.write_bytes(original)
        self.assert_refused(self.run_gate("unknown"), "unknown approval gate")

    def test_missing_or_replaced_evidence_is_refused(self):
        path = self.stage / "qa-evidence.json"
        original = path.read_bytes()
        path.unlink()
        self.assert_refused(self.run_gate("qa"), path.name)
        path.write_bytes(original + b"\n")
        self.assert_refused(self.run_gate("qa"), "evidence digest")

    def test_rejects_receipt_for_different_candidate_even_with_matching_evidence_digest(self):
        self.binding = {**self.binding, "feed_sha256": "e" * 64}
        self.write_gate("qa")
        self.assert_refused(self.run_gate("qa"), "artifact receipt does not match")

    def test_rejects_approval_for_different_source(self):
        path = self.stage / "qa-approval.json"
        approval = json.loads(path.read_bytes())
        approval["binding"]["source"]["inputs"]["commit"] = "e" * 40
        self.write(path.name, approval)
        self.assert_refused(self.run_gate("qa"), "source receipt does not match")

    def test_rejects_changed_candidate_bytes_or_embedded_trust(self):
        for name in ("Halo.dmg", "appcast.xml"):
            with self.subTest(artifact=name):
                path = self.stage / name
                original = path.read_bytes()
                path.write_bytes(original + b"changed")
                self.assert_refused(self.run_gate(), "artifact receipt does not match")
                path.write_bytes(original)
        for key, changed in (("SUFeedURL", "https://example.invalid/other.xml"),
                             ("SUPublicEDKey", "other-key")):
            with self.subTest(key=key):
                self.plist.write_bytes(plistlib.dumps({**self.info, key: changed}))
                self.assert_refused(self.run_gate(), "artifact receipt does not match")

    def test_rejects_mismatched_mounted_legal_hashes(self):
        self.write_gate("legal", legal_hashes={"canonical": {"privacy.md": "a" * 64, "terms.md": "b" * 64},
                                               "mounted": {"privacy.md": "a" * 64, "terms.md": "c" * 64}})
        self.assert_refused(self.run_gate("legal"), "legal hashes do not match")

    def test_synthetic_receipts_do_not_pass_as_live_approval(self):
        self.assert_refused(self.run_gate(mode=""), "trusted live approval inputs are not registered")


class PublishedTests(ApprovalFixture):
    def setUp(self):
        from release_lanes import OFFLINE_UPDATER

        super().setUp()
        self.readback = self.stage / "readback"
        self.readback.mkdir()
        self.info = {**OFFLINE_UPDATER, **self.info}
        self.plist.write_bytes(plistlib.dumps(self.info))
        self.dmg_url = "https://example.invalid/releases/download/v0.1.0/Halo.dmg"
        self.routes = {"feed_url": self.info["SUFeedURL"], "dmg_url": self.dmg_url}
        self.dmg = (self.stage / "Halo.dmg").read_bytes()
        self.feed = f'''<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel><item><sparkle:shortVersionString>0.1.0</sparkle:shortVersionString>
          <sparkle:version>7</sparkle:version>
          <sparkle:minimumSystemVersion>26.0.0</sparkle:minimumSystemVersion>
          <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
          <enclosure url="{self.dmg_url}" length="{len(self.dmg)}"/>
          </item><item><sparkle:shortVersionString>0.0.1</sparkle:shortVersionString>
          <sparkle:version>6</sparkle:version>
          <sparkle:minimumSystemVersion>26.0.0</sparkle:minimumSystemVersion>
          <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
          <enclosure url="https://example.invalid/releases/download/v0.0.1/Halo.dmg" length="50"/>
          </item></channel></rss>'''.encode()
        self.bind_feed(self.feed)
        (self.readback / "Halo.dmg").write_bytes(self.dmg)
        (self.readback / "Info.plist").write_bytes(plistlib.dumps(self.info))
        (self.readback / "responses.json").write_text(json.dumps(self.routes))

    def bind_feed(self, feed):
        (self.stage / "appcast.xml").write_bytes(feed)
        self.binding["feed_sha256"] = hashlib.sha256(feed).hexdigest()
        hashes = {"privacy.md": "c" * 64, "terms.md": "d" * 64}
        self.write_gate("legal", legal_hashes={"canonical": hashes, "mounted": hashes})
        self.write_gate("qa")
        (self.readback / "appcast.xml").write_bytes(feed)

    def run_verify(self, *, readback=None):
        return subprocess.run(["make", "release-verify", "MODE=published", f"RELEASE_DIR={self.stage}",
                               f"PUBLISHED_READBACK_DIR={self.readback if readback is None else readback}"],
                              cwd=ROOT, capture_output=True, text=True)

    def assert_refused(self, reason, **kwargs):
        result = self.run_verify(**kwargs)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(reason, result.stderr)

    def test_exact_readback_passes_without_writes(self):
        before = {p: p.read_bytes() for p in self.stage.rglob("*") if p.is_file()}
        result = self.run_verify()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("published readback fixture only", result.stdout)
        self.assertEqual({p: p.read_bytes() for p in self.stage.rglob("*") if p.is_file()}, before)

    def test_refuses_changed_served_bytes(self):
        for name, content, reason in (("appcast.xml", self.feed, "served feed digest"),
                                       ("Halo.dmg", self.dmg, "served DMG digest")):
            with self.subTest(name=name):
                path = self.readback / name
                path.write_bytes(b"X" + content[1:])
                self.assert_refused(reason)
                path.write_bytes(content)
        (self.readback / "Halo.dmg").write_bytes(self.dmg[:-1])
        self.assert_refused("served DMG length")

    def test_refuses_wrong_client_metadata(self):
        for key, wrong in (("CFBundleVersion", "8"), ("CFBundleShortVersionString", "0.2.0"),
                           ("SUFeedURL", "https://example.invalid/other.xml"), ("SUPublicEDKey", "wrong"),
                           ("SURequireSignedFeed", False), ("SUVerifyUpdateBeforeExtraction", 1),
                           ("SUSignedFeedFailureExpirationInterval", False), ("SUAllowsAutomaticUpdates", True)):
            with self.subTest(key=key):
                (self.readback / "Info.plist").write_bytes(plistlib.dumps({**self.info, key: wrong}))
                self.assert_refused(f"client metadata: {key}")

    def test_refuses_malformed_feed_url_even_when_approved_metadata_and_route_match(self):
        for authority in ("example.invalid:abc", "example.invalid:65536", "example.invalid:0",
                          "example.inva\tlid", "example.invalid\\", "example.invalid:"):
            with self.subTest(authority=authority):
                url = f"https://{authority}/appcast.xml"
                self.binding["feed_url"] = url
                info = plistlib.dumps({**self.info, "SUFeedURL": url})
                self.plist.write_bytes(info)
                (self.readback / "Info.plist").write_bytes(info)
                (self.readback / "responses.json").write_text(json.dumps({**self.routes, "feed_url": url}))
                self.bind_feed(self.feed)
                self.assert_refused("expected HTTPS release URL")

    def test_refuses_wrong_or_duplicate_eligibility_even_when_hashes_match(self):
        for field, correct, wrong in (("minimumSystemVersion", "26.0.0", "25.0.0"),
                                      ("hardwareRequirements", "arm64", "x86_64"),
                                      ("shortVersionString", "0.1.0", "0.2.0"),
                                      ("version", "7", "8")):
            def element(value):
                return f"<sparkle:{field}>{value}</sparkle:{field}>".encode()

            for replacement in (element(wrong), element(correct) + element(wrong), b""):
                with self.subTest(field=field, replacement=replacement):
                    self.bind_feed(self.feed.replace(element(correct), replacement, 1))
                    self.assert_refused(field)

    def test_refuses_newer_or_noncanonical_history_even_when_hashes_match(self):
        older = self.feed[self.feed.rindex(b"<item>"):self.feed.index(b"</channel>")]
        for replacement, reason in (
            (older.replace(b">6<", b">10<"), "build exceeds the approved build"),
            (older.replace(b">6<", b">06<"), "canonical stable version and build"),
            (older.replace(b">0.0.1<", b">0.0.1-beta<"), "canonical stable version and build"),
            (older + older.replace(b">0.0.1<", b">0.0.2<"), "duplicate appcast build"),
            (older + older.replace(b">6<", b">5<"), "duplicate appcast version"),
        ):
            with self.subTest(reason=reason, replacement=replacement):
                self.bind_feed(self.feed.replace(older, replacement, 1))
                self.assert_refused(reason)

    def test_refuses_noncanonical_enclosure_even_when_hashes_and_route_match(self):
        for url in (self.dmg_url.replace("Halo.dmg", "Other.dmg"),
                    self.dmg_url.replace("v0.1.0/", "v0.1.0/subdir/"),
                    self.dmg_url.replace("download/", "download/../"),
                    self.dmg_url.replace("download/", "download/%2e%2e/"),
                    self.dmg_url.replace("download/", "download//"),
                    self.dmg_url.replace("example.invalid", "example.invalid:abc"),
                    self.dmg_url.replace("example.invalid", "example.invalid:0"),
                    self.dmg_url + "?"):
            with self.subTest(url=url):
                self.bind_feed(self.feed.replace(self.dmg_url.encode(), url.encode(), 1))
                (self.readback / "responses.json").write_text(json.dumps({**self.routes, "dmg_url": url}))
                self.assert_refused("per-tag HTTPS")

    def test_refuses_ambiguous_candidate_or_enclosure_even_when_hashes_match(self):
        enclosure = f'<enclosure url="{self.dmg_url}" length="{len(self.dmg)}"/>'.encode()
        for replacement in (enclosure * 2, enclosure.replace(b'length="', b'length="0')):
            with self.subTest(enclosure=replacement):
                self.bind_feed(self.feed.replace(enclosure, replacement, 1))
                self.assert_refused("appcast enclosure must match")
        start = self.feed.index(b"<item>")
        end = self.feed.index(b"</item>", start) + len(b"</item>")
        for field in (b"<sparkle:version>7", b"<sparkle:shortVersionString>0.1.0"):
            with self.subTest(retains_other_identifier=field):
                shadow = self.feed[start:end].replace(field, field + b"1")
                self.bind_feed(self.feed[:end] + shadow + self.feed[end:])
                self.assert_refused("expected one appcast item")

    def test_refuses_unavailable_or_wrong_url_readback(self):
        for name in ("responses.json", "appcast.xml", "Halo.dmg", "Info.plist"):
            with self.subTest(name=name):
                path = self.readback / name
                original = path.read_bytes()
                path.unlink()
                self.assert_refused("readback unavailable")
                path.write_bytes(original)
        for key in ("feed_url", "dmg_url"):
            with self.subTest(key=key):
                (self.readback / "responses.json").write_text(json.dumps({**self.routes, key: "https://example.invalid/wrong"}))
                self.assert_refused("readback unavailable")

    def test_requires_both_approvals_before_using_readback(self):
        (self.stage / "qa-approval.json").unlink()
        self.assert_refused("qa-approval.json", readback=self.readback / "absent")

    def test_refuses_live_readback_without_authorized_provider(self):
        self.assert_refused("trusted live published readback is not registered", readback="")


class PromotionTests(ApprovalFixture):
    def setUp(self):
        super().setUp()
        self.feed = f'''<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel><item><sparkle:shortVersionString>0.1.0</sparkle:shortVersionString>
          <sparkle:version>7</sparkle:version>
          <sparkle:minimumSystemVersion>26.0.0</sparkle:minimumSystemVersion>
          <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
          <enclosure url="https://example.invalid/releases/download/v0.1.0/Halo.dmg"
                     length="{(self.stage / 'Halo.dmg').stat().st_size}"/>
          </item></channel></rss>'''.encode()
        self.bind_feed(self.feed)
        self.entry = {"event": "workflow_dispatch", "protected_tag": True, "environment_approved": True,
                      "tag": "v0.1.0", "commit": "a" * 40,
                      "expected": {"generation": None, "build_watermark": "0"}}
        self.write("promotion-request.json", self.entry)
        self.write("promotion-live.json", self.entry["expected"])

    def bind_feed(self, feed):
        (self.stage / "appcast.xml").write_bytes(feed)
        self.binding["feed_sha256"] = hashlib.sha256(feed).hexdigest()
        hashes = {"privacy.md": "c" * 64, "terms.md": "d" * 64}
        self.write_gate("legal", legal_hashes={"canonical": hashes, "mounted": hashes})
        self.write_gate("qa")

    def run_promotion(self, mode="fixture"):
        return subprocess.run(["make", "release-promote", f"MODE={mode}", f"RELEASE_DIR={self.stage}"],
                              cwd=ROOT, capture_output=True, text=True)

    def assert_refused(self, reason, **kwargs):
        result = self.run_promotion(**kwargs)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(reason, result.stderr)

    def test_fresh_approved_candidate_passes_read_only_admission(self):
        for state in (self.entry["expected"], {"generation": "existing-feed", "build_watermark": "6"}):
            with self.subTest(state=state):
                self.write("promotion-request.json", {**self.entry, "expected": state})
                self.write("promotion-live.json", state)
                before = {p: p.read_bytes() for p in self.stage.rglob("*") if p.is_file()}
                result = self.run_promotion()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("promotion admission fixture only; nothing published", result.stdout)
                self.assertEqual({p: p.read_bytes() for p in self.stage.rglob("*") if p.is_file()}, before)

    def test_refuses_pr_nightly_unprotected_and_unapproved_entries(self):
        for changes in ({"event": "pull_request"}, {"event": "schedule"}, {"protected_tag": False},
                        {"environment_approved": False}, {"environment_approved": 1}):
            with self.subTest(changes=changes):
                self.write("promotion-request.json", {**self.entry, **changes})
                self.assert_refused("protected stable-tag dispatch with environment approval")

    def test_refuses_changed_commit_or_candidate_bytes(self):
        self.write("promotion-request.json", {**self.entry, "commit": "f" * 40})
        self.assert_refused("dispatch tag or commit differs from the approval")
        self.write("promotion-request.json", self.entry)
        for name in ("Halo.dmg", "appcast.xml"):
            with self.subTest(name=name):
                path = self.stage / name
                original = path.read_bytes()
                path.write_bytes(b"X" + original[1:])
                self.assert_refused("artifact receipt does not match")
                path.write_bytes(original)
        (self.stage / "qa-approval.json").unlink()
        self.assert_refused("qa-approval.json")

    def test_refuses_stale_generation_or_watermark_and_nonincreasing_build(self):
        for state in ({"generation": "new-feed", "build_watermark": "0"},
                      {"generation": None, "build_watermark": "6"}):
            with self.subTest(state=state):
                self.write("promotion-live.json", state)
                self.assert_refused("live generation or build watermark changed")
        for watermark in ("7", "10"):
            with self.subTest(watermark=watermark):
                state = {"generation": "new-feed", "build_watermark": watermark}
                self.write("promotion-request.json", {**self.entry, "expected": state})
                self.write("promotion-live.json", state)
                self.assert_refused("candidate build must exceed the live watermark")

    def test_refuses_live_promotion_even_with_complete_fixture(self):
        self.assert_refused("trusted live promotion is not registered", mode="")

    def test_runs_local_promotion_transaction_without_changing_fixture_files(self):
        before = {p: p.read_bytes() for p in self.stage.rglob("*") if p.is_file()}
        result = self.run_promotion(mode="fixture-transaction")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("fixture transaction verified; nothing published remotely", result.stdout)
        self.assertEqual({p: p.read_bytes() for p in self.stage.rglob("*") if p.is_file()}, before)

    def test_refuses_ineligible_approved_feed_before_mutating_store(self):
        from release_promotion import FixturePromotionStore, promote_fixture

        item = self.feed[self.feed.index(b"<item>"):self.feed.index(b"</channel>")]
        newer = item.replace(b"0.1.0", b"0.2.0").replace(b">7<", b">10<")
        for feed, reason in ((b"not an appcast", "approved appcast is not valid XML"),
                             (self.feed.replace(b">arm64<", b">x86_64<"), "hardwareRequirements"),
                             (self.feed.replace(b"</channel>", newer + b"</channel>"),
                              "build exceeds the approved build")):
            with self.subTest(reason=reason):
                self.bind_feed(feed)
                for mode in ("fixture", "fixture-transaction"):
                    with self.subTest(mode=mode):
                        self.assert_refused(reason, mode=mode)
                store = FixturePromotionStore(None, "0")
                with self.assertRaisesRegex(ValueError, reason):
                    promote_fixture(self.stage, store)
                self.assertEqual(store.state(), (None, "0"))
                self.assertIsNone(store.feed)
                with self.assertRaises(KeyError):
                    store.read_asset("v0.1.0")

    def test_promotes_bound_asset_before_feed_and_keeps_same_tag_immutable(self):
        from release_promotion import FixturePromotionStore, promote_fixture

        store = FixturePromotionStore(None, "0")
        generation = promote_fixture(self.stage, store)
        self.assertIsNotNone(generation)
        self.assertEqual(store.state(), (generation, "7"))
        self.assertEqual(store.read_asset("v0.1.0"), (self.stage / "Halo.dmg").read_bytes())
        self.assertEqual(store.feed, (self.stage / "appcast.xml").read_bytes())

        conflict = FixturePromotionStore(None, "0")
        conflict.create_asset("v0.1.0", b"previous same-tag artifact")
        with self.assertRaisesRegex(ValueError, "same-tag asset"):
            promote_fixture(self.stage, conflict)
        self.assertEqual(conflict.read_asset("v0.1.0"), b"previous same-tag artifact")
        self.assertEqual(conflict.state(), (None, "0"))
        self.assertIsNone(conflict.feed)

    def test_bad_asset_readback_leaves_old_feed_and_allows_exact_retry(self):
        from release_promotion import FixturePromotionStore, promote_fixture

        class BadReadback(FixturePromotionStore):
            replacement = None

            def read_asset(self, tag):
                actual = super().read_asset(tag)
                return actual if self.replacement is None else self.replacement

        state = {"generation": "old-feed", "build_watermark": "6"}
        prior = b"prior feed bytes"
        expected = {**state, "prior_feed_sha256": hashlib.sha256(prior).hexdigest()}
        self.write("promotion-request.json", {**self.entry, "expected": expected})
        self.write("promotion-live.json", state)
        dmg = (self.stage / "Halo.dmg").read_bytes()
        store = BadReadback("old-feed", "6", prior)
        for bad in (dmg[:-1], b"X" + dmg[1:]):
            with self.subTest(bad=bad):
                store.replacement = bad
                with self.assertRaisesRegex(ValueError, "asset readback"):
                    promote_fixture(self.stage, store)
                self.assertEqual(store.state(), ("old-feed", "6"))
                self.assertEqual(store.feed, prior)
        store.replacement = None
        self.assertEqual(store.read_asset("v0.1.0"), dmg)
        generation = promote_fixture(self.stage, store)
        self.assertEqual(store.state(), (generation, "7"))
        self.assertEqual(store.feed, (self.stage / "appcast.xml").read_bytes())

    def test_compares_state_after_entering_promotion_lock(self):
        from contextlib import contextmanager
        from release_promotion import FixturePromotionStore, promote_fixture

        class RacingStore(FixturePromotionStore):
            @contextmanager
            def locked(self):
                with super().locked():
                    self.compare_and_swap_feed((None, "0"), "6", b"winner feed")
                    yield

        store = RacingStore(None, "0")
        with self.assertRaisesRegex(ValueError, "live generation or build watermark changed"):
            promote_fixture(self.stage, store)
        self.assertEqual(store.state()[1], "6")
        self.assertEqual(store.feed, b"winner feed")
        with self.assertRaises(KeyError):
            store.read_asset("v0.1.0")

    def test_feed_compare_and_swap_refuses_a_changed_generation(self):
        from release_promotion import FixturePromotionStore

        store = FixturePromotionStore(None, "0")
        with store.locked():
            generation = store.compare_and_swap_feed((None, "0"), "6", b"winner feed")
            with self.assertRaisesRegex(ValueError, "live generation or build watermark changed"):
                store.compare_and_swap_feed((None, "0"), "7", b"stale feed")
        self.assertEqual(store.state(), (generation, "6"))
        self.assertEqual(store.feed, b"winner feed")

    def test_bad_feed_readback_restores_prior_bytes_without_lowering_watermark(self):
        from release_promotion import FixturePromotionStore, promote_fixture

        class BadFeedReadback(FixturePromotionStore):
            fail_read = False

            def read_feed(self):
                if self.fail_read:
                    raise OSError("fixture readback unavailable")
                actual = super().read_feed()
                return b"X" + actual[1:]

        for prior, watermark, fail_read in ((None, "0", True), (b"prior feed bytes\n", "6", False)):
            with self.subTest(prior=prior):
                generation = None if prior is None else "prior-generation"
                state = {"generation": generation, "build_watermark": watermark,
                         "prior_feed_sha256": None if prior is None else hashlib.sha256(prior).hexdigest()}
                self.write("promotion-request.json", {**self.entry, "expected": state})
                store = BadFeedReadback(generation, watermark, prior)
                store.fail_read = fail_read
                with self.assertRaisesRegex(ValueError, "feed readback"):
                    promote_fixture(self.stage, store)
                restored_generation, high_water = store.state()
                self.assertEqual(high_water, "7")
                if prior is None:
                    self.assertIsNone(restored_generation)
                else:
                    self.assertIsNotNone(restored_generation)
                    self.assertNotEqual(restored_generation, generation)
                self.assertEqual(store.feed, prior)
                self.assertEqual(store.read_asset("v0.1.0"), (self.stage / "Halo.dmg").read_bytes())
                self.write("promotion-request.json", {**self.entry, "expected": {
                    "generation": restored_generation, "build_watermark": high_water,
                }})
                with self.assertRaisesRegex(ValueError, "candidate build must exceed"):
                    promote_fixture(self.stage, store)

    def test_failed_feed_readback_does_not_undo_newer_generation(self):
        from release_promotion import FixturePromotionStore, promote_fixture

        class SupersededStore(FixturePromotionStore):
            def read_feed(self):
                # Inject drift at the readback boundary, as an external store could observe.
                self.winner = self.compare_and_swap_feed(self.state(), "8", b"newer feed")
                return b"different served bytes"

        store = SupersededStore(None, "0")
        with self.assertRaisesRegex(ValueError, "rollback refused.*generation or build watermark changed"):
            promote_fixture(self.stage, store)
        self.assertEqual(store.state(), (store.winner, "8"))
        self.assertEqual(store.feed, b"newer feed")

    def test_existing_generation_requires_prior_feed_snapshot_for_transaction(self):
        state = {"generation": "old-feed", "build_watermark": "6"}
        prior = b"prior feed bytes"
        expected = {**state, "prior_feed_sha256": hashlib.sha256(prior).hexdigest()}
        self.write("promotion-request.json", {**self.entry, "expected": expected})
        self.write("promotion-live.json", state)
        self.assert_refused("promotion-live-appcast.xml", mode="fixture-transaction")
        snapshot = self.stage / "promotion-live-appcast.xml"
        snapshot.write_bytes(b"other feed bytes")
        self.assert_refused("prior feed digest does not match", mode="fixture-transaction")
        snapshot.write_bytes(prior)
        result = self.run_promotion(mode="fixture-transaction")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("fixture transaction verified", result.stdout)

    def test_rejects_substituted_prior_bytes_under_lock_before_any_mutation(self):
        from contextlib import contextmanager
        from release_promotion import FixturePromotionStore, promote_fixture

        class SubstitutedSnapshot(FixturePromotionStore):
            @contextmanager
            def locked(self):
                with super().locked():
                    self.feed = b"other feed bytes"
                    yield

        prior = b"prior feed bytes"
        state = {"generation": "old-feed", "build_watermark": "6",
                 "prior_feed_sha256": hashlib.sha256(prior).hexdigest()}
        self.write("promotion-request.json", {**self.entry, "expected": state})
        store = SubstitutedSnapshot("old-feed", "6", prior)
        with self.assertRaisesRegex(ValueError, "prior feed digest does not match"):
            promote_fixture(self.stage, store)
        self.assertEqual(store.state(), ("old-feed", "6"))
        self.assertEqual(store.feed, b"other feed bytes")
        with self.assertRaises(KeyError):
            store.read_asset("v0.1.0")

    def test_requires_canonical_prior_digest_only_for_an_existing_generation(self):
        snapshot = self.stage / "promotion-live-appcast.xml"
        prior = b"prior feed bytes"
        snapshot.write_bytes(prior)
        digest = hashlib.sha256(prior).hexdigest()
        state = {"generation": "old-feed", "build_watermark": "6"}
        self.write("promotion-live.json", {**state, "prior_feed_sha256": digest})
        for fields in ({}, {"prior_feed_sha256": None}, {"prior_feed_sha256": digest.upper()},
                       {"prior_feed_sha256": 42}):
            with self.subTest(fields=fields):
                self.write("promotion-request.json", {**self.entry, "expected": {**state, **fields}})
                self.assert_refused("expected prior feed SHA-256", mode="fixture-transaction")
        state = {"generation": None, "build_watermark": "0"}
        self.write("promotion-live.json", state)
        self.write("promotion-request.json", {**self.entry, "expected": {**state, "prior_feed_sha256": digest}})
        self.assert_refused("prior feed digest must be absent", mode="fixture-transaction")

    def test_requires_explicit_generation_and_canonical_watermark(self):
        for invalid in ({"build_watermark": "0"}, {"generation": None, "build_watermark": "00"},
                        {"generation": "", "build_watermark": "0"}):
            with self.subTest(invalid=invalid):
                self.write("promotion-live.json", invalid)
                self.assert_refused("invalid promotion state")
