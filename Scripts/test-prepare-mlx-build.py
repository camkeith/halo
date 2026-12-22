"""Exercise the Make entry points offline with real gitlinks and a recording xcodebuild."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shlex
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
    for name in ["mlx-swift", "mlx-swift-lm", "fluidaudio"]:
        checkout = packages / "checkouts" / name
        if not checkout.exists():
            subprocess.run(["git", "-c", "protocol.file.allow=always", "clone", "-q", "--recurse-submodules",
                            str(Path("upstream", name).resolve()), checkout], check=True)
        if Path("interrupt-with-state").exists():
            (packages / "workspace-state.json").write_text("{}")
            sys.exit(17)
    wrapper = packages / "checkouts/mlx-swift"
    if Path("interrupt-before-core").exists():
        subprocess.run(["git", "-C", wrapper, "submodule", "deinit", "-q", "--", "Source/Cmlx/mlx"], check=True)
        (packages / "workspace-state.json").write_text("{}")
        sys.exit(17)
    (packages / "workspace-state.json").write_text("{}")
else:
    if {"-showBuildSettings", "-showBuildSettingsForIndex", "-showdestinations", "-dry-run", "-n"}.intersection(args):
        sys.exit(0)  # Like Xcode settings and dry-run invocations, leave warm compiler objects untouched.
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
            if "-only-testing:HaloSpeechEngineTests/AsrBenchTests" in args:
                assert os.environ["TEST_RUNNER_HALO_BENCH"] == "1"
                assert os.getpriority(os.PRIO_PROCESS, 0) == min(20, int(os.environ["FIXTURE_BASE_NICE"]) + 10)
                plan = json.loads(Path("build/bench/plan.json").read_text())
                run = Path("build/bench/runs") / plan["run"]
                run.mkdir(parents=True, exist_ok=True)
                (run / "executed-plan.json").write_text(json.dumps(plan))
            if "-resultBundlePath" in args:
                Path(arg("-resultBundlePath")).mkdir()
            core = packages / "checkouts/mlx-swift/Source/Cmlx/mlx"
            dd = Path(arg("-derivedDataPath"))
            architecture = os.environ.get("ARCHS", "arm64")
            for i, option in enumerate(args):
                if option == "-destination":
                    architecture = dict(pair.split("=", 1) for pair in args[i + 1].split(",")).get("arch", "arm64")
                elif option == "-arch":
                    architecture = args[i + 1]
                elif option.startswith("ARCHS="):
                    architecture = option.split("=", 1)[1]
            excluded = next((option.split("=", 1)[1] for option in args if option.startswith("EXCLUDED_ARCHS=")),
                            os.environ.get("EXCLUDED_ARCHS", ""))
            valid = next((option.split("=", 1)[1] for option in args if option.startswith("VALID_ARCHS=")),
                         os.environ.get("VALID_ARCHS", "arm64 x86_64"))
            if architecture in excluded.split() or architecture not in valid.split():
                sys.exit(0)  # Xcode can succeed with no architecture to compile, leaving old objects intact.
            variant = "Objects-normal-tsan" if "-enableThreadSanitizer" in args else "Objects-normal"
            root = next((Path(arg.split("=", 1)[1]) for arg in args if arg.startswith("OBJROOT=")),
                        dd / "Build/Intermediates.noindex")
            if args[0] == "archive":
                root /= "ArchiveIntermediates/Distribution/IntermediateBuildFilesPath"
            version = os.environ.get("FAKE_XCODE_VERSION", "Xcode 26.0.1")
            target = "Cmlx-t.build" if version.startswith("Xcode 27.") else "Cmlx.build"
            objects = root / "mlx-swift.build" / arg("-configuration") / target / variant / architecture
            objects.mkdir(parents=True, exist_ok=True)
            for stem in ["allocator", "scheduler"]:
                sources = [str(p).replace(" ", "\\ ") for p in (core / "mlx").rglob(stem + ".*") if p.is_file()]
                # Like Xcode 27, hash the object names of sources that share a base name.
                name = stem + "-" + "a" * 32 if target == "Cmlx-t.build" and stem == "allocator" else stem
                if not Path("warm").exists():
                    (objects / (name + ".d")).write_text("dependencies: " + " ".join(sources))
                    (objects / (name + ".o")).write_bytes(stem.encode())
                    if name != stem:
                        (objects / (stem + "-" + "b" * 32 + ".d")).write_text("dependencies: /other/allocator.h")
                        (objects / (stem + "-" + "b" * 32 + ".o")).write_bytes(b"other")
            if Path("fail-in-build").exists():
                sys.exit(65)
            if Path("edit-in-build").exists():
                (core / "mlx/scheduler.h").write_text("edited\n")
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
        shutil.copy(ROOT / "Scripts/mlx_sources.py", scripts)
        signer = scripts / "dev-signing.sh"
        write_file(signer, '#!/bin/sh\necho "${FIXTURE_SIGNER-fixture-signer}"\n')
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
            write_file(core / name, "pinned\n")
        core_head = commit(core)
        files = {name: sha(core / name) for name in FILES}
        pins = {}
        for name in ["mlx-swift", "mlx-swift-lm", "fluidaudio"]:
            repo = self.root / "upstream" / name
            repository(repo)
            write_file(repo / "Package.swift", "// fixture")
            if name == "mlx-swift":
                git(repo, "-c", "protocol.file.allow=always", "submodule", "add", "-q", str(core), "Source/Cmlx/mlx")
            pins[name] = commit(repo)
        write_file(self.lock, json.dumps({"pins": [{"identity": k, "state": {"revision": v}} for k, v in pins.items()]}))
        self.manifest = scripts / "mlx-sources.json"
        write_file(self.manifest, json.dumps({"pins": pins, "core": core_head, "files": files}))
        git(self.root, "init", "-q")
        git(self.root, "config", "user.email", "test@example.invalid")
        git(self.root, "config", "user.name", "Fixture")
        git(self.root, "add", "Scripts/prepare-mlx-build.py", "Scripts/mlx_sources.py", "Scripts/mlx-sources.json")
        git(self.root, "commit", "-qm", "pin build inputs")
        self.original_lock = sha(self.lock)

    def command(self, *args, success=True, env=None):
        result = subprocess.run(["make", *args], cwd=self.root, env=env or self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout)
        self.assertNotIn("Traceback", result.stdout)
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
        self.assertEqual((core / FILES[0]).read_text(), "pinned\n")
        self.assertEqual((derived / "signer-Debug").read_text(), "fixture-signer\n")
        services = derived / "Build/Products/Debug/Halo.app/Contents/XPCServices"
        plugin = derived / "Build/Products/Debug/Halo.app/Contents/PlugIns/HaloAppTests.xctest"
        write_file(plugin / "Contents/MacOS/HaloAppTests", "stale")
        self.command("build")
        self.assertFalse(plugin.exists())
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
        (core / FILES[0]).write_text("edited\n")
        self.command("build", success=False)
        (core / FILES[0]).write_text("pinned\n")
        (core / "extra-file").touch()
        self.command("build", success=False)
        (core / "extra-file").unlink()
        self.command("build", "BUILD_SETTINGS=-clonedSourcePackagesDirPath .spm", success=False)
        self.command("build", "XCODEBUILD_FLAGS=-clonedSourcePackagesDirPath .spm", success=False)
        self.command("build", "BUILD_SETTINGS=-skipPackageUpdates=NO", success=False)
        (self.root / "fail-in-build").touch()
        self.assertIn("exit status 65", self.command("build", success=False))
        (self.root / "fail-in-build").unlink()
        (self.root / "edit-in-build").touch()
        self.command("build", success=False)

    def build_with_bench_artifact(self):
        self.env["FIXTURE_BASE_NICE"] = str(os.getpriority(os.PRIO_PROCESS, 0))
        git(self.root, "init", "-q")
        git(self.root, "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
            "commit", "-qm", "fixture", "--allow-empty")
        self.command("build")
        packages = Path((self.root / "resolve.log").read_text().strip())
        bundle = packages / "artifacts/fluidaudio/NemoTextProcessing/NemoTextProcessing.xcframework"
        library = bundle / "macos-arm64/libtext.a"
        write_file(library, "fixture library")
        (bundle / "Info.plist").write_bytes(plistlib.dumps({"AvailableLibraries": [
            {"LibraryIdentifier": "macos-arm64", "LibraryPath": "libtext.a", "BinaryPath": "libtext.a",
             "SupportedPlatform": "macos", "SupportedArchitectures": ["arm64"]}]}))
        state = packages / "workspace-state.json"
        state.write_text(json.dumps({"object": {"artifacts": [
            {"path": str(bundle), "targetName": "NemoTextProcessing", "packageRef": {"identity": "fluidaudio"},
             "kind": {"xcframework": {}}, "source": {"type": "remote"}}]}}))
        return state, library

    def test_offline_bench_requires_its_cached_remote_artifact(self):
        state, library = self.build_with_bench_artifact()
        old_result = self.root / "build/Bench.xcresult/old"
        write_file(old_result, "preserve")
        calls = (self.root / "calls").read_bytes()
        library.unlink()
        self.assertIn("cached", self.command("bench", success=False))
        escaped = json.loads(state.read_text())
        escaped["object"]["artifacts"][0]["path"] = str(self.root)
        state.write_text(json.dumps(escaped))
        self.assertIn("outside", self.command("bench", success=False))
        state.write_text(json.dumps({"object": {"artifacts": []}}))
        self.assertIn("NemoTextProcessing", self.command("bench", success=False))
        self.assertEqual((self.root / "calls").read_bytes(), calls)
        self.assertTrue(old_result.is_file())
        self.assertFalse((self.root / "build/bench/plan.json").exists())

    def test_asr_bench_uses_guarded_test_and_its_own_result(self):
        write_file(self.root / "Evals/asr-bench/bench.py", """\
