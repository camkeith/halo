"""Notarize a signed export, package the DMG, and verify it without publishing."""

import argparse
from contextlib import contextmanager
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_approval import read_object, source_receipt
from release_export import check_export, check_local_release, requirement_argument, tool_output
from release_inputs import ReleaseInputs, check_bundle_builds, digest
from release_lanes import HALO_BUNDLES
from release_plan import fixture_plan
from release_published import verify_published_fixture


CODESIGN = "/usr/bin/codesign"
DITTO = "/usr/bin/ditto"
GIT = "/usr/bin/git"
HDIUTIL = "/usr/bin/hdiutil"
SPCTL = "/usr/sbin/spctl"
SYSPOLICY = "/usr/bin/syspolicy_check"
XCRUN = "/usr/bin/xcrun"
NOTICES = "ThirdPartyNotices.txt"
SHA256 = r"[0-9a-f]{64}"
JOB_ID = r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"
ROOT = Path(__file__).resolve().parent.parent
LEGAL_PATHS = ("privacy.md", "terms.md")
DETACH_WAIT = 5  # seconds before a held volume is ejected by force


def sha256(path):
    with path.open("rb") as stream:
        return digest(stream)


def canonical_legal_hashes(commit):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("COMMIT must be a full lowercase commit SHA")
    git = [GIT, "-C", ROOT, "--no-replace-objects"]
    try:
        kind = subprocess.check_output([*git, "cat-file", "-t", commit], stderr=subprocess.DEVNULL)
        if kind != b"commit\n":
            raise ValueError("COMMIT must name a candidate commit")
        return {name: hashlib.sha256(subprocess.check_output(
            [*git, "cat-file", "blob", f"{commit}:docs/legal/{name}"], stderr=subprocess.DEVNULL
        )).hexdigest() for name in LEGAL_PATHS}
    except subprocess.CalledProcessError:
        raise ValueError("cannot read canonical legal documents from candidate commit") from None


def mounted_legal_hashes(app, canonical):
    mounted = {}
    for name, expected in canonical.items():
        path = app / "Contents/Resources" / name
        actual = sha256(path) if not path.is_symlink() and path.is_file() else None
        if actual != expected:
            raise ValueError(f"mounted legal document does not match candidate commit: {name}")
        mounted[name] = actual
    return {"canonical": canonical, "mounted": mounted}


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


def submission_hint(output):
    """Name the submission so its log can be read; never echo other tool output."""
    found = re.search(rf'"id"\s*:\s*"({JOB_ID})"', output or "")
    return f"; read Apple's log with `xcrun notarytool log {found[1]}` and the same keychain profile" if found else ""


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


def package_inputs(directory, plan_path, commit):
    plan = read_receipt(plan_path)
    try:
        inputs = ReleaseInputs(plan["tag"], plan["build"], commit)
    except (KeyError, TypeError):
        raise ValueError("invalid fixture release plan") from None
    if plan.get("commit") != commit:
        raise ValueError("fixture plan does not match requested COMMIT")
    if plan != fixture_plan(inputs) or plan["promotable"] is not False:
        raise ValueError("invalid fixture release plan")
    try:
        source = source_receipt(read_receipt(directory / "source-receipt.json"))
    except (KeyError, TypeError, AttributeError):
        raise ValueError("invalid source-receipt.json") from None
    if source.inputs != inputs:
        raise ValueError("source receipt does not match the release plan")
    return inputs


def check_package_builds(app, inputs):
    metadata = {}
    for name, (location, _) in HALO_BUNDLES.items():
        info = app / location / "Contents/Info.plist"
        for path in (info, *info.parents):
            if path.is_symlink():
                raise ValueError(f"{name}: bundle metadata path must not traverse symlinks")
            if path == app:
                break
        metadata[name] = read_object(info, plistlib.loads)[0]
    check_bundle_builds(inputs, metadata)


def stage_receipt(path, receipt):
    path.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")
    sync_path(path)


