"""Build with Halo's pinned MLX source, checked before and after the compiler reads it."""
import contextlib
import fcntl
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


sys.path.insert(0, str(Path(__file__).resolve().parent))
from mlx_sources import (CORE, FROZEN, LOCKFILE, atomic_write, build_receipt, check_committed_inputs, check_sources,
                         checkout_inventory, digest, git, require, source_inputs, statuses)


TEST_RESULTS = {"test": "Test.xcresult", "test-tsan": "TestTSan.xcresult", "bench": "Bench.xcresult"}
BUILD_SETTING = re.compile(r"([A-Za-z_][A-Za-z_0-9]*)(?:\[[^\]\n]+\])*=(.*)")
# The sandboxed store edition's actions and the one configuration each may build (add-macos-testflight).
STORE_CONFIGURATIONS = {"store-build": "AppStoreDebug", "store-archive": "AppStore"}
STORE_CONDITION = "OTHER_SWIFT_FLAGS=$(inherited) -DHALO_APP_STORE"
# What ships leaves out MLX's debug checks: exactly this and nothing else of the setting (speed-up-answers D9).
DEFINITIONS = "GCC_PREPROCESSOR_DEFINITIONS"
SHIPPED_DEFINITIONS = "$(inherited) NDEBUG=1"
# The signer cleanup and compiler receipts refer to the standard DerivedData layout.
OUTPUT_SETTINGS = {
    "OBJROOT", "SYMROOT", "BUILD_ROOT", "BUILD_DIR", "PROJECT_TEMP_ROOT", "PROJECT_TEMP_DIR", "CONFIGURATION_TEMP_DIR",
    "TARGET_TEMP_DIR", "TEMP_ROOT", "TEMP_DIR", "OBJECT_FILE_DIR", "CONFIGURATION_BUILD_DIR",
    "BUILT_PRODUCTS_DIR", "TARGET_BUILD_DIR", "DEPLOYMENT_LOCATION", "BUILD_VARIANTS", "CURRENT_VARIANT",
    "CONFIGURATION", "EFFECTIVE_PLATFORM_NAME", "ENABLE_THREAD_SANITIZER", "ENABLE_ADDRESS_SANITIZER",
    "ENABLE_UNDEFINED_BEHAVIOR_SANITIZER", "XCODE_XCCONFIG_FILE", "SDK_VARIANT",
}


def needs_core_checkout(wrapper):
    core = wrapper / CORE
    require(core.resolve() == core, "unexpected linked MLX core")
    if (core / ".git").exists():
        return False
    require(not core.exists() or (core.is_dir() and not any(core.iterdir())),
            "unexpected contents in uninitialized MLX core")
    return True


def prepare(directory, resolver, pins, manifest, descriptors):
    # SwiftPM writes absolute alternates. Keep the checkout at this path for its entire lifetime.
    packages = directory / "SourcePackages"
    require(packages.resolve() == packages, "prepared packages must have their own directory")
    require(packages != Path(".spm").resolve(), "cannot prepare the ordinary package cache")
    marker = directory / "prepared"
    resolving = directory / "resolving"
    if not marker.exists():
        require(not packages.exists() or resolving.exists(), f"unrecognized preparation at {directory}")
        checkouts = checkout_inventory(packages)
        wrapper = checkouts.get("mlx-swift")
        core_missing = wrapper is None or needs_core_checkout(wrapper)
        if checkouts.keys() != pins.keys() or core_missing or not (packages / "workspace-state.json").is_file():
            # A failed resolver may already have written workspace state and several checkouts.
            # Only resume a pristine subset of the requested graph; resolving can reset local changes.
            require(checkouts.keys() <= pins.keys(), "unexpected checkouts in interrupted resolution")
            for identity, repo in checkouts.items():
                require(git(repo, "rev-parse", "HEAD").strip() == pins[identity], "unexpected pin: " + identity)
                require(not statuses(repo), "unexpected checkout changes: " + identity)
            resolving.touch()
            subprocess.run(resolver, check=True, pass_fds=descriptors)
            require((packages / "workspace-state.json").is_file(), "resolver did not write workspace state")
            checkouts = checkout_inventory(packages)
            require(checkouts.keys() == pins.keys(), "resolver left an incomplete checkout inventory")
            wrapper = checkouts["mlx-swift"]
            if needs_core_checkout(wrapper):
                # Xcode can successfully reuse a wrapper checkout without initializing its gitlink.
                require(git(wrapper, "rev-parse", "HEAD").strip() == pins["mlx-swift"]
                        and git(wrapper, "rev-parse", "HEAD:" + str(CORE)).strip() == manifest["core"]
                        and not statuses(wrapper), "unexpected wrapper while restoring the MLX core")
                subprocess.run(["git", "-C", wrapper, "submodule", "update", "--init", "--checkout", "--", CORE],
                               check=True, pass_fds=descriptors)
    require((packages / "workspace-state.json").is_file(), "missing SwiftPM workspace state")
    check_sources(packages, pins, manifest)
    if not marker.exists():
        atomic_write(marker, manifest["core"] + "\n")
        resolving.unlink(missing_ok=True)
    require(marker.read_text().strip() == manifest["core"], "unexpected MLX preparation marker")


