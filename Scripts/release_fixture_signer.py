"""Pinned Sparkle CLI with disposable fixture trust only."""

import base64
import hashlib
import io
from pathlib import Path
import subprocess
import tarfile

from release_preflight import ROOT, SPARKLE_TOOLS, local_path


# RFC 8032's public test seed, paired with the offline lane's rejected public key.
FIXTURE_SEED = base64.b64encode(bytes.fromhex(
    "9d61b19deffd5a60ba844af492ec2cc4"
    "4449c5697b326919703bac031cae7f60"
)) + b"\n"


class FixtureSigner:
    def __init__(self, root):
        self.root = root.resolve(strict=True)
        relative, expected = SPARKLE_TOOLS
        data = local_path(ROOT / relative).read_bytes()
        if hashlib.sha256(data).hexdigest() != expected:
            raise ValueError("corrupt staged Sparkle tools archive")
        self.tool = self.root / "sign_update"
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:xz") as archive:
            entry = archive.getmember("./bin/sign_update")
            source = archive.extractfile(entry) if entry.isfile() else None
            if source is None:
                raise ValueError("expected a regular Sparkle sign_update tool")
            with source:
                self.tool.write_bytes(source.read())
        self.tool.chmod(0o700)
        self.darwin_temp = Path(subprocess.check_output(
            ["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], text=True).strip()).resolve(strict=True)

    def run(self, *args):
        profile = ('(version 1)(allow default)(deny network*)(deny file-write*)'
                   '(deny mach-lookup (global-name "com.apple.securityd")'
                   ' (global-name "com.apple.SecurityServer"))')
        # Sparkle uses Foundation's atomic replacement only when signing the XML.
        if args[0] == "--disable-signing-warning":
            profile += '(allow file-write* (subpath (param "FIXTURE")) (subpath (param "DARWIN_TEMP")))'
        return subprocess.run(
            ["/usr/bin/sandbox-exec", "-D", f"FIXTURE={self.root}", "-D", f"DARWIN_TEMP={self.darwin_temp}",
             "-p", profile, self.tool, "--ed-key-file", "-", *args],
            cwd=self.root, input=FIXTURE_SEED, capture_output=True, timeout=30,
            env={"HOME": str(self.root), "CFFIXED_USER_HOME": str(self.root),
                 "TMPDIR": str(self.root) + "/", "PATH": "/usr/bin:/bin"},
        )
