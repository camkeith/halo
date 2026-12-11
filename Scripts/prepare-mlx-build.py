"""Build with Halo's pinned MLX source plus the reviewed scheduler and Metal allocator fixes."""
import contextlib
import fcntl
import json
import os
from pathlib import Path
import shlex
import shutil
import stat
import subprocess
import sys


sys.path.insert(0, str(Path(__file__).resolve().parent))
from mlx_backport import (FROZEN, LOCKFILE, apply_backport, atomic_write, backport_inputs, build_receipt,
                          check_committed_inputs, check_sources, digest, require)


def prepare(directory, resolver, pins, manifest, patch, descriptors):
    # SwiftPM writes absolute alternates. Keep the checkout at this path for its entire lifetime.
    packages = directory / "SourcePackages"
    require(packages.resolve() == packages, "prepared packages must have their own directory")
    require(packages != Path(".spm").resolve(), "cannot prepare the ordinary package cache")
    marker = directory / "prepared"
    if not marker.exists():
        if packages.exists() and not (directory / "resolving").exists():
            raise ValueError(f"unrecognized preparation at {directory}")
        if not packages.exists() or not (packages / "workspace-state.json").exists():
            (directory / "resolving").touch()
            subprocess.run(resolver, check=True, pass_fds=descriptors)
    patched = check_sources(packages, pins, manifest, must_be_patched=marker.exists())
    if not patched:
        apply_backport(packages, pins, manifest, patch)
    if not marker.exists():
        atomic_write(marker, manifest["patch"] + "\n")
        (directory / "resolving").unlink(missing_ok=True)
    require(marker.read_text().strip() == manifest["patch"], "unexpected MLX preparation marker")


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


def validate_fixture(action, configuration, flags):
    require(not os.environ.get("XCODE_XCCONFIG_FILE"), "unset XCODE_XCCONFIG_FILE before building fixtures")
    archive = action == "release-lane-archive"
    hosted = action == "build-for-testing"
    configurations = {"release-lane-archive": ("Distribution",), "build-for-testing": ("Debug",),
                      "release-lane-build": ("Debug", "Release")}
    require(configuration in configurations[action], "unexpected release fixture configuration")
    required = {"CODE_SIGN_IDENTITY": "-", "CODE_SIGN_STYLE": "Manual"} if hosted else {"CODE_SIGNING_ALLOWED": "NO"}
    if archive:
        required.update(ARCHS="arm64", OTHER_SWIFT_FLAGS="$(inherited) -DHALO_DISTRIBUTION")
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
    require(not archive or bool(values.get("-archivePath")), "missing Distribution archive path")