@contextlib.contextmanager
def output_locks(derived, archive=None):
    # A supported clean removes build/, including the default DerivedData. Lock files must
    # survive it. Include the worktree itself so unlinking a build symlink cannot split its lock.
    directory = Path("/private/tmp") / f"halo-mlx-build-locks-{os.getuid()}"
    directory.mkdir(mode=0o700, exist_ok=True)
    info = directory.lstat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o077,
            "expected private build lock directory")
    resources = {Path.cwd().resolve(), Path("build").resolve(), derived,
                 (derived.parent / ".halo-mlx").resolve(), LOCKFILE.resolve()}
    if archive is not None:
        resources.add(archive)
    with contextlib.ExitStack() as stack:
        descriptors = []
        for path in sorted(resources):
            lock = stack.enter_context((directory / digest(os.fsencode(path))).open("a"))
            fcntl.flock(lock, fcntl.LOCK_EX)
            descriptors.append(lock.fileno())
        yield descriptors


def maintain(action, derived, flags):
    with output_locks(derived) as descriptors:
        if action == "clean":
            build = Path("build")
            if build.is_symlink() or build.is_file():
                build.unlink()
            elif build.is_dir():
                shutil.rmtree(build)
        else:
            subprocess.run(["xcodebuild", "-resolvePackageDependencies", "-project", "Halo.xcodeproj",
                            *flags, "-derivedDataPath", str(derived),
                            "-clonedSourcePackagesDirPath", ".spm"], check=True, pass_fds=descriptors)


def validate_setting(key, value):
    require(key not in OUTPUT_SETTINGS and not key.startswith("OBJECT_FILE_DIR_"),
            f"build output override conflicts with guarded DerivedData: {key}")
    value = value.strip()
    if key == "ARCHS":
        require(value == "arm64", "guarded MLX builds require explicit ARCHS=arm64")
    elif key == "EXCLUDED_ARCHS":
        require("arm64" not in value.split() and "$" not in value,
                "EXCLUDED_ARCHS must not exclude the guarded arm64 architecture")
    elif key == "VALID_ARCHS":
        require("arm64" in value.split(), "VALID_ARCHS must include the guarded arm64 architecture")
    elif key == "SDKROOT":
        require(value == "macosx" or (Path(value).name.startswith("MacOSX") and Path(value).suffix == ".sdk"),
                "guarded MLX builds require a macOS SDKROOT")
    elif key in ("PLATFORM_NAME", "SUPPORTED_PLATFORMS"):
        require(value == "macosx", f"guarded MLX builds require {key}=macosx")


