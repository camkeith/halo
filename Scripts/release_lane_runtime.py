"""Observe retained unsigned startup images, not normal app or service operation."""

from pathlib import Path
import re
import subprocess
import tempfile

from release_lane_evidence import verify_lane_evidence
from release_lanes import HALO_BUNDLES, SPARKLE_VERSION, TEST_FRAMEWORKS, TEST_LIBRARIES, inspect_lane, lane_problems


DYLD_IMAGE = re.compile(r"dyld\[\d+\]: <[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}> (/.+)")
DYLD_RECORD = re.compile(r"dyld\[\d+\]:\s*<")
STARTUP_STOP = {
    "Debug": ("stdout", "probe failed: relativePath"),
    "Distribution": ("stderr", "[app] distribution startup blocked: protected storage unavailable"),
}
PREMAIN_STOP = "halo lane probe: stopped before main\n"


def executable_path(app, target):
    return app / HALO_BUNDLES[target][0] / "Contents/MacOS" / target


def loaded_image_problems(app, lane, trace, *, target="Halo", probe=None):
    executable = executable_path(app, target)
    expected = {executable}
    if probe is not None:
        expected.add(probe)
    if target == "Halo" and lane == "Debug":
        expected.add(executable.with_suffix(".debug.dylib"))
    elif target == "Halo" and lane == "Distribution":
        expected.add(app / SPARKLE_VERSION / "Sparkle")
    label = lane if target == "Halo" else f"{lane}/{target}"
    loaded, problems = set(), []
    for line in trace.splitlines():
        match = DYLD_IMAGE.fullmatch(line)
        if match:
            loaded.add(Path(match[1]))
        elif DYLD_RECORD.match(line):
            problems.append(f"{label}: malformed dyld image record")
    problems.extend(f"{label}: missing loaded image: {path}" for path in sorted(expected - loaded))
    for path in sorted(loaded - expected):
        system = path.is_relative_to("/System/Library") or path.is_relative_to("/usr/lib")
        test = TEST_FRAMEWORKS.intersection(path.parts) or path.name in TEST_LIBRARIES
        if not system or test or "Sparkle.framework" in path.parts or ".." in path.parts:
            problems.append(f"{label}: unexpected loaded image: {path}")
    return problems


def check_probe(app, lane, target, result, probe):
    if probe is None:
        stream, marker = STARTUP_STOP[lane]
        stopped = result.returncode == 1 and any(line.endswith(marker) for line in getattr(result, stream).splitlines())
    else:
        stopped = result.returncode == 86 and result.stdout == PREMAIN_STOP
    if not stopped:
        raise ValueError(f"{lane}/{target}: expected startup stop was not observed (exit {result.returncode})")
    problems = loaded_image_problems(app, lane, result.stderr, target=target, probe=probe)
    if problems:
        raise ValueError("\n".join(problems))


def run_probe(root, app, lane, target, probe=None):
    settings = ["DYLD_PRINT_LIBRARIES=1", "OS_ACTIVITY_DT_MODE=YES"]
    args = []
    profile = ('(version 1)(allow default)(deny network*)(deny file-write*)'
               '(allow file-write* (literal "/dev/null"))')
    if probe is not None:
        # No launchd service or keychain lookup is needed to observe the loader.
        profile += '(deny mach-lookup)'
        settings.append(f"DYLD_INSERT_LIBRARIES={probe}")
    elif lane == "Debug":
        # A missing operand exits before even reading permissions.
        args.append("-HaloPermissionProbe")
    result = subprocess.run(
        ["/usr/bin/sandbox-exec", "-p", profile, "/usr/bin/env", "-i", *settings,
         executable_path(app, target), *args],
        env={}, cwd=root, capture_output=True, text=True, errors="replace", timeout=20,
    )
    check_probe(app, lane, target, result, probe)


def verify_startup_images(root, lane, *, service=None):
    app = verify_lane_evidence(root, lane).resolve(strict=True)
    problems = lane_problems(lane, *inspect_lane(app))
    if problems:
        raise ValueError("\n".join(problems))
    if service is None and lane in STARTUP_STOP:
        run_probe(root, app, lane, "Halo")
        print(f"ok {lane}: observed unsigned startup images and expected early exit", flush=True)
        return

    target = service or "Halo"
    # The throwaway dylib exits during initialization. It is outside the
    # fingerprinted bundle and does not add a production launch option.
    with tempfile.TemporaryDirectory(prefix="lane-stop-", dir=root / "build") as temporary:
        probe = Path(temporary).resolve(strict=True) / "stop.dylib"
        subprocess.run(
            ["/usr/bin/xcrun", "--sdk", "macosx", "clang", "-arch", "arm64", "-dynamiclib",
             "-Wl,-install_name," + str(probe), "-o", probe, root / "Scripts/release_lane_stop.c"],
            check=True,
        )
        run_probe(root, app, lane, target, probe)
    print(f"ok {lane}/{target}: observed unsigned startup images and pre-main stop", flush=True)