def invoke(action, configuration, derived, flags):
    actions = {"build": "build", "test": "test", "test-tsan": "test", "release-lane-build": "build",
               "release-lane-archive": "archive", "build-for-testing": "build-for-testing"}
    require(action in actions, "unknown Make entry point")
    fixture = action in ("release-lane-build", "release-lane-archive", "build-for-testing")
    archive = action == "release-lane-archive"
    scheme = "Distribution" if archive else "Halo"
    if fixture:
        validate_fixture(action, configuration, flags)
    require(configuration and Path(configuration).name == configuration and configuration not in (".", ".."),
            "invalid configuration")
    for arg in flags:
        require(arg.split("=")[0] not in ["-clonedSourcePackagesDirPath", "-resultBundlePath", *FROZEN],
                f"guarded xcodebuild option supplied by caller: {arg}")
    # Keep the command's output location consistent with its signer and compiler receipts.
    for flag, expected in [("-derivedDataPath", derived), ("-configuration", configuration),
                           ("-project", "Halo.xcodeproj"), ("-scheme", scheme)]:
        indexes = [i for i, arg in enumerate(flags) if arg == flag]
        require(len(indexes) == 1 and indexes[0] + 1 < len(flags), f"expected one {flag}")
        value = flags[indexes[0] + 1]
        matches = Path(value).resolve() == derived if flag == "-derivedDataPath" else value == expected
        require(matches, f"unexpected {flag}: {value}")

    archive_path = Path(flags[flags.index("-archivePath") + 1]).resolve() if archive else None
    with output_locks(derived, archive_path) as descriptors:
        if fixture:
            check_committed_inputs(Path.cwd().resolve(), "HEAD")
        require(Path(flags[flags.index("-derivedDataPath") + 1]).resolve() == derived,
                "DerivedData path changed while waiting for the build lock; retry")
        lock_bytes = LOCKFILE.read_bytes()
        pins, manifest, patch = backport_inputs(lock_bytes)
        toolchain = subprocess.check_output(["xcodebuild", "-version"]).decode().strip()
        key = digest(lock_bytes + patch.read_bytes() + toolchain.encode())
        staging = derived.parent / ".halo-mlx" / key
        packages = staging / "SourcePackages"
        frozen = ["-clonedSourcePackagesDirPath", str(packages), *FROZEN]
        resolver = ["xcodebuild", "-resolvePackageDependencies", "-project", "Halo.xcodeproj", "-scheme", scheme,
                    "-derivedDataPath", str(derived), "-packageAuthorizationProvider", "netrc", *frozen]
        build = Path("build").resolve()
        staging.mkdir(parents=True, exist_ok=True)
        prepare(staging, resolver, pins, manifest, patch, descriptors)
        require(LOCKFILE.read_bytes() == lock_bytes, "resolver replaced the committed dependency lock")
        print(f"MLX preparation: {packages} ({toolchain!r}, patch {manifest['patch']})", flush=True)
        signer = ""
        if not fixture:
            signer = subprocess.check_output(["Scripts/dev-signing.sh", "identity", configuration]).decode().strip()
        stamp = derived / ("signer-" + configuration)
        services = derived / "Build/Products" / configuration / "Halo.app/Contents/XPCServices"
        if fixture and not archive:
            # Reusing a normal build directory must not carry signed resources into an unsigned fixture.
            stamp.unlink(missing_ok=True)
            app = services.parents[1]
            if app.exists():
                shutil.rmtree(app)
        if not fixture and (not stamp.exists() or stamp.read_text().strip() != (signer or "adhoc")) and services.exists():
            shutil.rmtree(services)
        receipt_path = derived / f"mlx-{configuration}-{action}.json"
        receipt_path.unlink(missing_ok=True)
        cmd = ["xcodebuild", actions[action], *flags, *frozen]
        if actions[action] == "test":
            build.mkdir(parents=True, exist_ok=True)
            result = build / ("TestTSan.xcresult" if action == "test-tsan" else "Test.xcresult")
            if result.exists():
                shutil.rmtree(result)
            if action == "test-tsan":
                cmd.extend(["-enableThreadSanitizer", "YES"])
            cmd.extend(["-resultBundlePath", str(result)])
        if signer:
            cmd.extend(["CODE_SIGN_IDENTITY=" + signer, "CODE_SIGN_STYLE=Manual"])
        print(shlex.join(cmd), flush=True)
        run = subprocess.run(cmd, pass_fds=descriptors)
        run.check_returncode()
        require(LOCKFILE.read_bytes() == lock_bytes, "build replaced the committed dependency lock")
        receipt = build_receipt(derived, configuration, packages, pins, manifest, lock_bytes, toolchain, action)
        atomic_write(receipt_path, json.dumps(receipt, indent=2) + "\n")
        if not fixture:
            atomic_write(stamp, (signer or "adhoc") + "\n")


if __name__ == "__main__":
    try:
        derived = Path(sys.argv[3]).resolve()
        if sys.argv[1] in ("clean", "resolve"):
            maintain(sys.argv[1], derived, sys.argv[4:])
        else:
            invoke(sys.argv[1], sys.argv[2], derived, sys.argv[4:])
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"MLX build failed: {error}")