def validate_flags(action, configuration, derived, flags):
    store = action in STORE_CONFIGURATIONS
    testing = action != "build" and not store
    if store:
        require(configuration == STORE_CONFIGURATIONS[action], "unexpected store edition configuration")
        # Packages see the edition only from here; without it they would link the Accessibility API.
        require(flags.count(STORE_CONDITION) == 1, "missing the store edition condition")
    if configuration in ("Release", "AppStore"):
        require([flag for flag in flags if flag.startswith(DEFINITIONS)] == [f"{DEFINITIONS}={SHIPPED_DEFINITIONS}"],
                f"a shipping build needs exactly {DEFINITIONS}={SHIPPED_DEFINITIONS}")
    required = {"-derivedDataPath": derived, "-configuration": configuration, "-project": "Halo.xcodeproj",
                "-scheme": "HaloAppStore" if store else "Halo", "-destination": "platform=macOS,arch=arm64"}
    switches = {"-quiet", "-verbose", "-parallelizeTargets", "-showBuildTimingSummary"}
    counts = {"-jobs"}
    if testing:
        counts.update(("-parallel-testing-worker-count", "-maximum-parallel-testing-workers"))
    arguments = iter(flags)
    for arg in arguments:
        if arg == "-archivePath" and action == "store-archive":
            require(next(arguments, ""), "missing store archive path")
        elif arg in required:
            expected = required.pop(arg)
            value = next(arguments, "")
            matches = Path(value).resolve() == derived if value and arg == "-derivedDataPath" else value == expected
            require(matches, f"unexpected {arg}: {value}")
        elif arg in counts:
            value = next(arguments, "")
            require(value.isascii() and value.isdecimal() and int(value) > 0, f"expected positive count for {arg}")
        elif arg == "-parallel-testing-enabled" and testing:
            require(next(arguments, "") in {"YES", "NO"}, "expected YES or NO for -parallel-testing-enabled")
        elif arg in switches:
            continue
        elif testing and arg.startswith(("-only-testing:", "-skip-testing:")):
            require(arg.partition(":")[2], f"missing test identifier: {arg}")
        elif match := BUILD_SETTING.fullmatch(arg):
            validate_setting(*match.groups())
        else:
            raise ValueError(f"unsupported xcodebuild argument for {action}: {arg}")
    require(not required, "missing required xcodebuild arguments: " + ", ".join(required))


def validate_fixture(action, configuration, derived, flags):
    archive = action == "release-lane-archive"
    hosted = action == "build-for-testing"
    configurations = {"release-lane-archive": ("Distribution",), "build-for-testing": ("Debug",),
                      "release-lane-build": ("Debug", "Release")}
    require(configuration in configurations[action], "unexpected release fixture configuration")
    required = {"CODE_SIGN_IDENTITY": "-", "CODE_SIGN_STYLE": "Manual"} if hosted else {"CODE_SIGNING_ALLOWED": "NO"}
    if archive:
        required.update(ARCHS="arm64", OTHER_SWIFT_FLAGS="$(inherited) -DHALO_DISTRIBUTION")
    if configuration != "Debug":
        required[DEFINITIONS] = SHIPPED_DEFINITIONS
    # Accept the reviewed fixture arguments only. An xcconfig or a second setting could replace the policy.
    options = {"-project", "-scheme", "-configuration", "-destination", "-derivedDataPath",
               "-packageAuthorizationProvider", "-jobs"}
    if archive:
        options.add("-archivePath")
    values = {}
    i = 0
    while i < len(flags):
        arg = flags[i]
        if arg in options and i + 1 < len(flags):
            key, value = arg, flags[i + 1]
            i += 2
        else:
            key, _, value = arg.partition("=")
            require(key in required or (key == "COMPILER_INDEX_STORE_ENABLE" and value == "NO"),
                    f"unexpected release fixture argument: {arg}")
            i += 1
        require(key not in values, f"duplicate release fixture argument: {key}")
        values[key] = value
    required.update({"-packageAuthorizationProvider": "netrc", "-destination": "platform=macOS,arch=arm64"})
    require(all(values.get(key) == value for key, value in required.items()), "incorrect release fixture policy")
    require(values.get("-project") == "Halo.xcodeproj" and values.get("-configuration") == configuration
            and values.get("-scheme") == ("Distribution" if archive else "Halo"), "unexpected release fixture target")
    require(values.get("-derivedDataPath") and Path(values["-derivedDataPath"]).resolve() == derived,
            "unexpected release fixture DerivedData")
    if "-jobs" in values:
        jobs = values["-jobs"]
        require(jobs.isascii() and jobs.isdecimal() and int(jobs) > 0, "expected positive count for -jobs")
    require(not archive or bool(values.get("-archivePath")), "missing Distribution archive path")