import fcntl, hashlib, json, os, sys
from pathlib import Path
lock_dir = Path("/private/tmp") / f"halo-mlx-build-locks-{os.getuid()}"
resource = hashlib.sha256(os.fsencode(Path("build").resolve())).hexdigest()
with (lock_dir / resource).open("r") as lock:
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        pass
    else:
        raise AssertionError("score ran outside the build lock")
run = Path(sys.argv[2])
assert sys.argv[1] == "score" and run == Path("build/bench/runs/" + run.name)
plan = json.loads((run / "executed-plan.json").read_text())
assert plan == json.loads(Path("build/bench/plan.json").read_text())
assert Path("build/DerivedData/mlx-Debug-bench.json").is_file()
(run / "scored").touch()
""")
        self.assertIn("Debug only", self.command("bench", "CONFIG=Release", success=False))
        self.assertIn("make build", self.command("bench", success=False))
        log = self.root / "resolve.log"
        self.assertFalse(log.exists())
        self.build_with_bench_artifact()
        before = log.read_bytes()
        self.assertIn("make build", self.command("bench", success=False,
                                                 env=dict(self.env, FAKE_XCODE_VERSION="Xcode 27.2")))
        build = self.root / "build"
        derived = build / "DerivedData"
        receipt = derived / "mlx-Debug-bench.json"
        previous = json.loads((derived / "mlx-Debug-build.json").read_text())
        shutil.rmtree(derived / "Build/Intermediates.noindex")
        service = derived / "Build/Products/Debug/Halo.app/Contents/XPCServices/keep"
        write_file(service, "previous service")
        for name in ("Bench", "Test", "TestTSan"):
            write_file(build / (name + ".xcresult") / "old", name)
        self.command("bench", "BENCH_LIMIT=bad", "BENCH_RUN=invalid", success=False,
                     env=dict(self.env, FIXTURE_SIGNER="another-signer"))
        self.assertTrue((build / "Bench.xcresult/old").is_file())
        self.assertTrue(service.is_file())
        self.assertFalse((build / "bench/runs/invalid").exists())
        self.command("bench", "BENCH_RUN=trial", "BENCH_SETS=one two", "BENCH_VARIANT=split2",
                     "BENCH_LIMIT=2", "BENCH_CLEANUP=0", "BENCH_ENGINE=parakeetV2")
        command = json.loads((self.root / "calls").read_text().splitlines()[-1])
        self.assertEqual(command[0], "test")
        self.assertEqual(command[command.index("-resultBundlePath") + 1], str((build / "Bench.xcresult").resolve()))
        self.assertIn("SWIFT_OPTIMIZATION_LEVEL=-O", command)
        self.assertIn("CODE_SIGN_IDENTITY=fixture-signer", command)
        self.assertIn("CODE_SIGN_STYLE=Manual", command)
        self.assertTrue(service.exists())
        self.assertFalse((build / "Bench.xcresult/old").exists())
        for name in ("Test", "TestTSan"):
            self.assertTrue((build / (name + ".xcresult") / "old").is_file())
        self.assertEqual(json.loads(receipt.read_text()), dict(previous, action="bench"))
        self.assertEqual(json.loads((build / "bench/plan.json").read_text()),
                         {"sets": ["one", "two"], "engine": "parakeetV2", "variant": "split2", "limit": 2,
                          "run": "trial", "cleanup": False, "commit": git(self.root, "rev-parse", "HEAD")})
        self.assertTrue((build / "bench/runs/trial/scored").is_file())
        # Queued benchmarks must consume and score their own plan under the same worktree lock.
        procs = [subprocess.Popen(["make", "bench", "BENCH_RUN=" + run], cwd=self.root, env=self.env,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
                 for run in ("first", "second")]
        for run, proc in zip(("first", "second"), procs):
            output, _ = proc.communicate(timeout=30)
            self.assertEqual(proc.returncode, 0, output)
            self.assertTrue((build / "bench/runs" / run / "scored").is_file())
        self.command("bench", "BENCH_RUN=adhoc", env=dict(self.env, FIXTURE_SIGNER=""))
        command = json.loads((self.root / "calls").read_text().splitlines()[-1])
        self.assertFalse(any(arg.startswith(("CODE_SIGN_IDENTITY=", "CODE_SIGN_STYLE=")) for arg in command))
        self.assertFalse(service.exists())
        self.assertEqual((derived / "signer-Debug").read_text(), "adhoc\n")
        (self.root / "warm").touch()
        shutil.rmtree(derived / "Build/Intermediates.noindex")
        self.command("bench", "BENCH_RUN=failed", success=False)
        self.assertFalse(receipt.exists())
        self.assertFalse((build / "bench/runs/failed/scored").exists())
        self.assertEqual(log.read_bytes(), before)

    def test_interrupted_checkout_resumes_without_resetting_modified_sources(self):
        interrupt = self.root / "interrupt-with-state"
        interrupt.touch()
        self.command("build", success=False)
        interrupt.unlink()
        log = self.root / "resolve.log"
        packages = Path(log.read_text().strip())
        wrapper = packages / "checkouts/mlx-swift"
        core = wrapper / "Source/Cmlx/mlx"
        self.assertTrue((packages / "workspace-state.json").exists())
        self.assertFalse((packages / "checkouts/mlx-swift-lm").exists())
        git(wrapper, "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
            "commit", "-qm", "wrong pin", "--allow-empty")
        self.command("build", success=False)
        self.assertEqual(len(log.read_text().splitlines()), 1)
        git(wrapper, "reset", "--hard", "HEAD~1")
        target = core / FILES[0]
        target.write_text("edited\n")
        self.command("build", success=False)
        self.assertEqual(len(log.read_text().splitlines()), 1)
        target.write_text("pinned\n")
        self.command("build")
        self.assertEqual(len(log.read_text().splitlines()), 2)
        shutil.rmtree(packages / "checkouts/mlx-swift-lm")
        self.command("build", success=False)
        self.assertEqual(len(log.read_text().splitlines()), 2)

    def test_interrupted_resolution_with_all_root_checkouts_recovers_core(self):
        interrupt = self.root / "interrupt-before-core"
        interrupt.touch()
        self.command("build", success=False)
        interrupt.unlink()
        log = self.root / "resolve.log"
        packages = Path(log.read_text().strip())
        wrapper = packages / "checkouts/mlx-swift"
        core = wrapper / "Source/Cmlx/mlx"
        self.assertTrue((packages / "workspace-state.json").is_file())
        self.assertTrue((packages / "checkouts/mlx-swift-lm").is_dir())
        self.assertEqual(git(wrapper, "status", "--porcelain", "--ignore-submodules=none"), "")
        self.assertFalse((core / ".git").exists())
        unrelated = core / "keep"
        unrelated.touch()
        self.command("build", success=False)
        self.assertEqual(len(log.read_text().splitlines()), 1)
        self.assertTrue(unrelated.exists())
        unrelated.unlink()
        self.command("build")
        self.assertEqual(len(log.read_text().splitlines()), 2)
        self.assertTrue((core / ".git").is_file())

    def test_informational_xcode_commands_leave_warm_products_unchanged(self):
        self.command("build")
        (self.root / "warm").touch()
        derived = self.root / "build/DerivedData"
        service = derived / "Build/Products/Debug/Halo.app/Contents/XPCServices/Keep.xpc/sentinel"
        write_file(service, "keep the embedded service")
        protected = [service, derived / "signer-Debug", derived / "mlx-Debug-build.json",
                     self.root / "resolve.log", self.root / "calls"]
        before = {path: path.read_bytes() for path in protected}
        for option in ("-showBuildSettings", "-showBuildSettingsForIndex", "-showdestinations", "-dry-run", "-n",
                       "test-without-building"):
            with self.subTest(option=option):
                self.command("build", "BUILD_SETTINGS=" + option, success=False,
                             env=dict(self.env, FIXTURE_SIGNER="another-signer"))
                self.assertEqual({path: path.read_bytes() for path in protected}, before)

    def test_output_overrides_cannot_certify_stale_compiler_records(self):
        self.command("build", "BUILD_SETTINGS=OBJROOT=other-intermediates", success=False)
        self.assertFalse((self.root / "build").exists())
        self.assertFalse((self.root / "resolve.log").exists())
        self.command("build")
        calls = self.root / "calls"
        previous = calls.read_bytes()
        derived = self.root / "build/DerivedData"
        receipt = derived / "mlx-Debug-build.json"
        previous_receipt = receipt.read_bytes()
        config = self.root / "other.xcconfig"
        write_file(config, "OBJROOT = /different-intermediates\n")
        for setting in ("OBJROOT=other-intermediates", "SYMROOT=other-products", "-xcconfig other.xcconfig",
                        "OBJECT_FILE_DIR_normal=other-objects", "BUILD_VARIANTS=other", "-enableThreadSanitizer YES",
                        "OBJROOT[sdk=macosx*]=other-intermediates"):
            with self.subTest(setting=setting):
                self.command("build", "BUILD_SETTINGS=" + setting, success=False)
        self.command("build", env=dict(self.env, XCODE_XCCONFIG_FILE=str(config)), success=False)
        self.assertEqual(calls.read_bytes(), previous)
        self.assertEqual(receipt.read_bytes(), previous_receipt)
        self.assertFalse((self.root / "other-intermediates").exists())
        other = self.root / "supported derived"
        self.command("build", f"DERIVED={other}", "BUILD_SETTINGS=-jobs 2 SWIFT_OPTIMIZATION_LEVEL=-O")
        self.assertTrue((other / "mlx-Debug-build.json").is_file())

    def test_architecture_overrides_cannot_certify_stale_arm64_records(self):
        self.command("build", "BUILD_SETTINGS=ARCHS=x86_64", success=False)
        self.assertFalse((self.root / "build").exists())
        self.assertFalse((self.root / "resolve.log").exists())
        self.command("build")
        calls = self.root / "calls"
        resolve = self.root / "resolve.log"
        receipt = self.root / "build/DerivedData/mlx-Debug-build.json"
        previous = {path: path.read_bytes() for path in (calls, resolve, receipt)}
        for setting in ("ARCHS=x86_64", "ARCHS=wrong=arm64", "ARCHS=", "'ARCHS=arm64 x86_64'", "ARCHS='$$(ARCHS_STANDARD)'",
                        "ARCHS[sdk=macosx*]=x86_64", "EXCLUDED_ARCHS=arm64",
                        "EXCLUDED_ARCHS[sdk=macosx*]=arm64", "EXCLUDED_ARCHS='$$(ARCHS)'",
                        "VALID_ARCHS=x86_64", "VALID_ARCHS=", "VALID_ARCHS[sdk=macosx*]=x86_64",
                        "-arch x86_64", "-arch arm64", "-arch=x86_64", "-sdk iphonesimulator", "-sdk=macosx",
                        "SDKROOT=iphoneos", "PLATFORM_NAME=iphoneos", "SUPPORTED_PLATFORMS=iphoneos",
                        "SDK_VARIANT=macCatalyst", "EFFECTIVE_PLATFORM_NAME=-maccatalyst",
                        "-destination platform=macOS,arch=x86_64", "-destination platform=macOS,arch=arm64",
                        "-destination=platform=macOS,arch=x86_64"):
            with self.subTest(setting=setting):
                self.command("build", "BUILD_SETTINGS=" + setting, success=False)
        required = '-project Halo.xcodeproj -scheme Halo -configuration Debug -derivedDataPath "build/DerivedData"'
        for destination in ("", "-destination platform=macOS,arch=x86_64", "-destination generic/platform=macOS",
                            "-destination platform=iOS,arch=arm64"):
            with self.subTest(destination=destination):
                self.command("build", "XCODEBUILD_FLAGS=" + required + " " + destination, success=False)
        for name, value in (("ARCHS", "x86_64"), ("ARCHS", ""), ("EXCLUDED_ARCHS", "arm64"),
                            ("EXCLUDED_ARCHS", "$(ARCHS)"), ("VALID_ARCHS", "x86_64"), ("VALID_ARCHS", ""),
                            ("SDKROOT", "iphoneos"), ("PLATFORM_NAME", "iphoneos")):
            with self.subTest(environment=name, value=value):
                self.command("build", env=dict(self.env, **{name: value}), success=False)
        for path, contents in previous.items():
            self.assertEqual(path.read_bytes(), contents)

    def test_supported_options_keep_the_arm64_destination(self):
        sdk = self.env.get("SDKROOT", "/SDKs/MacOSX.sdk")
        supported = ["-jobs", "2", "-parallelizeTargets", "-only-testing:HaloLLMEngineTests",
                     "SWIFT_OPTIMIZATION_LEVEL=-O", "GCC_OPTIMIZATION_LEVEL=s", "COMPILER_INDEX_STORE_ENABLE=NO",
                     "CODE_SIGNING_ALLOWED=NO", "ONLY_ACTIVE_ARCH=NO", "ARCHS=arm64", "ARCHS[sdk=macosx*]=arm64",
                     "VALID_ARCHS=arm64 x86_64", "EXCLUDED_ARCHS=x86_64 arm64e", "SDKROOT=macosx",
                     "SDKROOT=" + sdk,
                     "PLATFORM_NAME=macosx", "SUPPORTED_PLATFORMS=macosx"]
        other = self.root / "supported derived"
        self.command("test", f"DERIVED={other}", "BUILD_SETTINGS=" + shlex.join(supported),
                     env=dict(self.env, ARCHS="arm64", VALID_ARCHS="arm64 x86_64", EXCLUDED_ARCHS="x86_64"))
        command = json.loads((self.root / "calls").read_text().splitlines()[-1])
        self.assertEqual(command.count("-destination"), 1)
        self.assertEqual(command[command.index("-destination") + 1], "platform=macOS,arch=arm64")
        start = command.index("-derivedDataPath") + 2
        self.assertEqual(command[start:command.index("-clonedSourcePackagesDirPath")], supported)
        self.assertIn("CODE_SIGN_IDENTITY=fixture-signer", command)
        self.assertTrue((other / "mlx-Debug-test.json").is_file())
        self.assertTrue((self.root / "build/Test.xcresult").is_dir())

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
                         "-clonedSourcePackagesDirPath .spm", "-destination other", "-showBuildSettings", "-jobs -dry-run"):
            self.command("release-lane-build", "BUILD_SETTINGS=" + override, success=False)
        archive = ["release-lane-archive", f"LANE_DERIVED={derived}"]
        calls = self.root / "calls"
        prior_calls = calls.read_bytes()
        for key, value in (("OBJROOT", "/different/objects"), ("EXCLUDED_ARCHS", "arm64")):
            with self.subTest(environment=key):
                self.command(*archive, env=dict(self.env, **{key: value}), success=False)
        self.assertEqual(calls.read_bytes(), prior_calls)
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
        self.manifest.write_bytes(self.manifest.read_bytes() + b"\n")
        self.assertIn("MLX build input differs from the requested commit", self.command(*archive, success=False))

    def test_shipping_builds_leave_out_the_engines_debug_checks(self):
        """Release, Distribution and AppStore define NDEBUG, exactly once and with exactly this value; Debug never does."""
        shipped = "GCC_PREPROCESSOR_DEFINITIONS=$(inherited) NDEBUG=1"
        derived = self.root / "build" / "DerivedData"
        calls = self.root / "calls"

        def definitions():
            command = json.loads(calls.read_text().splitlines()[-1])
            return [argument for argument in command if argument.startswith("GCC_PREPROCESSOR_DEFINITIONS")]

        for action, expected in ((("build",), []), (("build", "CONFIG=Release"), [shipped]),
                                 (("build", "NDEBUG=1"), [shipped]), (("release-lane-build",), []),
                                 (("release-lane-build", "CONFIG=Release"), [shipped]),
                                 (("release-lane-archive", f"LANE_DERIVED={derived}"), [shipped]),
                                 (("store-build", "STORE_TEAM=FIXTURE"), [])):
            with self.subTest(action=action):
                self.command(*action)
                self.assertEqual(definitions(), expected)

        def flags(action, configuration):
            """What the recipe of one action passes, as a list."""
            target = {"store-archive": ["store-archive", "STORE_TEAM=FIXTURE"],
                      "release-lane-archive": [action, f"LANE_DERIVED={derived}"]}.get(
                          action, [action, "CONFIG=" + configuration])
            recipe = subprocess.check_output(["make", "-n", *target], cwd=self.root, env=self.env, text=True)
            command = shlex.split(recipe.replace("\\\n", " "))
            start = command.index(action, command.index("Scripts/prepare-mlx-build.py"))
            stop = command.index("Scripts/store-check.sh") if "Scripts/store-check.sh" in command else None
            self.assertEqual(command[start + 1], configuration)
            return command[start:stop]

        lanes = (("release-lane-build", "Release"), ("release-lane-archive", "Distribution"), ("build", "Release"),
                 ("store-archive", "AppStore"))
        prior = calls.read_bytes()
        for action, configuration in lanes:
            command = flags(action, configuration)
            self.assertEqual(command.count(shipped), 1)
            others = [argument for argument in command if argument != shipped]
            for wrong in ([], [shipped.replace("NDEBUG=1", "NDEBUG=0")], [shipped + " DEBUG=1"],
                          [shipped.replace("$(inherited) ", "")], [shipped, shipped],
                          [shipped, "GCC_PREPROCESSOR_DEFINITIONS[arch=arm64]=$(inherited)"]):
                with self.subTest(action=action, wrong=wrong):
                    result = subprocess.run(["/usr/bin/python3", "-I", "-B", "Scripts/prepare-mlx-build.py", *others, *wrong],
                                            cwd=self.root, env=self.env, capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertRegex(result.stderr, "shipping build needs|fixture argument|incorrect release fixture policy")
        # The unsigned Debug lanes take no definition at all, not even this one.
        self.assertIn("unexpected release fixture argument", self.command("release-lane-build", "NDEBUG=1", success=False))
        self.assertEqual(calls.read_bytes(), prior)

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
        result = subprocess.run([*command, "GCC_PREPROCESSOR_DEFINITIONS=$(inherited) NDEBUG=1"], cwd=self.root,
                                env=self.env, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"unexpected release fixture argument", result.stderr)

    def test_output_lock_and_toolchain(self):
        procs = [subprocess.Popen(["make", "test"], cwd=self.root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  env=dict(self.env, FAKE_XCODE_VERSION=version), text=True)
                 for version in ["Xcode 26.0.1 Build 17A400", "Xcode 27.2 Build 27B52"]]
        for proc in procs:
            out, _ = proc.communicate(timeout=30)
            self.assertEqual(proc.returncode, 0, out)
        self.assertEqual(len(set((self.root / "resolve.log").read_text().splitlines())), 2)
        self.assertEqual(sha(self.lock), self.original_lock)

    def test_xcode_27_uses_its_own_target_evidence(self):
        xcode27 = dict(self.env, FAKE_XCODE_VERSION="Xcode 27.2\nBuild version 27B52")
        for action, configuration, setting in (("build", "Debug", "DERIVED"),
                                                ("store-build", "AppStoreDebug", "DERIVED"),
                                                ("release-lane-build", "Debug", "DERIVED"),
                                                ("release-lane-archive", "Distribution", "LANE_DERIVED")):
            with self.subTest(action=action):
                derived = self.root / "build" / action
                command = (action, f"{setting}={derived}")
                receipt = derived / f"mlx-{configuration}-{action}.json"
                self.command(*command)
                ordinary = json.loads(receipt.read_text())
                intermediates = derived / "Build/Intermediates.noindex"
                if action == "release-lane-archive":
                    intermediates /= "ArchiveIntermediates/Distribution/IntermediateBuildFilesPath"
                objects = intermediates / "mlx-swift.build" / configuration
                self.assertEqual(ordinary["compiler"]["allocator"]["directory"],
                                 str((objects / "Cmlx.build/Objects-normal/arm64").relative_to(derived)))

                self.command(*command, env=xcode27)
                updated = json.loads(receipt.read_text())
                self.assertNotEqual(updated["source"], ordinary["source"])
                self.assertEqual(updated["compiler"]["allocator"]["directory"],
                                 str((objects / "Cmlx-t.build/Objects-normal/arm64").relative_to(derived)))
                (self.root / "warm").touch()
                self.command(*command, env=xcode27)
                self.assertEqual(json.loads(receipt.read_text()), updated)

                (objects / "Cmlx-t.build/Objects-normal/arm64" / ("allocator-" + "a" * 32 + ".d")).unlink()
                self.assertTrue((objects / "Cmlx.build/Objects-normal/arm64/allocator.d").is_file())
                message = self.command(*command, env=xcode27, success=False)
                self.assertIn("missing Cmlx compiler evidence for allocator", message)
                self.assertFalse(receipt.exists())
                (self.root / "warm").unlink()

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
