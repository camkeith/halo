"""Exercise the Make entry points offline with real gitlinks and a recording xcodebuild."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
FILES = ["mlx/scheduler.h", "mlx/backend/metal/allocator.h", "mlx/backend/metal/allocator.cpp"]
FAKE_XCODE = r'''#!/usr/bin/env python3
import json, os, subprocess, sys, time
from pathlib import Path
args = sys.argv[1:]
def arg(key):
    return args[args.index(key) + 1]
if args == ["-version"]:
    print(os.environ.get("FAKE_XCODE_VERSION", "Xcode 26.0.1\nBuild version 17A400"))
    sys.exit()
packages = Path(arg("-clonedSourcePackagesDirPath"))
if packages == Path(".spm"):
    assert args[0] == "-resolvePackageDependencies" and "-onlyUsePackageVersionsFromResolvedFile" not in args
    if arg("-scheme") == "Distribution":
        assert arg("-packageAuthorizationProvider") == "netrc"
    assert not Path("active").exists()
    Path("maintained").touch()
    sys.exit()
assert args.count("-clonedSourcePackagesDirPath") == 1 and "-onlyUsePackageVersionsFromResolvedFile" in args
if args[0] == "-resolvePackageDependencies":
    with open("resolve.log", "a") as log:
        print(packages, file=log)
    packages.mkdir(exist_ok=True)
    if Path("interrupt").exists():
        sys.exit(17)
    for name in ["mlx-swift", "mlx-swift-lm"]:
        subprocess.run(["git", "-c", "protocol.file.allow=always", "clone", "-q", "--recurse-submodules",
                        str(Path("upstream", name).resolve()), packages / "checkouts" / name], check=True)
    (packages / "workspace-state.json").write_text("{}")
else:
    # Concurrent users of the same output would collide here.
    with open("active", "x"):
        try:
            deadline = time.monotonic() + 8
            while Path("hold").exists():
                if time.monotonic() > deadline:
                    sys.exit(18)
                time.sleep(0.01)
            time.sleep(0.08)
            with open("calls", "a") as log:
                print(json.dumps(args), file=log)
            if "-resultBundlePath" in args:
                Path(arg("-resultBundlePath")).mkdir()
            core = packages / "checkouts/mlx-swift/Source/Cmlx/mlx"
            dd = Path(arg("-derivedDataPath"))
            variant = "Objects-normal-tsan" if "-enableThreadSanitizer" in args else "Objects-normal"
            intermediates = dd / "Build/Intermediates.noindex"
            if args[0] == "archive":
                intermediates /= "ArchiveIntermediates/Distribution/IntermediateBuildFilesPath"
            objects = intermediates / "mlx-swift.build" / arg("-configuration") / "Cmlx.build" / variant / "arm64"
            objects.mkdir(parents=True, exist_ok=True)
            for stem in ["allocator", "scheduler"]:
                sources = [str(p).replace(" ", "\\ ") for p in (core / "mlx").rglob(stem + ".*") if p.is_file()]
                if not Path("warm").exists():
                    (objects / (stem + ".d")).write_text("dependencies: " + " ".join(sources))
                    (objects / (stem + ".o")).write_bytes(stem.encode())
            if Path("reset-in-build").exists():
                subprocess.run(["git", "-C", core, "restore", "."], check=True)
        finally:
            Path("active").unlink()
'''


def git(repo, *args):
    return subprocess.check_output(["git", "-C", repo, *args], text=True).strip()


def write_file(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def repository(path):
    path.mkdir(parents=True)
    git(path, "init", "-q")
    git(path, "config", "user.email", "test@example.invalid")
    git(path, "config", "user.name", "Fixture")


def commit(path):
    git(path, "add", ".")
    git(path, "commit", "-qm", "fixture")
    return git(path, "rev-parse", "HEAD")


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


class GuardedBuild(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="halo mlx fixture ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.env = dict(os.environ, PATH=str(self.root) + ":" + os.environ["PATH"])
        shutil.copy(ROOT / "Makefile", self.root)
        scripts = self.root / "Scripts"
        scripts.mkdir()
        shutil.copy(ROOT / "Scripts/prepare-mlx-build.py", scripts)
        shutil.copy(ROOT / "Scripts/mlx_backport.py", scripts)
        signer = scripts / "dev-signing.sh"
        write_file(signer, '#!/bin/sh\necho "${FIXTURE_SIGNER:-fixture-signer}"\n')
        signer.chmod(0o755)
        xcode = self.root / "xcodebuild"
        write_file(xcode, FAKE_XCODE)
        xcode.chmod(0o755)
        self.lock = self.root / "Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
        self.ordinary = self.root / ".spm/sentinel"
        write_file(self.ordinary, "ordinary cache")
        core = self.root / "upstream/core"
        repository(core)
        for name in FILES:
            write_file(core / name, "before\n")
        core_head = commit(core)
        before = {name: sha(core / name) for name in FILES}
        for name in FILES:
            (core / name).write_text("after\n")
        after = {name: sha(core / name) for name in FILES}
        folder = scripts / "patches/mlx-0.31.4"
        patch = folder / "paired.patch"
        write_file(patch, git(core, "diff") + "\n")
        git(core, "restore", ".")
        pins = {}
        for name in ["mlx-swift", "mlx-swift-lm"]:
            repo = self.root / "upstream" / name
            repository(repo)
            write_file(repo / "Package.swift", "// fixture")
            if name == "mlx-swift":
                git(repo, "-c", "protocol.file.allow=always", "submodule", "add", "-q", str(core), "Source/Cmlx/mlx")
            pins[name] = commit(repo)
        write_file(self.lock, json.dumps({"pins": [{"identity": k, "state": {"revision": v}} for k, v in pins.items()]}))
        write_file(folder / "provenance.json", json.dumps(
            {"pins": pins, "core": core_head, "patch": sha(patch), "before": before, "after": after}))
        git(self.root, "init", "-q")
        git(self.root, "config", "user.email", "test@example.invalid")
        git(self.root, "config", "user.name", "Fixture")
        git(self.root, "add", "Scripts/prepare-mlx-build.py", "Scripts/mlx_backport.py", "Scripts/patches")
        git(self.root, "commit", "-qm", "pin build inputs")
        self.original_lock = sha(self.lock)

    def command(self, *args, success=True, env=None):
        result = subprocess.run(["make", *args], cwd=self.root, env=env or self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout)
        self.assertEqual(sha(self.lock), self.original_lock)
        self.assertEqual(self.ordinary.read_text(), "ordinary cache")
        return result.stdout

    def test_lifecycle(self):
        (self.root / "interrupt").touch()
        self.command("build", success=False)
        (self.root / "interrupt").unlink()
        self.command("build")
        derived = self.root / "build/DerivedData"
        info = json.loads((derived / "mlx-Debug-build.json").read_text())
        stage = Path(info["source"])
        core = stage / "checkouts/mlx-swift/Source/Cmlx/mlx"
        self.assertEqual((core / FILES[0]).read_text(), "after\n")
        self.assertEqual((derived / "signer-Debug").read_text(), "fixture-signer\n")
        services = derived / "Build/Products/Debug/Halo.app/Contents/XPCServices"
        write_file(services / "marker", "previous service")
        (self.root / "warm").touch()
        self.command("test", "BUILD_SETTINGS=-only-testing:HaloLLMEngineTests SWIFT_OPTIMIZATION_LEVEL=-O")
        self.assertEqual(len((self.root / "resolve.log").read_text().splitlines()), 2)
        self.assertEqual(json.loads((derived / "mlx-Debug-test.json").read_text())["compiler"], info["compiler"])
        command = json.loads((self.root / "calls").read_text().splitlines()[-1])
        for arg in ["-only-testing:HaloLLMEngineTests", "SWIFT_OPTIMIZATION_LEVEL=-O", "CODE_SIGN_IDENTITY=fixture-signer"]:
            self.assertIn(arg, command)
        self.assertTrue((self.root / "build/Test.xcresult").exists())
        self.assertTrue((services / "marker").exists())
        self.command("build", env=dict(self.env, FIXTURE_SIGNER="changed-signer"))
        self.assertFalse(services.exists())
        self.command("test-tsan", success=False)  # Only ordinary objects exist in the warm build.
        (self.root / "warm").unlink()
        self.command("test-tsan")
        (self.root / "warm").touch()
        self.command("test-tsan")
        self.assertTrue((self.root / "build/TestTSan.xcresult").exists())
        (core / FILES[0]).write_text("before\n")
        self.command("build", success=False)
        (core / FILES[0]).write_text("after\n")
        (core / "extra-file").touch()
        self.command("build", success=False)
        (core / "extra-file").unlink()
        self.command("build", "BUILD_SETTINGS=-clonedSourcePackagesDirPath .spm", success=False)
        self.command("build", "XCODEBUILD_FLAGS=-clonedSourcePackagesDirPath .spm", success=False)
        self.command("build", "BUILD_SETTINGS=-skipPackageUpdates=NO", success=False)
        (self.root / "reset-in-build").touch()
        self.command("build", success=False)

    def test_release_builds_preserve_policy_and_require_archive_objects(self):
        write_file(self.root / "Scripts/dev-signing.sh", "#!/bin/sh\nexit 99\n")
        self.command("resolve", "SCHEME=Distribution")
        derived = self.root / "build" / "DerivedData"
        for configuration in ("Debug", "Release"):
            self.command("release-lane-build", "CONFIG=" + configuration)
            cmd = json.loads((self.root / "calls").read_text().splitlines()[-1])
            self.assertIn("CODE_SIGNING_ALLOWED=NO", cmd)
            self.assertNotIn("CODE_SIGN_STYLE=Manual", cmd)
            self.assertFalse((derived / ("signer-" + configuration)).exists())
        for override in ("CODE_SIGNING_ALLOWED=YES", "-xcconfig override", "-skipPackageUpdates",
                         "-clonedSourcePackagesDirPath .spm", "-destination other"):
            self.command("release-lane-build", "BUILD_SETTINGS=" + override, success=False)
        archive = ["release-lane-archive", f"LANE_DERIVED={derived}"]
        ordinary = derived / "Build/Intermediates.noindex/mlx-swift.build"
        shutil.copytree(ordinary / "Release", ordinary / "Distribution")
        (self.root / "warm").touch()
        self.assertIn("missing Cmlx compiler evidence", self.command(*archive, success=False))
        (self.root / "warm").unlink()
        self.command(*archive)
        cmd = json.loads((self.root / "calls").read_text().splitlines()[-1])
        for flag in ("ARCHS=arm64", "CODE_SIGNING_ALLOWED=NO", "OTHER_SWIFT_FLAGS=$(inherited) -DHALO_DISTRIBUTION"):
            self.assertIn(flag, cmd)
        receipt = derived / "mlx-Distribution-release-lane-archive.json"
        data = json.loads(receipt.read_bytes())
        deps = derived / data["compiler"]["scheduler"]["directory"] / "scheduler.d"
        deps.write_text(deps.read_text() + " /elsewhere/mlx/scheduler.h")
        (self.root / "warm").touch()
        self.assertIn("unexpected checkout", self.command(*archive, success=False))
        self.assertFalse(receipt.exists())
        patch = self.root / "Scripts/patches/mlx-0.31.4/paired.patch"
        patch.write_bytes(patch.read_bytes() + b"\n")
        manifest = patch.with_name("provenance.json")
        data = json.loads(manifest.read_bytes())
        data["patch"] = sha(patch)
        manifest.write_text(json.dumps(data))
        self.assertIn("MLX build input differs from the requested commit", self.command(*archive, success=False))

    def test_hosted_build_for_testing_keeps_manual_ad_hoc_signing(self):
        write_file(self.root / "Scripts/dev-signing.sh", "#!/bin/sh\nexit 99\n")
        derived = self.root / "build/DerivedData"
        command = ["/usr/bin/python3", "-I", "-B", "Scripts/prepare-mlx-build.py", "build-for-testing", "Debug",
                   str(derived), "-project", "Halo.xcodeproj", "-scheme", "Halo", "-configuration", "Debug",
                   "-derivedDataPath", str(derived), "-destination", "platform=macOS,arch=arm64",
                   "-packageAuthorizationProvider", "netrc", "CODE_SIGN_IDENTITY=-", "CODE_SIGN_STYLE=Manual"]
        subprocess.run(command, cwd=self.root, env=self.env, check=True, capture_output=True)
        cmd = json.loads((self.root / "calls").read_text().splitlines()[-1])
        self.assertEqual(cmd[0], "build-for-testing")
        self.assertIn("CODE_SIGN_IDENTITY=-", cmd)
        self.assertIn("CODE_SIGN_STYLE=Manual", cmd)
        self.assertNotIn("CODE_SIGNING_ALLOWED=NO", cmd)
        self.assertTrue((derived / "mlx-Debug-build-for-testing.json").is_file())
        result = subprocess.run([*command[:-1], "CODE_SIGN_STYLE=Automatic"], cwd=self.root, env=self.env,
                                capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"incorrect release fixture policy", result.stderr)

    def test_output_lock_and_toolchain(self):
        procs = [subprocess.Popen(["make", "test"], cwd=self.root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  env=dict(self.env, FAKE_XCODE_VERSION=version), text=True)
                 for version in ["Xcode 26.0.1 Build 17A400", "Xcode 27.2 Build 27B52"]]
        for proc in procs:
            out, _ = proc.communicate(timeout=30)
            self.assertEqual(proc.returncode, 0, out)
        self.assertEqual(len(set((self.root / "resolve.log").read_text().splitlines())), 2)
        self.assertEqual(sha(self.lock), self.original_lock)

    def test_maintenance_waits_for_build(self):
        self.command("build")
        for action in ("resolve", "clean"):
            (self.root / "hold").touch()
            building = subprocess.Popen(["make", "test"], cwd=self.root, env=self.env,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            deadline = time.monotonic() + 5
            while not (self.root / "active").exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            self.assertTrue((self.root / "active").exists())
            maintenance = subprocess.Popen(["make", action], cwd=self.root, env=self.env,
                                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            try:
                time.sleep(0.2)
                self.assertIsNone(maintenance.poll())
            finally:
                (self.root / "hold").unlink()
            for proc in (building, maintenance):
                out, _ = proc.communicate(timeout=20)
                self.assertEqual(proc.returncode, 0, out)
        self.assertTrue((self.root / "maintained").exists())
        self.assertFalse((self.root / "build").exists())
        self.command("build")


if __name__ == "__main__":
    unittest.main()
