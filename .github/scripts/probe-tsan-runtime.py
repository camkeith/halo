"""Compare the pinned compiler's plain and TSan startup without Halo or XCTest."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import sys


def command(*arguments):
    return subprocess.check_output(arguments, text=True).strip()


def run_probe(output):
    output.mkdir(parents=True, exist_ok=False)
    toolchain = command("xcodebuild", "-version")
    assert toolchain == "Xcode 26.0.1\nBuild version 17A400", toolchain
    record = {"xcode": toolchain, "macOS": command("sw_vers"), "arch": command("uname", "-m"), "lanes": {}}
    with tempfile.TemporaryDirectory(prefix="halo-pinned-tsan-startup-") as temporary:
        root = Path(temporary)
        source = root / "probe.c"
        source_text = '#include <stdio.h>\nint main(void) { return puts("entered main") == EOF; }\n'
        source.write_text(source_text)
        (output / "probe.c").write_text(source_text)
        env = os.environ.copy()
        env.pop("TSAN_OPTIONS", None)
        env.pop("DYLD_INSERT_LIBRARIES", None)
        for name, flags in (("plain", []), ("tsan", ["-fsanitize=thread"])):
            binary = root / name
            subprocess.run(["xcrun", "clang", *flags, source, "-o", binary], check=True)
            dependencies = command("otool", "-L", binary)
            assert ("libclang_rt.tsan_osx_dynamic.dylib" in dependencies) == (name == "tsan"), dependencies
            test = subprocess.run([binary], capture_output=True, text=True, env=env, timeout=15)
            record["lanes"][name] = {"exit": test.returncode, "stdout": test.stdout, "stderr": test.stderr}
            (output / f"{name}-libraries.txt").write_text(dependencies + "\n")
    (output / "startup.json").write_text(json.dumps(record, indent=2) + "\n")
    print(json.dumps(record, indent=2))
    return all(lane["exit"] == 0 and lane["stdout"] == "entered main\n" for lane in record["lanes"].values())


if __name__ == "__main__":
    sys.exit(0 if run_probe(Path(sys.argv[1])) else 1)
