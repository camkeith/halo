"""Release fixture checks. No signing, app launch or network access."""

import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import tarfile
import unittest
from xml.etree import ElementTree
import zipfile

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
        self.assertEqual(embeds, ["HaloDistribution"])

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
        results = {
            "test_release_fixtures.FixtureGateTests.test_unknown_suite": "passed",
            "test_release_fixtures.FixtureGateTests.test_missing_case": "passed",
            "test_release_fixtures.FixtureGateTests.test_skipped_case": "passed",
            "test_release_fixtures.FixtureGateTests.test_failed_case": "passed",
            "test_release_fixtures.FixtureGateTests.test_complete_passing_suite": "passed",
        }
        self.assertEqual(suite_problems("harness", results), [])
