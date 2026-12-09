"""Notarize a signed export, package the DMG, and verify it without publishing."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_export import check_export, developer_id_requirement, tool_output
from release_inputs import digest
from release_published import verify_published_fixture


CODESIGN = "/usr/bin/codesign"
DITTO = "/usr/bin/ditto"
HDIUTIL = "/usr/bin/hdiutil"
SYSPOLICY = "/usr/bin/syspolicy_check"
XCRUN = "/usr/bin/xcrun"
NOTICES = "ThirdPartyNotices.txt"
SHA256 = r"[0-9a-f]{64}"
JOB_ID = r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"


def sha256(path):
    with path.open("rb") as stream:
        return digest(stream)


def app_fingerprint(root):
    """Compare app bytes, modes and link targets without following bundle symlinks."""
    if root.is_symlink() or not root.is_dir():
        raise ValueError("expected a real Halo.app directory")
    fingerprint = hashlib.sha256()

    def walk(path):
        mode = path.lstat().st_mode
        if stat.S_ISLNK(mode):
            payload = os.readlink(path)
        elif stat.S_ISDIR(mode):
            payload = None
        elif stat.S_ISREG(mode):
            payload = sha256(path)
        else:
            raise ValueError("unexpected file type in Halo.app")
        entry = (path.relative_to(root).as_posix(), mode, payload)
        fingerprint.update((json.dumps(entry) + "\n").encode())
        if stat.S_ISDIR(mode):
            for child in sorted(path.iterdir()):
                walk(child)

    walk(root)
    return fingerprint.hexdigest()


def read_log(receipt):
    job, log, submitted = (receipt.get(key) for key in ("submission_id", "accepted_log", "submitted_sha256"))
    if not isinstance(job, str) or not re.fullmatch(JOB_ID, job):
        raise ValueError("invalid notarization submission ID")
    if not isinstance(log, dict) or log.get("status") != "Accepted" or log.get("jobId") != job:
        raise ValueError("notary log does not match the accepted submission")
    if not isinstance(submitted, str) or not re.fullmatch(SHA256, submitted) or log.get("sha256") != submitted:
        raise ValueError("notary log does not match the submitted bytes")
    return job


def read_receipt(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"missing {path.name}")
    receipt = json.loads(path.read_text())
    if not isinstance(receipt, dict):
        raise ValueError(f"invalid {path.name}")
    return receipt


def write_receipt(path, receipt):
    with tempfile.TemporaryDirectory(dir=path.parent) as temporary:
        staged = Path(temporary) / path.name
        staged.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")
        os.link(staged, path)  # Publish the complete receipt without replacing an existing one.


class PackageRelease:
    def __init__(self, directory, team, *, feed_url, public_key, profile=None, identity=None,
                 tool=tool_output, check_app=check_export):
        if not directory.is_dir():
            raise ValueError("RELEASE_DIR must be an existing candidate directory")
        if not re.fullmatch(r"[A-Z0-9]{10}", team):
            raise ValueError("TEAM_ID must be exactly ten uppercase ASCII letters or digits")
        self.directory = directory.resolve()
        self.team = team
        self.feed_url = feed_url
        self.public_key = public_key
        self.profile = profile
        self.identity = identity
        self.app = self.directory / "Halo.app"
        self.notices = self.directory / NOTICES
        self.dmg = self.directory / "Halo.dmg"
        self.app_receipt = self.directory / "app-notary.json"
        self.dmg_receipt = self.directory / "dmg-notary.json"
        self.tool = tool
        self.check_app = check_app

    def run(self, tool, *args):
        operation = " ".join(args[:2]) if tool == XCRUN else str(args[0])
        try:
            return self.tool(tool, *args)
        except (subprocess.CalledProcessError, OSError) as error:
            # Do not echo authentication arguments or unfiltered tool diagnostics.
            raise ValueError(f"{operation if tool == XCRUN else Path(tool).name + ' ' + operation} failed") from error

    def notarize(self, artifact, *, different_from=None):
        submitted = sha256(artifact)
        auth = ("--keychain-profile", self.profile)
        response = json.loads(self.run(XCRUN, "notarytool", "submit", artifact, *auth,
                                       "--wait", "--timeout", "30m", "--output-format", "json"))
        if not isinstance(response, dict) or response.get("status") != "Accepted":
            raise ValueError("notary submission not accepted")
        job = response.get("id")
        if not isinstance(job, str) or not re.fullmatch(JOB_ID, job) or job == different_from:
            raise ValueError("expected a distinct notarization submission ID")
        log = json.loads(self.run(XCRUN, "notarytool", "log", job, *auth))
        receipt = {"submission_id": job, "accepted_log": log, "submitted_sha256": submitted}
        read_log(receipt)
        if sha256(artifact) != submitted:
            raise ValueError("artifact changed during submission")
        return receipt

    def check_signed_app(self, app):
        if app.is_symlink() or not app.is_dir():
            raise ValueError("expected a real Halo.app directory")
        self.check_app(app, self.team, feed_url=self.feed_url, public_key=self.public_key)
        self.run(CODESIGN, "--verify", "--deep", "--strict", app)

    def check_stapled_app(self, app):
        self.check_signed_app(app)
        self.run(XCRUN, "stapler", "validate", app)
        self.run(SYSPOLICY, "distribution", app)

    def notarize_app(self):
        if not self.profile:
            raise ValueError("NOTARY_PROFILE is required")
        if self.app_receipt.exists() or self.app_receipt.is_symlink():
            raise ValueError("app-notary.json already exists; use a fresh candidate directory")
        self.check_signed_app(self.app)
        self.run(SYSPOLICY, "notary-submission", self.app)
        original = app_fingerprint(self.app)
        with tempfile.TemporaryDirectory(dir=self.directory) as temporary:
            archive = Path(temporary) / "Halo.zip"
            self.run(DITTO, "-c", "-k", "--sequesterRsrc", "--keepParent", self.app, archive)
            receipt = self.notarize(archive)
        if app_fingerprint(self.app) != original:
            raise ValueError("exported app changed during submission")
        self.run(XCRUN, "stapler", "staple", self.app)
        self.check_stapled_app(self.app)
        receipt["app_sha256"] = app_fingerprint(self.app)
        write_receipt(self.app_receipt, receipt)
        return receipt

    def verified_app_receipt(self):
        receipt = read_receipt(self.app_receipt)
        read_log(receipt)
        if app_fingerprint(self.app) != receipt.get("app_sha256"):
            raise ValueError("stapled app differs from app notarization receipt")
        self.check_stapled_app(self.app)
        return receipt

    def check_signed_dmg(self, image):
        self.run(CODESIGN, "--verify", "--strict", "-R", developer_id_requirement(self.team, None), image)
        display = self.run(CODESIGN, "--display", "--verbose=4", image)
        if not re.search(r"^Timestamp=\S", display, re.MULTILINE):
            raise ValueError("DMG signature is missing a secure timestamp")

    def readback(self, image, app_sha256, notices_sha256):
        self.check_signed_dmg(image)
        self.run(XCRUN, "stapler", "validate", image)
        self.run(HDIUTIL, "verify", image)
        with tempfile.TemporaryDirectory(dir=self.directory) as temporary:
            mount = Path(temporary) / "mount"
            mount.mkdir()
            self.run(HDIUTIL, "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount, image)
            try:
                expected = {"Halo.app", "Applications", NOTICES}
                if {entry.name for entry in mount.iterdir()} != expected:
                    raise ValueError("unexpected mounted DMG contents")
                link = mount / "Applications"
                if not link.is_symlink() or link.readlink() != Path("/Applications"):
                    raise ValueError("missing drag-install link to /Applications")
                app = mount / "Halo.app"
                if app_fingerprint(app) != app_sha256:
                    raise ValueError("mounted app does not match the stapled export")
                self.check_stapled_app(app)
                notices = mount / NOTICES
                if notices.is_symlink() or not notices.is_file() or sha256(notices) != notices_sha256:
                    raise ValueError("mounted notices do not match the staged notices")
            finally:
                self.run(HDIUTIL, "detach", mount)

    def package_dmg(self):
        if not self.profile or not self.identity or self.identity == "-":
            raise ValueError("NOTARY_PROFILE and DMG_SIGN_IDENTITY are required")
        if any(path.exists() or path.is_symlink() for path in (self.dmg, self.dmg_receipt)):
            raise ValueError("DMG or receipt already exists; use a fresh candidate directory")
        app_receipt = self.verified_app_receipt()
        if self.notices.is_symlink() or not self.notices.is_file() or self.notices.stat().st_size == 0:
            raise ValueError(f"missing nonempty {NOTICES}")
        notices_sha256 = sha256(self.notices)
        with tempfile.TemporaryDirectory(dir=self.directory) as temporary:
            stage = Path(temporary) / "stage"
            stage.mkdir()
            self.run(DITTO, self.app, stage / self.app.name)
            self.run(DITTO, self.notices, stage / self.notices.name)
            (stage / "Applications").symlink_to("/Applications")
            image = Path(temporary) / self.dmg.name
            self.run(HDIUTIL, "create", "-format", "UDZO", "-volname", "Halo", "-srcfolder", stage, image)
            self.run(CODESIGN, "--sign", self.identity, "--timestamp", image)
            self.check_signed_dmg(image)
            receipt = self.notarize(image, different_from=app_receipt["submission_id"])
            self.run(XCRUN, "stapler", "staple", image)
            self.readback(image, app_receipt["app_sha256"], notices_sha256)
            receipt.update(app_submission_id=app_receipt["submission_id"], app_sha256=app_receipt["app_sha256"],
                           notices_sha256=notices_sha256, dmg_sha256=sha256(image), dmg_bytes=image.stat().st_size)
            os.link(image, self.dmg)
        write_receipt(self.dmg_receipt, receipt)
        return receipt

    def verify(self):
        app = self.verified_app_receipt()
        image = read_receipt(self.dmg_receipt)
        job = read_log(image)
        if job == app["submission_id"] or (image.get("app_submission_id"), image.get("app_sha256")) != (
            app["submission_id"], app["app_sha256"]
        ):
            raise ValueError("DMG notarization receipt does not match the stapled app")
        if (self.dmg.is_symlink() or not self.dmg.is_file() or
                self.dmg.stat().st_size != image.get("dmg_bytes") or sha256(self.dmg) != image.get("dmg_sha256")):
            raise ValueError("DMG differs from its final stapled receipt")
        self.readback(self.dmg, app["app_sha256"], image.get("notices_sha256"))
        if sha256(self.dmg) != image["dmg_sha256"]:
            raise ValueError("DMG changed during readback")
        return {"app_submission_id": app["submission_id"], "dmg_submission_id": job,
                "dmg_sha256": image["dmg_sha256"], "dmg_bytes": image["dmg_bytes"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=("release-app-notary", "release-dmg", "release-verify"))
    args = parser.parse_args()
    try:
        directory = os.environ.get("RELEASE_DIR")
        if not directory:
            raise ValueError("RELEASE_DIR is required")
        mode = os.environ.get("MODE", "")
        if args.stage == "release-verify" and mode == "published":
            readback = os.environ.get("PUBLISHED_READBACK_DIR")
            if not readback:
                raise ValueError("trusted live published readback is not registered")
            verify_published_fixture(Path(directory), Path(readback))
            print("ok release-verify: published readback fixture only; no live verification or publication")
            return
        if mode not in ("", "local"):
            raise ValueError("only local verification is available")
        if args.stage != "release-verify":
            # Task 7.1 does not issue trusted authorization receipts yet. Do not
            # treat a caller-supplied file or configured credentials as approval.
            raise ValueError("notarization requires the owner-authorized release preflight (task 7.1)")
        feed_url = os.environ.get("RELEASE_FEED_URL")
        public_key = os.environ.get("RELEASE_PUBLIC_ED_KEY")
        if not feed_url or not public_key:
            raise ValueError("RELEASE_FEED_URL and RELEASE_PUBLIC_ED_KEY are required for local package verification")
        release = PackageRelease(Path(directory), os.environ.get("TEAM_ID", ""),
                                 feed_url=feed_url, public_key=public_key)
        print(json.dumps(release.verify(), sort_keys=True))
        print("ok release-verify: local package only; no release approval or publication")
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        parser.exit(1, f"{args.stage}: {error}\n")
    except subprocess.CalledProcessError:
        parser.exit(1, f"{args.stage}: export verification tool failed\n")


if __name__ == "__main__":
    main()