def sync_path(path, flags=os.O_RDONLY):
    fd = os.open(path, flags | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def sync_bundle(path):
    for child in path.iterdir():
        if child.is_symlink():
            continue
        if child.is_dir():
            sync_bundle(child)
        else:
            sync_path(child)
    sync_path(path, os.O_RDONLY | os.O_DIRECTORY)


def bundle_binding(path):
    fingerprint = app_fingerprint(path)
    info = path.lstat()
    return {"device": info.st_dev, "inode": info.st_ino, "sha256": fingerprint}


def swap_bundles(first, second):
    # Darwin RENAME_SWAP atomically exchanges the two nonempty directories.
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
    rename.restype = ctypes.c_int
    if rename(os.fsencode(first), os.fsencode(second), 0x00000002) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


@contextmanager
def package_lock(directory, expected_identity):
    fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(fd)
        if (info.st_dev, info.st_ino) != expected_identity:
            raise ValueError("candidate directory changed before packaging")
        if info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o700:
            raise ValueError("packaging requires an owned private candidate directory (mode 0700)")
        # The lock serializes cooperating writers. Apple tools still use paths,
        # so the staging directory and its ancestors must not be moved in use.
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


class PackageRelease:
    def __init__(self, directory, team, *, feed_url, public_key, profile=None, identity=None,
                 tool=tool_output, check_app=check_export):
        directory = directory.absolute()
        if any(path.is_symlink() for path in (*reversed(directory.parents), directory)):
            raise ValueError("RELEASE_DIR must not traverse symlinks")
        if not directory.is_dir():
            raise ValueError("RELEASE_DIR must be an existing candidate directory")
        if not re.fullmatch(r"[A-Z0-9]{10}", team):
            raise ValueError("TEAM_ID must be exactly ten uppercase ASCII letters or digits")
        info = directory.stat()
        self.directory = directory.resolve()
        self.directory_identity = (info.st_dev, info.st_ino)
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
        try:
            output = self.run(XCRUN, "notarytool", "submit", artifact, *auth,
                              "--wait", "--timeout", "60m", "--output-format", "json")
        except ValueError as error:
            raise ValueError(f"{error}{submission_hint(getattr(error.__cause__, 'stdout', None))}") from error
        response = json.loads(output)
        if not isinstance(response, dict) or response.get("status") != "Accepted":
            raise ValueError(f"notary submission not accepted{submission_hint(output)}")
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
        with package_lock(self.directory, self.directory_identity):
            return self.complete_app()

    def complete_app(self):
        if os.path.lexists(self.app_receipt):
            raise ValueError("app-notary.json already exists; use a fresh candidate directory")
        pending = self.directory / ".app-pending"
        if not os.path.lexists(pending):
            self.prepare_app(pending)

        staged = pending / self.app.name
        record = pending / self.app_receipt.name
        bindings_path = pending / "bundles.json"
        if pending.is_symlink() or not pending.is_dir() or set(pending.iterdir()) != {staged, record, bindings_path}:
            raise ValueError("invalid pending app package")
        receipt = read_receipt(record)
        read_log(receipt)
        bindings = read_receipt(bindings_path)
        original, stapled = bindings.get("original"), bindings.get("stapled")
        current, staged_binding = bundle_binding(self.app), bundle_binding(staged)
        if (current, staged_binding) == (original, stapled):
            self.check_pending_app(staged, receipt, staged_binding)
            swap_bundles(self.app, staged)
        elif (current, staged_binding) == (stapled, original):
            self.check_pending_app(self.app, receipt, current)
        else:
            raise ValueError("existing Halo.app does not belong to the pending app package")

        # Only the receipt makes the verified bundle eligible for packaging.
        sync_path(pending, os.O_RDONLY | os.O_DIRECTORY)
        sync_path(self.directory, os.O_RDONLY | os.O_DIRECTORY)
        os.link(record, self.app_receipt)
        sync_path(self.directory, os.O_RDONLY | os.O_DIRECTORY)
        shutil.rmtree(pending)
        return receipt

    def check_pending_app(self, app, receipt, binding):
        if binding["sha256"] != receipt.get("app_sha256"):
            raise ValueError("pending app differs from its notarization receipt")
        self.check_stapled_app(app)

    def prepare_app(self, pending):
        original = bundle_binding(self.app)
        with tempfile.TemporaryDirectory(dir=self.directory) as temporary:
            work = Path(temporary)
            ready = work / "ready"
            ready.mkdir(mode=0o700)
            app = ready / self.app.name
            self.run(DITTO, self.app, app)
            if app_fingerprint(app) != original["sha256"]:
                raise ValueError("staged app differs from the exported app")
            self.check_signed_app(app)
            self.run(SYSPOLICY, "notary-submission", app)
            archive = work / "Halo.zip"
            self.run(DITTO, "-c", "-k", "--sequesterRsrc", "--keepParent", app, archive)
            receipt = self.notarize(archive)
            if app_fingerprint(app) != original["sha256"] or bundle_binding(self.app) != original:
                raise ValueError("exported app changed during submission")
            self.run(XCRUN, "stapler", "staple", app)
            self.check_stapled_app(app)
            stapled = bundle_binding(app)
            receipt["app_sha256"] = stapled["sha256"]
            sync_bundle(app)
            stage_receipt(ready / self.app_receipt.name, receipt)
            stage_receipt(ready / "bundles.json", {"original": original, "stapled": stapled})
            sync_path(ready, os.O_RDONLY | os.O_DIRECTORY)
            ready.rename(pending)
            sync_path(self.directory, os.O_RDONLY | os.O_DIRECTORY)

    def verified_app_receipt(self, *, inputs=None):
        receipt = read_receipt(self.app_receipt)
        read_log(receipt)
        if app_fingerprint(self.app) != receipt.get("app_sha256"):
            raise ValueError("stapled app differs from app notarization receipt")
        if inputs is not None:
            check_package_builds(self.app, inputs)
        self.check_stapled_app(self.app)
        return receipt

    def check_signed_dmg(self, image):
        self.run(CODESIGN, "--verify", "--strict", "-R", requirement_argument(self.team, None), image)
        display = self.run(CODESIGN, "--display", "--verbose=4", image)
        if not re.search(r"^Timestamp=\S", display, re.MULTILINE):
            raise ValueError("DMG signature is missing a secure timestamp")

    def detach(self, mount):
        """Gatekeeper or Spotlight may still hold a fresh volume: wait once, then eject it by force."""
        try:
            self.run(HDIUTIL, "detach", mount)
        except ValueError:
            time.sleep(DETACH_WAIT)
            try:
                self.run(HDIUTIL, "detach", "-force", mount)
            except ValueError as error:
                raise ValueError(f"{error}; eject the volume at {mount} by hand") from error

    def readback(self, image, app_sha256, notices_sha256, *, canonical_legal=None):
        scratch = Path(tempfile.gettempdir()).resolve()
        if scratch == self.directory or self.directory in scratch.parents:
            raise ValueError("mount scratch must be outside RELEASE_DIR")
        self.check_signed_dmg(image)
        self.run(XCRUN, "stapler", "validate", image)
        self.run(HDIUTIL, "verify", image)
        temporary = Path(tempfile.mkdtemp(prefix="halo-release-mount-", dir=scratch))
        mount = temporary / "mount"
        mount.mkdir()
        try:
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
                if canonical_legal is not None:
                    return mounted_legal_hashes(app, canonical_legal)
            finally:
                self.detach(mount)
        finally:
            # Never clean up inside a volume that is still mounted: that fails and hides the real error.
            if not os.path.ismount(mount):
                shutil.rmtree(temporary)

    def package_dmg(self):
        if not self.profile or not self.identity or self.identity == "-":
            raise ValueError("NOTARY_PROFILE and DMG_SIGN_IDENTITY are required")
        with package_lock(self.directory, self.directory_identity):
            return self.complete_dmg()

    def complete_dmg(self):
        pending = self.directory / ".dmg-pending"
        if os.path.lexists(self.dmg_receipt) or (os.path.lexists(self.dmg) and not os.path.lexists(pending)):
            raise ValueError("DMG or receipt already exists; use a fresh candidate directory")
        app = self.verified_app_receipt()
        if self.notices.is_symlink() or not self.notices.is_file() or self.notices.stat().st_size == 0:
            raise ValueError(f"missing nonempty {NOTICES}")
        notices_sha256 = sha256(self.notices)
        image = pending / self.dmg.name
        record = pending / self.dmg_receipt.name
        if os.path.lexists(pending):
            if pending.is_symlink() or not pending.is_dir() or set(pending.iterdir()) != {image, record}:
                raise ValueError("invalid pending DMG package")
            receipt = read_receipt(record)
            self.check_dmg_binding(image, receipt, app)
            if receipt.get("notices_sha256") != notices_sha256:
                raise ValueError("notices differ from the pending DMG package")
            self.readback(image, app["app_sha256"], notices_sha256)
            self.check_dmg_binding(image, receipt, app)
        else:
            receipt = self.prepare_dmg(pending, app, notices_sha256)

        # The final receipt is the completion record. Publish without overwriting
        # either name, and only resume an existing image linked from this stage.
        sync_path(self.directory, os.O_RDONLY | os.O_DIRECTORY)
        if not os.path.lexists(self.dmg):
            os.link(image, self.dmg)
        elif (self.dmg.is_symlink() or not self.dmg.is_file() or not self.dmg.samefile(image)):
            raise ValueError("existing Halo.dmg does not belong to the pending package")
        sync_path(self.directory, os.O_RDONLY | os.O_DIRECTORY)
        os.link(record, self.dmg_receipt)
        sync_path(self.directory, os.O_RDONLY | os.O_DIRECTORY)
        image.unlink()
        record.unlink()
        pending.rmdir()
        return receipt

    def prepare_dmg(self, pending, app, notices_sha256):
        with tempfile.TemporaryDirectory(dir=self.directory) as temporary:
            work = Path(temporary)
            stage = work / "stage"
            stage.mkdir()
            self.run(DITTO, self.app, stage / self.app.name)
            self.run(DITTO, self.notices, stage / self.notices.name)
            (stage / "Applications").symlink_to("/Applications")
            ready = work / "ready"
            ready.mkdir(mode=0o700)
            image = ready / self.dmg.name
            self.run(HDIUTIL, "create", "-format", "UDZO", "-volname", "Halo", "-srcfolder", stage, image)
            self.run(CODESIGN, "--sign", self.identity, "--timestamp", image)
            self.check_signed_dmg(image)
            receipt = self.notarize(image, different_from=app["submission_id"])
            self.run(XCRUN, "stapler", "staple", image)
            self.readback(image, app["app_sha256"], notices_sha256)
            receipt.update(app_submission_id=app["submission_id"], app_sha256=app["app_sha256"],
                           notices_sha256=notices_sha256, dmg_sha256=sha256(image), dmg_bytes=image.stat().st_size)
            record = ready / self.dmg_receipt.name
            record.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")
            sync_path(image)
            sync_path(record)
            sync_path(ready, os.O_RDONLY | os.O_DIRECTORY)
            ready.rename(pending)
        return receipt

    def check_dmg_binding(self, image, receipt, app):
        job = read_log(receipt)
        if job == app["submission_id"] or (receipt.get("app_submission_id"), receipt.get("app_sha256")) != (
            app["submission_id"], app["app_sha256"]
        ):
            raise ValueError("DMG notarization receipt does not match the stapled app")
        if (image.is_symlink() or not image.is_file() or
                image.stat().st_size != receipt.get("dmg_bytes") or sha256(image) != receipt.get("dmg_sha256")):
            raise ValueError("DMG differs from its final stapled receipt")
        return job

    def verify(self, *, commit, plan_path):
        inputs = package_inputs(self.directory, plan_path, commit)
        canonical = canonical_legal_hashes(inputs.commit)
        app = self.verified_app_receipt(inputs=inputs)
        image = read_receipt(self.dmg_receipt)
        job = self.check_dmg_binding(self.dmg, image, app)
        legal_hashes = self.readback(self.dmg, app["app_sha256"], image.get("notices_sha256"),
                                     canonical_legal=canonical)
        if sha256(self.dmg) != image["dmg_sha256"]:
            raise ValueError("DMG changed during readback")
        return {"app_submission_id": app["submission_id"], "dmg_submission_id": job,
                "app_sha256": app["app_sha256"], "promotable": False,
                "dmg_sha256": image["dmg_sha256"], "dmg_bytes": image["dmg_bytes"],
                "tag": inputs.tag, "build": inputs.build, "commit": inputs.commit, "legal_hashes": legal_hashes}


def local_release(directory, team, profile, identity, *, tool=tool_output, check_app=check_local_release):
    """Notarize and package the Release app that Scripts/release-local.sh signed (design D10).

    The one caller that submits today: the lead runs it with their own credentials. It takes a plain Release build
    (no Sparkle, no feed), writes no source receipt and publishes nothing, so `release-verify` and promotion refuse
    its output. Run again in the same directory, it resumes after an accepted submission instead of repeating it.
    """
    release = PackageRelease(directory, team, feed_url=None, public_key=None, profile=profile, identity=identity,
                             tool=tool, check_app=lambda app, expected, **_: check_app(app, expected, release.notices))
    version = read_object(release.app / "Contents/Info.plist", plistlib.loads)[0].get("CFBundleShortVersionString")
    if not isinstance(version, str) or not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ValueError("Halo.app has no MAJOR.MINOR.PATCH version")
    if not os.path.lexists(release.app_receipt):
        release.notarize_app()
    if not os.path.lexists(release.dmg_receipt):
        release.package_dmg()
    receipt = read_receipt(release.dmg_receipt)
    release.check_dmg_binding(release.dmg, receipt, release.verified_app_receipt())
    release.run(SPCTL, "--assess", "--type", "open", "--context", "context:primary-signature", release.dmg)
    image = release.directory / f"Halo-{version}.dmg"
    if not os.path.lexists(image):
        os.link(release.dmg, image)
    if image.is_symlink() or not image.samefile(release.dmg):
        raise ValueError(f"{image.name} is not the verified Halo.dmg")
    return image, receipt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=("release-app-notary", "release-dmg", "release-verify", "release-local",
                                          "release-local-signature"))
    args = parser.parse_args()
    try:
        directory = os.environ.get("RELEASE_DIR")
        if not directory:
            raise ValueError("RELEASE_DIR is required")
        mode = os.environ.get("MODE", "")
        if args.stage == "release-local-signature":
            root = Path(directory)
            release = PackageRelease(
                root, os.environ.get("TEAM_ID", ""), feed_url=None, public_key=None,
                check_app=lambda app, team, **_: check_local_release(app, team, root / NOTICES))
            release.check_signed_app(release.app)
            fingerprint = app_fingerprint(release.app)
            print(f"ok release-local-signature: {release.app} sha256={fingerprint}; signature and layout verified")
            return
        if args.stage == "release-local":
            image, receipt = local_release(Path(directory), os.environ.get("TEAM_ID", ""),
                                           os.environ.get("NOTARY_PROFILE"), os.environ.get("DMG_SIGN_IDENTITY"))
            print(f"ok release-local: {image} sha256={receipt['dmg_sha256']}; signed, notarized and stapled, "
                  "not published")
            return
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
        plan = os.environ.get("RELEASE_PLAN")
        if not plan:
            raise ValueError("RELEASE_PLAN is required for local package verification")
        print(json.dumps(release.verify(commit=os.environ.get("COMMIT", ""), plan_path=Path(plan)), sort_keys=True))
        print("ok release-verify: local package only; no release approval or publication")
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        parser.exit(1, f"{args.stage}: {error}\n")
    except subprocess.CalledProcessError:
        parser.exit(1, f"{args.stage}: export verification tool failed\n")


if __name__ == "__main__":
    main()
