"""Preflight the release fixture without signing or fetching dependencies."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parents[1]
LOCK = Path("Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
CACHE = Path(".spm")
STAGED = Path("build/release-pins")
OFFLINE = ["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)(deny network*)"]

XCODEGEN = (
    Path(".tools/xcodegen-2.49.0.zip"),
    "ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53",
)
SPARKLE_TOOLS = (
    STAGED / "Sparkle-2.10.1.tar.xz",
    "1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27",
)
ARTIFACTS = {
    "sparkle": (
        "Sparkle-for-Swift-Package-Manager.zip",
        "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a",
        "Sparkle",
    ),
    "fluidaudio": (
        "NemoTextProcessing.xcframework.zip",
        "fdfebc5ce0938624435aa217d5425394f0b946cc0dd47bd01b66917e671be851",
        "NemoTextProcessing",
    ),
}


def output(*args, cwd=ROOT):
    return subprocess.check_output(args, cwd=cwd)


def digest(stream):
    hashed = hashlib.sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        hashed.update(block)
    return hashed.hexdigest()


def verified_asset(path, expected):
    if not path.is_file():
        raise ValueError(f"missing staged input: {path}")
    with path.open("rb") as source:
        if digest(source) != expected:
            raise ValueError(f"corrupt staged input: {path}")


def check_lock(path, expected):
    if not path.is_file() or path.read_bytes() != expected:
        raise ValueError("Package.resolved differs from the requested commit")


def verify_extracted(archive, prefix, parent):
    """Verify the consumed cache, not only the staged download beside it."""
    with zipfile.ZipFile(archive) as zipped:
        entries = {entry.filename: entry for entry in zipped.infolist()
                   if entry.filename.startswith(f"{prefix}/") and not entry.is_dir()}
        tree = parent / prefix
        if not tree.is_dir():
            raise ValueError(f"missing extracted input: {tree}")
        found = {path.relative_to(parent).as_posix() for path in tree.rglob("*")
                 if path.is_symlink() or not path.is_dir()}
        if set(entries) != found:
            raise ValueError(f"corrupt extracted input inventory: {tree}")
        for name, entry in entries.items():
            path = parent / name
            mode = entry.external_attr >> 16
            with zipped.open(entry) as source:
                if stat.S_ISLNK(mode):
                    valid = path.is_symlink() and os.fsencode(os.readlink(path)) == source.read()
                elif not path.is_symlink() and path.is_file():
                    with path.open("rb") as actual:
                        valid = digest(actual) == digest(source)
                    if mode & 0o111:
                        valid = valid and os.access(path, os.X_OK)
                else:
                    valid = False
            if not valid:
                raise ValueError(f"corrupt extracted input: {path}")


def verify_cache(lock_bytes):
    if not (CACHE / "workspace-state.json").is_file():
        raise ValueError("missing SwiftPM workspace cache; warm with make resolve SCHEME=Distribution")
    workspace = json.loads((CACHE / "workspace-state.json").read_bytes())["object"]
    checkouts = {dep["packageRef"]["identity"]: dep for dep in workspace["dependencies"]}
    for pin in json.loads(lock_bytes)["pins"]:
        identity = pin["identity"]
        state = checkouts.get(identity)
        if not state:
            raise ValueError(f"missing pinned checkout: {identity}")
        name = state["subpath"]
        path = CACHE / "checkouts" / name
        if Path(name).name != name or not (path / ".git").exists():
            raise ValueError(f"missing pinned checkout: {identity}")
        if (output("git", "rev-parse", "HEAD", cwd=path).decode().strip() != pin["state"]["revision"]
                or output("git", "--no-optional-locks", "status", "--porcelain", "--ignored",
                          "--untracked-files=all", cwd=path)):
            raise ValueError(f"corrupt or dirty checkout: {identity}")
    artifacts = {artifact["packageRef"]["identity"]: artifact for artifact in workspace["artifacts"]}
    if artifacts.keys() != ARTIFACTS.keys() or workspace["prebuilts"]:
        raise ValueError("unexpected or missing SwiftPM binary inputs; review the staged input inventory")
    for identity, (asset, checksum, name) in ARTIFACTS.items():
        archive = STAGED / asset
        verified_asset(archive, checksum)
        artifact = artifacts[identity]
        prefix = f"{name}.xcframework"
        parent = CACHE / "artifacts" / identity / name
        if (Path(artifact["path"]) != ROOT / parent / prefix
                or artifact["source"]["checksum"] != checksum):
            raise ValueError(f"corrupt SwiftPM artifact record: {identity}")
        verify_extracted(archive, prefix, parent)
    verified_asset(*SPARKLE_TOOLS)
    verified_asset(*XCODEGEN)
    verify_extracted(XCODEGEN[0], "xcodegen", Path(".tools"))


def release_inputs():
    tag, build, commit = (os.environ.get(key, "") for key in ("TAG", "BUILD", "COMMIT"))
    if not re.fullmatch(r"v(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", tag):
        raise ValueError("TAG must be a stable vMAJOR.MINOR.PATCH")
    if not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("BUILD must be a positive decimal integer")
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("COMMIT must be a full lowercase commit SHA")
    return tag, build, commit


def compiler_inputs(commit):
    head = output("git", "rev-parse", "HEAD").decode().strip()
    if commit != head:
        raise ValueError("COMMIT must match the current HEAD")
    lock_bytes = output("git", "show", f"{commit}:{LOCK.as_posix()}")
    check_lock(LOCK, lock_bytes)
    # Scope the check to the Xcode inputs. The release scripts may be under test.
    inputs = ["project.yml", ".xcode-version", "App", "AppTests", "Services", "Packages", "Design"]
    if output("git", "--no-optional-locks", "status", "--porcelain", "--untracked-files=all", "--", *inputs):
        raise ValueError("Xcode inputs differ from the requested commit")
    return lock_bytes


def toolchain():
    version, build = output(*OFFLINE, "xcodebuild", "-version").decode().splitlines()
    if version != f"Xcode {Path('.xcode-version').read_text().strip()}":
        raise ValueError("installed Xcode does not match .xcode-version")
    metal = output(*OFFLINE, "xcodebuild", "-showComponent", "MetalToolchain").decode().splitlines()
    if "Status: installed" not in metal:
        raise ValueError("missing installed Metal Toolchain")
    metal_build = next(line for line in metal if line.startswith("Build Version:"))
    return {"xcode": f"{version} ({build})", "metal": metal_build.removeprefix("Build Version: ")}


def xcode_command(project, derived):
    # macOS cannot nest the manifest and macro sandboxes inside the outer network-denying sandbox.
    return [*OFFLINE, "xcodebuild", "-IDEPackageSupportDisableManifestSandbox=YES",
            "-project", str(project), "-scheme", "Distribution", "-configuration", "Distribution",
            "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", str(derived),
            "-clonedSourcePackagesDirPath", str(ROOT / CACHE), "-onlyUsePackageVersionsFromResolvedFile",
            "-disableAutomaticPackageResolution", "-skipPackageUpdates", "-packageAuthorizationProvider", "netrc",
            "ARCHS=arm64", "CODE_SIGNING_ALLOWED=NO", "COMPILER_INDEX_STORE_ENABLE=NO",
            "OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox"]


def check_build(info, tag, build, name):
    if info.get("version") != tag[1:] or info.get("build") != build:
        raise ValueError(f"{name}: wrong TAG or BUILD; expected {info.get('version')} / {info.get('build')}")


def build_fixture(action, tag, build, commit, lock_bytes, receipt):
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from release_lanes import inspect_lane, lane_problems

    location = Path("build/release-offline").resolve()
    location.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="preflight-", dir=location) as folder:
        stage = Path(folder)
        project = stage / "Halo.xcodeproj"
        # Xcode resolves INFOPLIST_FILE and other target settings relative to the generated project.
        for name in ("App", "Services"):
            (stage / name).symlink_to(ROOT / name, target_is_directory=True)
        subprocess.run([*OFFLINE, str(ROOT / ".tools/xcodegen/bin/xcodegen"), "generate", "--no-env",
                        "--spec", "project.yml", "--project", stage], check=True)
        pbxproj = project / "project.pbxproj"
        pbxproj.write_text(pbxproj.read_text().replace("lastKnownFileType = wrapper.icon;",
                                                       "lastKnownFileType = folder.iconcomposer.icon;"))
        staged_lock = stage / LOCK
        staged_lock.parent.mkdir(parents=True, exist_ok=True)
        staged_lock.write_bytes(lock_bytes)
        command = xcode_command(project, location / "DerivedData")
        try:
            settings = json.loads(output(*command, "-showBuildSettings", "-json"))
            if [item.get("target") for item in settings] != ["HaloDistribution"]:
                raise ValueError("could not read Distribution app settings")
            settings = settings[0]["buildSettings"]
            check_build({"version": settings.get("MARKETING_VERSION"),
                         "build": settings.get("CURRENT_PROJECT_VERSION")}, tag, build, "HaloDistribution")
            if action == "release-offline":
                archive = stage / "OfflineFixture.xcarchive"
                subprocess.run([*command, "-jobs", "6", "archive", "-archivePath", archive], check=True)
                app = archive / "Products/Applications/Halo.app"
                metadata, nested, images = inspect_lane(app)
                problems = lane_problems("Distribution", metadata, nested, images)
                if problems:
                    raise ValueError("offline fixture layout: " + "; ".join(problems))
                for name, info in metadata.items():
                    check_build({"version": info.get("CFBundleShortVersionString"),
                                 "build": info.get("CFBundleVersion")}, tag, build, name)
                signature = subprocess.run(["/usr/bin/codesign", "-dv", app], capture_output=True, text=True)
                if "TeamIdentifier=not set" not in signature.stderr or "Signature=adhoc" not in signature.stderr:
                    raise ValueError("offline fixture must carry only the arm64 linker's ad hoc signature")
                if subprocess.run(["/usr/bin/codesign", "--verify", "--strict", app], capture_output=True).returncode == 0:
                    raise ValueError("offline fixture unexpectedly passed signed bundle verification")
                (archive / "NON-PROMOTABLE.json").write_text(json.dumps(receipt, indent=2) + "\n")
        finally:
            check_lock(staged_lock, lock_bytes)
            check_lock(LOCK, lock_bytes)
        if action == "release-offline":
            # Keep a brand-new, visibly non-promotable local fixture only after validation.
            if compiler_inputs(commit) != lock_bytes:
                raise ValueError("release inputs changed during the build")
            result = Path(tempfile.mkdtemp(prefix="fixture-", dir=location)) / archive.name
            shutil.move(str(archive), result)
            print(f"offline archive: {result.relative_to(ROOT)}")


def main(action):
    if action not in {"release-preflight", "release-offline"}:
        raise ValueError("unknown preflight action")
    mode = os.environ.get("MODE", "offline")
    if mode in {"authorized", "promotion"}:
        raise ValueError(f"MODE={mode} requires the owner-authorized release lane; offline approval is not a substitute")
    if mode != "offline":
        raise ValueError("unknown preflight MODE")
    if os.environ.get("XCODE_XCCONFIG_FILE"):
        raise ValueError("unset XCODE_XCCONFIG_FILE; offline build settings cannot be overridden")
    os.chdir(ROOT)
    tag, build, commit = release_inputs()
    lock = compiler_inputs(commit)
    verify_cache(lock)
    receipt = {"mode": "offline-fixture", "promotable": False, "tag": tag, "build": build, "commit": commit,
               "lockSHA256": hashlib.sha256(lock).hexdigest(), "updater": "unconfigured", **toolchain()}
    build_fixture(action, tag, build, commit, lock, receipt)
    print(json.dumps(receipt, sort_keys=True))
    print(f"ok {action}: non-promotable, pinned inputs; lock unchanged")


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except (ValueError, OSError, KeyError, StopIteration, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        sys.exit(f"error: {error}")
