"""Observe startup of retained unsigned apps, not normal app or service operation."""

from pathlib import Path
import re
import subprocess

from release_lane_evidence import verify_lane_evidence
from release_lanes import SPARKLE_VERSION, TEST_FRAMEWORKS, TEST_LIBRARIES, inspect_lane, lane_problems


DYLD_IMAGE = re.compile(r"^dyld\[\d+\]: <[0-9a-fA-F-]{36}> (/.+)$", re.MULTILINE)
STARTUP_STOP = {
    "Debug": ("stdout", "probe failed: relativePath"),
    "Distribution": ("stderr", "[app] distribution startup blocked: protected storage unavailable"),
}


def loaded_image_problems(app, lane, trace):
    expected = {app / "Contents/MacOS/Halo"}
    if lane == "Debug":
        expected.add(app / "Contents/MacOS/Halo.debug.dylib")
    elif lane == "Distribution":
        expected.add(app / SPARKLE_VERSION / "Sparkle")
    else:
        raise ValueError(f"no safe startup probe for {lane}")
    loaded = {Path(name) for name in DYLD_IMAGE.findall(trace)}
    problems = [f"{lane}: missing loaded image: {path}" for path in sorted(expected - loaded)]
    for path in sorted(loaded - expected):
        system = path.is_relative_to("/System/Library") or path.is_relative_to("/usr/lib")
        test = TEST_FRAMEWORKS.intersection(path.parts) or path.name in TEST_LIBRARIES
        if not system or test or "Sparkle.framework" in path.parts or ".." in path.parts:
            problems.append(f"{lane}: unexpected loaded image: {path}")
    return problems


def verify_startup_images(root, lane):
    if lane not in STARTUP_STOP:
        raise ValueError(f"no safe startup probe for {lane}")
    app = verify_lane_evidence(root, lane).resolve(strict=True)
    problems = lane_problems(lane, *inspect_lane(app))
    if problems:
        raise ValueError("\n".join(problems))
    # Debug uses a deliberately invalid probe argument. It exits before even reading permissions.
    # Distribution must take the existing maintenance stop, before creating NSApplication.
    args = ["-HaloPermissionProbe"] if lane == "Debug" else []
    profile = ('(version 1)(allow default)(deny network*)(deny file-write*)'
               '(allow file-write* (literal "/dev/null"))')
    result = subprocess.run(
        ["/usr/bin/sandbox-exec", "-p", profile, "/usr/bin/env", "-i", "DYLD_PRINT_LIBRARIES=1",
         "OS_ACTIVITY_DT_MODE=YES", app / "Contents/MacOS/Halo", *args],
        env={}, cwd=root, capture_output=True, text=True, errors="replace", timeout=20,
    )
    stream, marker = STARTUP_STOP[lane]
    if result.returncode != 1 or not any(line.endswith(marker) for line in getattr(result, stream).splitlines()):
        raise ValueError(f"{lane}: expected credential-free startup stop was not observed (exit {result.returncode})")
    problems = loaded_image_problems(app, lane, result.stderr)
    if problems:
        raise ValueError("\n".join(problems))
    print(f"ok {lane}: observed unsigned startup images and expected early exit", flush=True)