def check_bench_artifacts(packages, pins):
    state = json.loads((packages / "workspace-state.json").read_bytes())
    artifacts = state.get("object", {}).get("artifacts")
    require(isinstance(artifacts, list), "missing SwiftPM artifact inventory for offline bench")
    remote_targets = set()
    for entry in artifacts:
        source = entry.get("source", {}).get("type")
        if source == "local":
            continue
        require(source == "remote" and "xcframework" in entry.get("kind", {}),
                "unsupported SwiftPM artifact for offline bench")
        bundle = Path(entry["path"]).resolve()
        require(packages / "artifacts" in bundle.parents, f"artifact outside the prepared cache: {bundle}")
        info = bundle / "Info.plist"
        require(bundle in info.resolve().parents and info.is_file(), f"missing cached xcframework metadata: {info}")
        libraries = plistlib.loads(info.read_bytes()).get("AvailableLibraries", [])
        library = next((item for item in libraries if item.get("SupportedPlatform") == "macos"
                        and "arm64" in item.get("SupportedArchitectures", [])), None)
        require(library, f"missing cached macOS arm64 slice: {bundle}")
        binary = bundle / library["LibraryIdentifier"] / (library.get("BinaryPath") or library["LibraryPath"])
        require(bundle in binary.resolve().parents and binary.is_file() and binary.stat().st_size,
                f"missing cached macOS arm64 binary: {binary}")
        remote_targets.add((entry["packageRef"]["identity"], entry["targetName"]))
    require("fluidaudio" not in pins or ("fluidaudio", "NemoTextProcessing") in remote_targets,
            "missing FluidAudio NemoTextProcessing artifact in the prepared workspace")


def write_bench_plan(build, values):
    sets, engine, variant, limit, run, cleanup = values
    plan = {"sets": sets.split(), "engine": engine, "variant": variant, "limit": int(limit) if limit else None,
            "run": run, "cleanup": cleanup != "0", "commit": git(".", "rev-parse", "HEAD").strip()}
    directory = build / "bench"
    directory.mkdir(parents=True, exist_ok=True)
    atomic_write(directory / "plan.json", json.dumps(plan) + "\n")
    return f"build/bench/runs/{run}"


