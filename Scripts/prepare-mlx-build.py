"""Build with Halo's pinned MLX source plus the reviewed scheduler and Metal allocator fixes."""
import contextlib
import fcntl
import hashlib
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


LOCKFILE = Path("Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
PATCH_DIR = Path(__file__).resolve().parent / "patches/mlx-0.31.4"
CORE = Path("Source/Cmlx/mlx")
FROZEN = ["-onlyUsePackageVersionsFromResolvedFile", "-disableAutomaticPackageResolution", "-skipPackageUpdates"]
TEST_RESULTS = {"test": "Test.xcresult", "test-tsan": "TestTSan.xcresult", "bench": "Bench.xcresult"}
BUILD_SETTING = re.compile(r"([A-Za-z_][A-Za-z_0-9]*)(?:\[[^\]\n]+\])*=(.*)")
# The signer cleanup and compiler receipts refer to the standard DerivedData layout.
OUTPUT_SETTINGS = {
    "OBJROOT", "SYMROOT", "BUILD_ROOT", "BUILD_DIR", "PROJECT_TEMP_ROOT", "PROJECT_TEMP_DIR", "CONFIGURATION_TEMP_DIR",
    "TARGET_TEMP_DIR", "TEMP_ROOT", "TEMP_DIR", "OBJECT_FILE_DIR", "CONFIGURATION_BUILD_DIR",
    "BUILT_PRODUCTS_DIR", "TARGET_BUILD_DIR", "DEPLOYMENT_LOCATION", "BUILD_VARIANTS", "CURRENT_VARIANT",
    "CONFIGURATION", "EFFECTIVE_PLATFORM_NAME", "ENABLE_THREAD_SANITIZER", "ENABLE_ADDRESS_SANITIZER",
    "ENABLE_UNDEFINED_BEHAVIOR_SANITIZER", "XCODE_XCCONFIG_FILE", "SDK_VARIANT",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def git(repo, *args):
    return subprocess.check_output(["git", "--no-optional-locks", "-C", str(repo), *args]).decode()


def atomic_write(path, text):
    temporary = path.with_suffix(".tmp")
    temporary.write_text(text)
    temporary.replace(path)


def statuses(repo):
    return set(git(repo, "status", "--porcelain=v1", "-z", "--untracked-files=all",
                   "--ignore-submodules=none").rstrip("\0").split("\0")) - {""}


def checkout_inventory(packages):
    directory = packages / "checkouts"
    require(directory.resolve() == directory, "unexpected linked checkouts directory")
    if not directory.exists():
        return {}
    checkouts = {p.name.lower(): p for p in directory.iterdir() if p.is_dir()}
    for checkout in checkouts.values():
        require(checkout.resolve() == checkout, f"unexpected linked checkout: {checkout}")
    return checkouts


def check_sources(packages, pins, manifest, *, must_be_patched):
    checkouts = checkout_inventory(packages)
    require(checkouts.keys() == pins.keys(), "resolved checkouts differ from Package.resolved")
    wrapper = checkouts["mlx-swift"]
    core = wrapper / CORE
    require(core.resolve() == core, "unexpected linked MLX core")
    require(git(wrapper, "rev-parse", "HEAD:" + str(CORE)).strip() == manifest["core"]
            and git(core, "rev-parse", "HEAD").strip() == manifest["core"], "unexpected MLX core")
    hashes = {name: digest((core / name).read_bytes()) for name in manifest["before"]}
    patched = hashes == manifest["after"]
    require(patched or (not must_be_patched and hashes == manifest["before"]),
            "partial or unexpected MLX source overlay")
    expected_changes = {" M " + name for name in hashes} if patched else set()
    require(statuses(core) == expected_changes, "unexpected MLX core working-tree or index changes")
    for identity, repo in checkouts.items():
        require(git(repo, "rev-parse", "HEAD").strip() == pins[identity], "unexpected pin: " + identity)
        expected = {" M " + str(CORE)} if patched and repo == wrapper else set()
        require(statuses(repo) == expected, "unexpected checkout changes: " + identity)
    return patched


def needs_core_checkout(wrapper):
    core = wrapper / CORE
    require(core.resolve() == core, "unexpected linked MLX core")
    if (core / ".git").exists():
        return False
    require(not core.exists() or (core.is_dir() and not any(core.iterdir())),
            "unexpected contents in uninitialized MLX core")
    return True


def prepare(directory, resolver, pins, manifest, patch, descriptors):
    # SwiftPM writes absolute alternates. Keep the checkout at this path for its entire lifetime.
    packages = directory / "SourcePackages"
    require(packages.resolve() == packages, "prepared packages must have their own directory")
    require(packages != Path(".spm").resolve(), "cannot prepare the ordinary package cache")
    marker = directory / "prepared"
    resolving = directory / "resolving"
    patching = directory / "patching"
    resolving_phase = not marker.exists() and not patching.exists()
    if resolving_phase:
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
    patched = check_sources(packages, pins, manifest, must_be_patched=marker.exists())
    if resolving_phase:
        # Re-resolution must stop before the first possible mutation to the MLX sources.
        resolving.replace(patching)
    if not patched:
        subprocess.run(["git", "-C", packages / "checkouts/mlx-swift" / CORE,
                        "apply", "--whitespace=error", patch], check=True)
        check_sources(packages, pins, manifest, must_be_patched=True)
    if not marker.exists():
        atomic_write(marker, manifest["patch"] + "\n")
        patching.unlink(missing_ok=True)
    require(marker.read_text().strip() == manifest["patch"], "unexpected MLX preparation marker")


def compiler_evidence(derived, configuration, core, manifest, action, toolchain):
    variant = "Objects-normal-tsan" if action == "test-tsan" else "Objects-normal"
    # Xcode 27 names SwiftPM Clang target build directories with a -t suffix.
    target = "Cmlx-t.build" if re.match(r"^Xcode 27(?:[.\s]|$)", toolchain) else "Cmlx.build"
    objects = (derived / "Build/Intermediates.noindex/mlx-swift.build" / configuration
               / target / variant / "arm64")
    records = {}
    seen = set()
    for stem in ("allocator", "scheduler"):
        dependencies = objects / (stem + ".d")
        obj = objects / (stem + ".o")
        require(dependencies.is_file() and obj.is_file(), f"missing Cmlx compiler evidence for {stem}")
        raw = dependencies.read_bytes()
        paths = shlex.split(raw.decode().replace("\\\n", " "))
        for path in paths:
            for name in manifest["after"]:
                if path.endswith("/" + name):
                    require(Path(path).resolve() == (core / name).resolve(),
                            f"compiled {name} from an unexpected checkout: {path}")
                    seen.add(name)
        records[stem] = {"dependencies": digest(raw), "object": digest(obj.read_bytes())}
    require(seen == manifest["after"].keys(), "compiler did not record every patched MLX source")
    return records


@contextlib.contextmanager
def output_locks(derived):
    # A supported clean removes build/, including the default DerivedData. Lock files must
    # survive it. Include the worktree itself so unlinking a build symlink cannot split its lock.
    directory = Path("/private/tmp") / f"halo-mlx-build-locks-{os.getuid()}"
    directory.mkdir(mode=0o700, exist_ok=True)
    info = directory.lstat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o077,
            "expected private build lock directory")
    resources = {Path.cwd().resolve(), Path("build").resolve(), derived,
                 (derived.parent / ".halo-mlx").resolve(), LOCKFILE.resolve()}
    with contextlib.ExitStack() as stack:
        descriptors = []
        for path in sorted(resources):
            lock = stack.enter_context((directory / digest(os.fsencode(path))).open("a"))
            fcntl.flock(lock, fcntl.LOCK_EX)
            descriptors.append(lock.fileno())
        yield descriptors


def maintain(action, derived):
    with output_locks(derived) as descriptors:
        if action == "clean":
            build = Path("build")
            if build.is_symlink() or build.is_file():
                build.unlink()
            elif build.is_dir():
                shutil.rmtree(build)
        else:
            subprocess.run(["xcodebuild", "-resolvePackageDependencies", "-project", "Halo.xcodeproj",
                            "-scheme", "Halo", "-derivedDataPath", str(derived),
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
    required = {"-derivedDataPath": derived, "-configuration": configuration, "-project": "Halo.xcodeproj",
                "-scheme": "Halo", "-destination": "platform=macOS,arch=arm64"}
    switches = {"-quiet", "-verbose", "-parallelizeTargets", "-showBuildTimingSummary"}
    counts = {"-jobs"}
    if action != "build":
        counts.update(("-parallel-testing-worker-count", "-maximum-parallel-testing-workers"))
    arguments = iter(flags)
    for arg in arguments:
        if arg in required:
            expected = required.pop(arg)
            value = next(arguments, "")
            matches = Path(value).resolve() == derived if value and arg == "-derivedDataPath" else value == expected
            require(matches, f"unexpected {arg}: {value}")
        elif arg in counts:
            value = next(arguments, "")
            require(value.isascii() and value.isdecimal() and int(value) > 0, f"expected positive count for {arg}")
        elif arg == "-parallel-testing-enabled" and action != "build":
            require(next(arguments, "") in {"YES", "NO"}, "expected YES or NO for -parallel-testing-enabled")
        elif arg in switches:
            continue
        elif action != "build" and arg.startswith(("-only-testing:", "-skip-testing:")):
            require(arg.partition(":")[2], f"missing test identifier: {arg}")
        elif match := BUILD_SETTING.fullmatch(arg):
            validate_setting(*match.groups())
        else:
            raise ValueError(f"unsupported xcodebuild argument for {action}: {arg}")
    require(not required, "missing required xcodebuild arguments: " + ", ".join(required))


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
    require(action == "build" or action in TEST_RESULTS, "unknown Make entry point")
    if action == "bench":
        require(configuration == "Debug", f"bench is Debug only (CONFIG={configuration})")
        bench_values, flags = flags[:6], flags[6:]
    require(configuration and Path(configuration).name == configuration and configuration not in (".", ".."),
            "invalid configuration")
    for key, value in os.environ.items():
        if value or key in ("ARCHS", "VALID_ARCHS"):
            validate_setting(key, value)
    validate_flags(action, configuration, derived, flags)

    with output_locks(derived) as descriptors:
        require(Path(flags[flags.index("-derivedDataPath") + 1]).resolve() == derived,
                "DerivedData path changed while waiting for the build lock; retry")
        lock_bytes = LOCKFILE.read_bytes()
        pins = {p["identity"]: p["state"]["revision"] for p in json.loads(lock_bytes)["pins"]}
        manifest = json.loads((PATCH_DIR / "provenance.json").read_text())
        patch = PATCH_DIR / "paired.patch"
        require(digest(patch.read_bytes()) == manifest["patch"], "incorrect MLX backport patch digest")
        require(all(pins.get(name) == rev for name, rev in manifest["pins"].items()), "unexpected MLX pins")
        toolchain = subprocess.check_output(["xcodebuild", "-version"]).decode().strip()
        key = digest(lock_bytes + patch.read_bytes() + toolchain.encode())
        staging = derived.parent / ".halo-mlx" / key
        packages = staging / "SourcePackages"
        frozen = ["-clonedSourcePackagesDirPath", str(packages), *FROZEN]
        resolver = ["xcodebuild", "-resolvePackageDependencies", "-project", "Halo.xcodeproj", "-scheme", "Halo",
                    "-derivedDataPath", str(derived), *frozen]
        build = Path("build").resolve()
        if action == "bench":
            require((staging / "prepared").is_file(),
                    "offline bench needs prepared packages; run make build with the same DERIVED and Xcode")
        staging.mkdir(parents=True, exist_ok=True)
        prepare(staging, resolver, pins, manifest, patch, descriptors)
        require(LOCKFILE.read_bytes() == lock_bytes, "resolver replaced the committed dependency lock")
        print(f"MLX preparation: {packages} ({toolchain!r}, patch {manifest['patch']})", flush=True)
        if action == "bench":
            check_bench_artifacts(packages, pins)
            run_directory = write_bench_plan(build, bench_values)
        signer = subprocess.check_output(["Scripts/dev-signing.sh", "identity", configuration]).decode().strip()
        stamp = derived / ("signer-" + configuration)
        services = derived / "Build/Products" / configuration / "Halo.app/Contents/XPCServices"
        if (not stamp.exists() or stamp.read_text().strip() != (signer or "adhoc")) and services.exists():
            shutil.rmtree(services)
        receipt_path = derived / f"mlx-{configuration}-{action}.json"
        receipt_path.unlink(missing_ok=True)
        cmd = ["xcodebuild", "build" if action == "build" else "test", *flags, *frozen]
        if action != "build":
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
        check_sources(packages, pins, manifest, must_be_patched=True)
        require(LOCKFILE.read_bytes() == lock_bytes, "build replaced the committed dependency lock")
        run.check_returncode()
        evidence = compiler_evidence(
            derived, configuration, packages / "checkouts/mlx-swift" / CORE, manifest, action, toolchain)
        receipt = {"action": action, "toolchain": toolchain, "lockSHA256": digest(lock_bytes),
                   "pins": manifest["pins"], "core": manifest["core"], "patch": manifest["patch"],
                   "source": str(packages), "compiler": evidence}
        atomic_write(receipt_path, json.dumps(receipt, indent=2) + "\n")
        atomic_write(stamp, (signer or "adhoc") + "\n")
        if action == "bench":
            subprocess.run([sys.executable, "-I", "Evals/asr-bench/bench.py", "score", run_directory],
                           check=True, pass_fds=descriptors)


if __name__ == "__main__":
    try:
        derived = Path(sys.argv[3]).resolve()
        if sys.argv[1] in ("clean", "resolve"):
            maintain(sys.argv[1], derived)
        else:
            invoke(sys.argv[1], sys.argv[2], derived, sys.argv[4:])
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"MLX build failed: {error}")
