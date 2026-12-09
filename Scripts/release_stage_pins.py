"""Fetch only the reviewed public archives needed by offline preflight."""

from contextlib import contextmanager
import errno
import os
from pathlib import Path
import secrets
import stat
import subprocess
import sys

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_inputs import digest
from release_preflight import ARTIFACTS, ROOT, SPARKLE_TOOLS, STAGED, XCODEGEN


def download_archive(url, output):
    # Ignore ~/.curlrc; these public downloads need neither credentials nor cookies.
    subprocess.run(["/usr/bin/curl", "-q", "--fail", "--silent", "--show-error", "--location",
                    "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "15",
                    "--max-time", "180", "--", url], stdout=output, check=True)


def unsafe_path(path):
    return ValueError(f"unsafe pin staging path: {path}")


@contextmanager
def open_parent(destination, *, create=False):
    parts = destination.relative_to(ROOT).parts
    if not parts or ".." in parts:
        raise unsafe_path(destination)
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    parent = os.open(ROOT, flags)
    try:
        for part in parts[:-1]:
            if create:
                try:
                    os.mkdir(part, dir_fd=parent)
                except FileExistsError:
                    pass
            try:
                child = os.open(part, flags, dir_fd=parent)
            except OSError as error:
                if error.errno in (errno.ELOOP, errno.ENOTDIR, errno.ENOENT):
                    raise unsafe_path(destination) from error
                raise
            os.close(parent)
            parent = child
        yield parent
    finally:
        os.close(parent)


def verify_existing(parent, destination, checksum):
    try:
        fd = os.open(destination.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
    except FileNotFoundError:
        return False
    except OSError as error:
        if error.errno == errno.ELOOP:
            raise unsafe_path(destination) from error
        raise
    with os.fdopen(fd, "rb") as source:
        if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
            raise unsafe_path(destination)
        if digest(source) != checksum:
            raise ValueError(f"corrupt staged input: {destination}")
    return True


def require_same_parent(parent, destination):
    with open_parent(destination) as current:
        if not os.path.samestat(os.fstat(parent), os.fstat(current)):
            raise unsafe_path(destination)


def stage_asset(url, destination, checksum, *, download=download_archive):
    with open_parent(destination, create=True) as parent:
        if verify_existing(parent, destination, checksum):
            require_same_parent(parent, destination)
            return
        name = f".download-{secrets.token_hex(16)}"
        fd = os.open(name, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=parent)
        try:
            # Curl writes to the already-open file, not a path it has to resolve again.
            with os.fdopen(fd, "w+b") as archive:
                download(url, archive)
                archive.seek(0)
                if digest(archive) != checksum:
                    raise ValueError(f"corrupt staged input: {destination}")
            require_same_parent(parent, destination)
            try:
                os.link(name, destination.name, src_dir_fd=parent, dst_dir_fd=parent, follow_symlinks=False)
            except FileExistsError:
                # Another invocation may have staged the same asset. Verify its bytes below.
                pass
            if not verify_existing(parent, destination, checksum):
                raise ValueError(f"missing staged input: {destination}")
            require_same_parent(parent, destination)
        finally:
            os.unlink(name, dir_fd=parent)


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