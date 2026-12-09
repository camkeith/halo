"""Fetch only the reviewed public archives needed by offline preflight."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_preflight import ARTIFACTS, ROOT, SPARKLE_TOOLS, STAGED, XCODEGEN, verified_asset


def download_archive(url, path):
    # Ignore ~/.curlrc; these public downloads need neither credentials nor cookies.
    subprocess.run(["/usr/bin/curl", "-q", "--fail", "--silent", "--show-error", "--location",
                    "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "15",
                    "--max-time", "180", "--output", path, url], check=True)


def stage_asset(url, destination, checksum, *, download=download_archive):
    if not destination.exists():
        destination.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=".download-", dir=destination.parent) as folder:
            archive = Path(folder) / destination.name
            download(url, archive)
            verified_asset(archive, checksum)
            try:
                os.link(archive, destination)
            except FileExistsError:
                # Another invocation may have staged the same asset. Verify its bytes below.
                pass
    verified_asset(destination, checksum)


def main():
    sparkle = "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1"
    nemo = "https://github.com/FluidInference/text-processing-rs/releases/download/v0.3.4"
    xcodegen = "https://github.com/yonaskolb/XcodeGen/releases/download/2.49.0/xcodegen.zip"
    for base, identity in ((sparkle, "sparkle"), (nemo, "fluidaudio")):
        asset, checksum, _ = ARTIFACTS[identity]
        stage_asset(f"{base}/{asset}", ROOT / STAGED / asset, checksum)
    tools, tools_checksum = SPARKLE_TOOLS
    stage_asset(f"{sparkle}/{tools.name}", ROOT / tools, tools_checksum)
    archive, checksum = XCODEGEN
    stage_asset(xcodegen, ROOT / archive, checksum)
    print("ok release-stage-pins: verified four pinned archives")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"error: {error}")