def invoke(action, configuration, derived, flags):
    actions = {"build": "build", "test": "test", "test-tsan": "test", "bench": "test", "release-lane-build": "build",
               "release-lane-archive": "archive", "build-for-testing": "build-for-testing",
               "store-build": "build", "store-archive": "archive"}
    require(action in actions, "unknown Make entry point")
    if action == "bench":
        require(configuration == "Debug", f"bench is Debug only (CONFIG={configuration})")
        bench_values, flags = flags[:6], flags[6:]
    fixture = action in ("release-lane-build", "release-lane-archive", "build-for-testing")
    store = action in STORE_CONFIGURATIONS
    archive = actions[action] == "archive"
    scheme = "HaloAppStore" if store else "Distribution" if archive else "Halo"
    require(configuration and Path(configuration).name == configuration and configuration not in (".", ".."),
            "invalid configuration")
    for key, value in os.environ.items():
        if value or key in ("ARCHS", "VALID_ARCHS"):
            validate_setting(key, value)
    if fixture:
        validate_fixture(action, configuration, derived, flags)
    else:
        validate_flags(action, configuration, derived, flags)

    archive_path = Path(flags[flags.index("-archivePath") + 1]).resolve() if archive else None
    with output_locks(derived, archive_path) as descriptors:
        if fixture:
            check_committed_inputs(Path.cwd().resolve(), "HEAD")
        require(Path(flags[flags.index("-derivedDataPath") + 1]).resolve() == derived,
                "DerivedData path changed while waiting for the build lock; retry")
        if archive:
            require(Path(flags[flags.index("-archivePath") + 1]).resolve() == archive_path,
                    "archive path changed while waiting for the build lock; retry")
        lock_bytes = LOCKFILE.read_bytes()
        pins, manifest = source_inputs(lock_bytes)
        toolchain = subprocess.check_output(["xcodebuild", "-version"]).decode().strip()
        key = digest(lock_bytes + toolchain.encode())
        staging = derived.parent / ".halo-mlx" / key
        packages = staging / "SourcePackages"
        frozen = ["-clonedSourcePackagesDirPath", str(packages), *FROZEN]
        resolver = ["xcodebuild", "-resolvePackageDependencies", "-project", "Halo.xcodeproj", "-scheme", scheme,
                    "-derivedDataPath", str(derived), "-packageAuthorizationProvider", "netrc", *frozen]
        build = Path("build").resolve()
        if action == "bench":
            require((staging / "prepared").is_file(),
                    "offline bench needs prepared packages; run make build with the same DERIVED and Xcode")
        staging.mkdir(parents=True, exist_ok=True)
        prepare(staging, resolver, pins, manifest, descriptors)
        require(LOCKFILE.read_bytes() == lock_bytes, "resolver replaced the committed dependency lock")
        print(f"MLX preparation: {packages} ({toolchain!r}, core {manifest['core']})", flush=True)
        if action == "bench":
            check_bench_artifacts(packages, pins)
            run_directory = write_bench_plan(build, bench_values)
        signer = ""
        if not fixture and not store:
            signer = subprocess.check_output(["Scripts/dev-signing.sh", "identity", configuration]).decode().strip()
        stamp = derived / ("signer-" + configuration)
        services = derived / "Build/Products" / configuration / "Halo.app/Contents/XPCServices"
        if fixture and not archive:
            # Reusing a normal build directory must not carry signed resources into an unsigned fixture.
            stamp.unlink(missing_ok=True)
            app = services.parents[1]
            if app.exists():
                shutil.rmtree(app)
        if not fixture and not store and (not stamp.exists() or stamp.read_text().strip() != (signer or "adhoc")) and services.exists():
            shutil.rmtree(services)
        receipt_path = derived / f"mlx-{configuration}-{action}.json"
        receipt_path.unlink(missing_ok=True)
        # make test leaves HaloAppTests.xctest inside the app. The Halo scheme's build
        # action does not rebuild that bundle, so a later make build codesigns a stale
        # plug-in and fails (#212). The test action still builds it.
        if action == "build":
            plugin = (derived / "Build/Products" / configuration
                      / "Halo.app/Contents/PlugIns/HaloAppTests.xctest")
            if plugin.exists():
                shutil.rmtree(plugin)
        cmd = ["xcodebuild", actions[action], *flags, *frozen]
        if actions[action] == "test":
            build.mkdir(parents=True, exist_ok=True)
            result = build / TEST_RESULTS[action]
            if result.exists():
                shutil.rmtree(result)
            if action == "test-tsan":
                cmd.extend(["-enableThreadSanitizer", "YES"])
            cmd.extend(["-resultBundlePath", str(result)])
        if signer:
            cmd.extend(["CODE_SIGN_IDENTITY=" + signer, "CODE_SIGN_STYLE=Manual"])
        print(shlex.join(cmd), flush=True)
        run = subprocess.run(cmd, pass_fds=descriptors)
        if run.returncode:
            check_sources(packages, pins, manifest)
        require(LOCKFILE.read_bytes() == lock_bytes, "build replaced the committed dependency lock")
        run.check_returncode()
        receipt = build_receipt(derived, configuration, packages, pins, manifest, lock_bytes, toolchain, action)
        atomic_write(receipt_path, json.dumps(receipt, indent=2) + "\n")
        if not fixture and not store:
            atomic_write(stamp, (signer or "adhoc") + "\n")
        if action == "bench":
            subprocess.run([sys.executable, "-I", "Evals/asr-bench/bench.py", "score", run_directory],
                           check=True, pass_fds=descriptors)


if __name__ == "__main__":
    try:
        derived = Path(sys.argv[3]).resolve()
        if sys.argv[1] in ("clean", "resolve"):
            maintain(sys.argv[1], derived, sys.argv[4:])
        else:
            invoke(sys.argv[1], sys.argv[2], derived, sys.argv[4:])
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"MLX build failed: {error}")
