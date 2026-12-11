"""Build a non-promotable release fixture in a private, offline workspace."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import pwd
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile

if __name__ == "__main__":
    # Python's isolated mode omits the script directory from sys.path.
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_inputs import ReleaseInputs, SourceReceipt, check_build, check_bundle_builds, digest
from release_lanes import OFFLINE_UPDATER, inspect_lane, lane_problems
from release_plan import fixture_plan


ROOT = Path(__file__).resolve().parents[1]
LOCK = Path("Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
CACHE = Path(".spm")
STAGED = Path("build/release-pins")
OFFLINE = ROOT / "build/release-offline"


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


def local_path(path, root=None):
    """Check all existing ancestors rather than following redirected inputs."""
    root = ROOT if root is None else root
    for name in path.relative_to(root).parts:
        if name == "..":
            raise ValueError(f"release input escapes its root: {path}")
        root /= name
        if root.is_symlink():
            raise ValueError(f"symlinked release input: {root}")
    return path


def sandboxed(action):
    location = local_path(OFFLINE)
    location.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="preflight-", dir=location) as folder:
        stage = Path(folder).resolve()
        temp = stage / "tmp"
        temp.mkdir()
        home = stage / "home"
        home.mkdir()
        account = pwd.getpwuid(os.getuid())
        xcode = Path("Library/Developer/Xcode/XcodeToMetalToolchainIndexMapping.plist")
        metal_mapping = Path(account.pw_dir) / xcode
        if metal_mapping.is_file():
            (home / xcode).parent.mkdir(parents=True)
            shutil.copyfile(metal_mapping, home / xcode)
        # Do not forward shell configuration, credentials or tool/build overrides.
        env = {key: os.environ[key] for key in ("TAG", "BUILD", "COMMIT", "RELEASE_PLAN") if key in os.environ}
        # XcodeGen needs the current username; use the account record, not the caller's value.
        env.update(PATH="/usr/bin:/bin:/usr/sbin:/sbin", TMPDIR=str(temp), HOME=str(home),
                   CFFIXED_USER_HOME=str(home), USER=account.pw_name, LOGNAME=account.pw_name,
                   GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null")
        # Foundation's atomic file replacement uses the OS-managed per-user temporary directory.
        darwin_temp = Path(subprocess.check_output(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"],
                                                  env=env).decode().strip()).resolve(strict=True)
        profile = ('(version 1)(allow default)(deny network*)(deny file-write*)'
                   '(allow file-write* (subpath (param "STAGE")) (subpath (param "DARWIN_TEMP"))'
                   ' (literal "/dev/null"))')
        entry = ("import sys; from pathlib import Path; sys.path.insert(0, sys.argv[1]); "
                 "from release_preflight import run; run(sys.argv[2], Path(sys.argv[3]))")
        subprocess.run(["/usr/bin/sandbox-exec", "-D", f"STAGE={stage}", "-D", f"DARWIN_TEMP={darwin_temp}", "-p", profile,
                        sys.executable, "-I", "-B", "-c", entry, Path(__file__).parent, action, stage], cwd=ROOT,
                       env=env, check=True)
        if action == "release-offline":
            archive = stage / "OfflineFixture.xcarchive"
            if not (archive / "NON-PROMOTABLE.json").is_file():
                raise ValueError("missing verified offline archive")
            result = Path(tempfile.mkdtemp(prefix="fixture-", dir=location)) / archive.name
            archive.rename(result)
            print(f"offline archive: {result.relative_to(ROOT)}")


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
        if tree.is_symlink():
            raise ValueError(f"corrupt extracted input root: {tree}")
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
                    valid = valid and (path.stat().st_mode & 0o111) == (mode & 0o111)
                else:
                    valid = False
            if not valid:
                raise ValueError(f"corrupt extracted input: {path}")


def verify_checkout(path, revision, identity):
    def git(*args):
        return output("/usr/bin/git", "--no-replace-objects", "--no-optional-locks", *args, cwd=path)

    def invalid(name):
        return ValueError(f"corrupt or dirty checkout: {identity}/{name}")

    if (not (path / ".git").exists() or git("rev-parse", "HEAD").decode().strip() != revision
            or git("status", "--porcelain", "--ignored", "--untracked-files=all", "--ignore-submodules=none")):
        raise ValueError(f"corrupt or dirty checkout: {identity}")

    # An index may mark paths assume-unchanged or skip-worktree. Compare the actual
    # files to the pinned tree's blob IDs, without Git status, filters or stat caching.
    for entry in git("ls-tree", "-r", "-z", revision).split(b"\0")[:-1]:
        metadata, raw_name = entry.split(b"\t", 1)
        mode, kind, oid = metadata.split()
        name = os.fsdecode(raw_name)
        target = local_path(path / name, path)
        if mode == b"160000" and kind == b"commit" and target.is_dir():
            verify_checkout(target, oid.decode(), f"{identity}/{name}")
            continue
        if kind != b"blob" or mode not in {b"100644", b"100755"} or not target.is_file():
            raise invalid(name)
        with target.open("rb") as source:
            info = os.fstat(source.fileno())
            if bool(info.st_mode & stat.S_IXUSR) != (mode == b"100755"):
                raise invalid(name)
            blob = hashlib.sha1(f"blob {info.st_size}\0".encode())
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                blob.update(chunk)
        if blob.hexdigest().encode() != oid:
            raise invalid(name)


def verify_cache(lock_bytes, cache=None, *, original=None):
    cache = CACHE if cache is None else cache
    original = cache if original is None else original
    if not (cache / "workspace-state.json").is_file():
        raise ValueError("missing SwiftPM workspace cache; warm with make resolve SCHEME=Distribution")
    try:
        state_path = cache / "workspace-state.json"
        document = json.loads(state_path.read_bytes())
        workspace = document["object"]
        checkouts = {dep["packageRef"]["identity"]: dep for dep in workspace["dependencies"]}
        artifacts = {artifact["packageRef"]["identity"]: artifact for artifact in workspace["artifacts"]}
        prebuilts = workspace["prebuilts"]
    except (ValueError, KeyError, TypeError) as error:
        raise ValueError("corrupt SwiftPM workspace cache; warm with make resolve SCHEME=Distribution") from error
    for pin in json.loads(lock_bytes)["pins"]:
        identity = pin["identity"]
        state = checkouts.get(identity)
        if not state:
            raise ValueError(f"missing pinned checkout: {identity}")
        name = state["subpath"]
        path = cache / "checkouts" / name
        if Path(name).name != name or not (path / ".git").exists():
            raise ValueError(f"missing pinned checkout: {identity}")
        verify_checkout(path, pin["state"]["revision"], identity)
    if artifacts.keys() != ARTIFACTS.keys() or prebuilts:
        raise ValueError("unexpected or missing SwiftPM binary inputs; review the staged input inventory")
    for identity, (asset, checksum, name) in ARTIFACTS.items():
        archive = local_path(ROOT / STAGED / asset)
        verified_asset(archive, checksum)
        artifact = artifacts[identity]
        prefix = f"{name}.xcframework"
        suffix = Path("artifacts") / identity / name
        parent = local_path(cache / suffix, cache)
        if (Path(artifact["path"]) != ROOT / original / suffix / prefix
                or artifact["source"]["checksum"] != checksum):
            raise ValueError(f"corrupt SwiftPM artifact record: {identity}")
        verify_extracted(archive, prefix, parent)
        artifact["path"] = str(ROOT / parent / prefix)
    if cache != original:
        state_path.write_text(json.dumps(document))
    verified_asset(local_path(ROOT / SPARKLE_TOOLS[0]), SPARKLE_TOOLS[1])
    verified_asset(local_path(ROOT / XCODEGEN[0]), XCODEGEN[1])
    verify_extracted(ROOT / XCODEGEN[0], "xcodegen", local_path(ROOT / ".tools"))


def stage_cache(destination):
    source = local_path(ROOT / CACHE)
    if not source.is_dir():
        raise ValueError("missing SwiftPM workspace cache; warm with make resolve SCHEME=Distribution")
    # Preserve the framework's relative links. Never dereference warmed cache links while copying.
    shutil.copytree(source, destination, symlinks=True)
    for link in destination.rglob("*"):
        if link.name == ".git" and link.is_file() and not link.is_symlink():
            prefix, _, target = link.read_text().strip().partition(": ")
            checked = (link.parent / target).resolve()
            if prefix != "gitdir" or not checked.is_relative_to(destination) or not checked.is_dir():
                raise ValueError("SwiftPM Git directory escapes the private cache")
        if link.is_symlink():
            target = Path(os.readlink(link))
            if (not link.is_relative_to(destination / "artifacts") or target.is_absolute()
                    or not link.resolve().is_relative_to(destination / "artifacts")):
                raise ValueError(f"symlinked release cache input: {link.relative_to(destination)}")
    # SwiftPM's shared Git clones reference their cache repository by absolute path.
    for alternates in destination.rglob("objects/info/alternates"):
        paths = []
        for line in alternates.read_text().splitlines():
            path = Path(line)
            if (path.parent.parent != source / "repositories" or path.name != "objects"
                    or path.resolve() != path or not (destination / path.relative_to(source)).is_dir()):
                raise ValueError("SwiftPM checkout alternates escape the warmed cache")
            paths.append(str(destination / path.relative_to(source)))
        alternates.unlink()
        alternates.write_text("\n".join(paths) + "\n")


def release_inputs():
    return ReleaseInputs(*(os.environ.get(key, "") for key in ("TAG", "BUILD", "COMMIT")))


def compiler_inputs(commit):
    head = output("/usr/bin/git", "rev-parse", "HEAD").decode().strip()
    if commit != head:
        raise ValueError("COMMIT must match the current HEAD")
    lock_bytes = output("/usr/bin/git", "show", f"{commit}:{LOCK.as_posix()}")
    check_lock(local_path(ROOT / LOCK), lock_bytes)
    # Scope the check to the Xcode inputs. The release scripts may be under test.
    inputs = ["project.yml", ".xcode-version", "App", "AppTests", "Services", "Packages", "Design"]
    if output("/usr/bin/git", "--no-optional-locks", "status", "--porcelain", "--untracked-files=all", "--", *inputs):
        raise ValueError("Xcode inputs differ from the requested commit")
    # Check the bytes used by this process, even when the index hides working tree changes.
    for name in ("Scripts/prepare-mlx-build.py", "Scripts/mlx_backport.py",
                 "Scripts/patches/mlx-0.31.4/provenance.json", "Scripts/patches/mlx-0.31.4/paired.patch"):
        if local_path(ROOT / name).read_bytes() != output("/usr/bin/git", "show", f"{commit}:{name}"):
            raise ValueError(f"MLX build input differs from the requested commit: {name}")
    return lock_bytes


def toolchain():
    version, build = output("/usr/bin/xcodebuild", "-version").decode().splitlines()
    if version != f"Xcode {Path('.xcode-version').read_text().strip()}":
        raise ValueError("installed Xcode does not match .xcode-version")
    metal = output("/usr/bin/xcodebuild", "-showComponent", "MetalToolchain").decode().splitlines()
    if "Status: installed" not in metal:
        raise ValueError("missing installed Metal Toolchain")
    metal_build = next(line for line in metal if line.startswith("Build Version:"))
    return {"xcode": f"{version} ({build})", "metal": metal_build.removeprefix("Build Version: ")}


def xcode_command(project, derived, cache):
    # macOS cannot nest the manifest and macro sandboxes inside the outer network-denying sandbox.
    return ["/usr/bin/xcodebuild", "-IDEPackageSupportDisableManifestSandbox=YES",
            "-project", str(project), "-scheme", "Distribution", "-configuration", "Distribution",
            "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", str(derived),
            "-clonedSourcePackagesDirPath", str(cache), "-onlyUsePackageVersionsFromResolvedFile",
            "-disableAutomaticPackageResolution", "-skipPackageUpdates", "-packageAuthorizationProvider", "netrc",
            "ARCHS=arm64", "CODE_SIGNING_ALLOWED=NO", "COMPILER_INDEX_STORE_ENABLE=NO",
            "OTHER_SWIFT_FLAGS=$(inherited) -DHALO_DISTRIBUTION -disable-sandbox"]


def stage_source(commit, destination):
    destination.mkdir()
    # Materialize the pinned Git tree, not links to the working checkout.
    with tempfile.TemporaryFile() as stream:
        subprocess.run(["/usr/bin/git", "archive", commit], cwd=ROOT, stdout=stream, check=True)
        stream.seek(0)
        subprocess.run(["/usr/bin/tar", "-xf", "-", "-C", destination], stdin=stream, check=True)
    path = destination / "App/Info.plist"
    info = plistlib.loads(path.read_bytes())
    path.write_bytes(plistlib.dumps({**info, **OFFLINE_UPDATER}))


def build_fixture(action, inputs, lock_bytes, receipt, stage, cache, *, version_settings):
    source = stage / "source"
    stage_source(inputs.commit, source)
    subprocess.run([str(ROOT / ".tools/xcodegen/bin/xcodegen"), "generate", "--no-env",
                    "--spec", "project.yml"], cwd=source, check=True)
    project = source / "Halo.xcodeproj"
    pbxproj = project / "project.pbxproj"
    pbxproj.write_text(pbxproj.read_text().replace("lastKnownFileType = wrapper.icon;",
                                                   "lastKnownFileType = folder.iconcomposer.icon;"))
    staged_lock = source / LOCK
    check_lock(staged_lock, lock_bytes)
    command = [*xcode_command(project, stage / "DerivedData", cache),
               *(f"{key}={value}" for key, value in version_settings.items())]
    try:
        settings = json.loads(output(*command, "-showBuildSettings", "-json", cwd=source))
        if [item.get("target") for item in settings] != ["HaloDistribution"]:
            raise ValueError("could not read Distribution app settings")
        settings = settings[0]["buildSettings"]
        check_build(inputs, "HaloDistribution", settings.get("MARKETING_VERSION"),
                    settings.get("CURRENT_PROJECT_VERSION"))
        if action == "release-offline":
            archive = stage / "OfflineFixture.xcarchive"
            from mlx_backport import apply_backport, backport_inputs, build_receipt, check_sources

            pins, manifest, patch = backport_inputs(lock_bytes)
            if cache != stage / "SourcePackages" or cache.resolve() != cache:
                raise ValueError("MLX overlay requires the private staged cache")
            if check_sources(cache, pins, manifest, must_be_patched=False):
                raise ValueError("offline package cache must be pristine before preparation")
            apply_backport(cache, pins, manifest, patch)
            subprocess.run([*command, "-jobs", "2", "archive", "-archivePath", archive], cwd=source, check=True)
            receipt["mlx"] = build_receipt(stage / "DerivedData", "Distribution", cache, pins, manifest,
                                           lock_bytes, receipt["xcode"], "release-lane-archive")
            app = archive / "Products/Applications/Halo.app"
            metadata, nested, images = inspect_lane(app)
            problems = lane_problems("Distribution", metadata, nested, images, updater_profile="offline")
            if problems:
                raise ValueError("offline fixture layout: " + "; ".join(problems))
            check_bundle_builds(inputs, metadata)
            signature = subprocess.run(["/usr/bin/codesign", "-dv", app], capture_output=True, text=True)
            if "TeamIdentifier=not set" not in signature.stderr or "Signature=adhoc" not in signature.stderr:
                raise ValueError("offline fixture must carry only the arm64 linker's ad hoc signature")
            if subprocess.run(["/usr/bin/codesign", "--verify", "--strict", app], capture_output=True).returncode == 0:
                raise ValueError("offline fixture unexpectedly passed signed bundle verification")
            (archive / "NON-PROMOTABLE.json").write_text(json.dumps(receipt, indent=2) + "\n")
    finally:
        check_lock(staged_lock, lock_bytes)
        check_lock(LOCK, lock_bytes)
    if compiler_inputs(inputs.commit) != lock_bytes:
        raise ValueError("release inputs changed during the build")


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
    sandboxed(action)


def build_offline(action, stage):
    os.chdir(ROOT)
    inputs = release_inputs()
    version_settings = {}
    if plan_path := os.environ.get("RELEASE_PLAN"):
        plan = json.loads(Path(plan_path).read_bytes())
        expected = fixture_plan(inputs)
        if plan != expected or plan["promotable"] is not False:
            raise ValueError("fixture plan does not match requested release inputs")
        # Only the two known settings derived from validated inputs reach xcodebuild.
        version_settings = expected["bundle_settings"]
    lock = compiler_inputs(inputs.commit)
    cache = stage / "SourcePackages"
    stage_cache(cache)
    verify_cache(lock, cache, original=CACHE)
    source = SourceReceipt(inputs, hashlib.sha256(lock).hexdigest(), **toolchain())
    receipt = {"mode": "offline-fixture", "promotable": False, "tag": inputs.tag,
               "build": inputs.build, "commit": inputs.commit, "lockSHA256": source.lock_sha256,
               "updater": "non-production-fixture", "xcode": source.xcode, "metal": source.metal}
    build_fixture(action, inputs, lock, receipt, stage, cache, version_settings=version_settings)
    print(json.dumps(receipt, sort_keys=True))
    print(f"ok {action}: non-promotable, pinned inputs; lock unchanged")


def run(action, stage=None):
    try:
        if stage is None:
            main(action)
        else:
            build_offline(action, stage)
    except (ValueError, OSError, KeyError, StopIteration, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        sys.exit(f"error: {error}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: release_preflight.py release-preflight|release-offline")
    run(sys.argv[1])
