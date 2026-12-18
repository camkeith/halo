"""Verify the pinned MLX backport and the compiler inputs consumed by Halo."""
import hashlib
import json
from pathlib import Path
import re
import shlex
import subprocess


LOCKFILE = Path("Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
PATCH_DIR = Path(__file__).resolve().parent / "patches/mlx-0.31.4"
CORE = Path("Source/Cmlx/mlx")
FROZEN = ["-onlyUsePackageVersionsFromResolvedFile", "-disableAutomaticPackageResolution", "-skipPackageUpdates"]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def git(repo, *args):
    return subprocess.check_output(["git", "--no-replace-objects", "--no-optional-locks", "-C", str(repo), *args]).decode()


def atomic_write(path, text):
    temporary = path.with_suffix(".tmp")
    temporary.write_text(text)
    temporary.replace(path)


def statuses(repo):
    return set(git(repo, "status", "--porcelain=v1", "-z", "--untracked-files=all",
                   "--ignore-submodules=none").rstrip("\0").split("\0")) - {""}


def checkout_inventory(packages):
    directory = packages / "checkouts"
    require(directory.resolve() == directory, "unexpected linked checkouts directory")
    if not directory.exists():
        return {}
    checkouts = {p.name.lower(): p for p in directory.iterdir() if p.is_dir()}
    for checkout in checkouts.values():
        require(checkout.resolve() == checkout, f"unexpected linked checkout: {checkout}")
    return checkouts


def check_sources(packages, pins, manifest, *, must_be_patched):
    checkouts = checkout_inventory(packages)
    require(checkouts.keys() == pins.keys(), "resolved checkouts differ from Package.resolved")
    wrapper = checkouts["mlx-swift"]
    core = wrapper / CORE
    require(core.resolve() == core, "unexpected linked MLX core")
    require(git(wrapper, "rev-parse", "HEAD:" + str(CORE)).strip() == manifest["core"]
            and git(core, "rev-parse", "HEAD").strip() == manifest["core"], "unexpected MLX core")
    for name in manifest["before"]:
        require((core / name).resolve() == core / name, f"unexpected linked MLX source: {name}")
    hashes = {name: digest((core / name).read_bytes()) for name in manifest["before"]}
    patched = hashes == manifest["after"]
    require(patched or (not must_be_patched and hashes == manifest["before"]),
            "partial or unexpected MLX source overlay")
    expected_changes = {" M " + name for name in hashes} if patched else set()
    require(statuses(core) == expected_changes, "unexpected MLX core working-tree or index changes")
    for identity, repo in checkouts.items():
        require(git(repo, "rev-parse", "HEAD").strip() == pins[identity], "unexpected pin: " + identity)
        expected = {" M " + str(CORE)} if patched and repo == wrapper else set()
        require(statuses(repo) == expected, "unexpected checkout changes: " + identity)
    return patched


def compiler_evidence(derived, configuration, core, manifest, action, toolchain):
    variant = "Objects-normal-tsan" if action == "test-tsan" else "Objects-normal"
    intermediates = derived / "Build/Intermediates.noindex"
    archives = {"release-lane-archive": "Distribution", "store-archive": "HaloAppStore"}
    if action in archives:
        intermediates = intermediates / "ArchiveIntermediates" / archives[action] / "IntermediateBuildFilesPath"
    # Xcode 27 names SwiftPM Clang target build directories with a -t suffix.
    target = "Cmlx-t.build" if re.match(r"^Xcode 27(?:[.\s]|$)", toolchain) else "Cmlx.build"
    objects = (intermediates / "mlx-swift.build" / configuration
               / target / variant / "arm64")
    records = {}
    seen = set()
    for stem in ("allocator", "scheduler"):
        dependencies = objects / (stem + ".d")
        obj = objects / (stem + ".o")
        require(all(p.is_file() and p.resolve() == p for p in (dependencies, obj)), f"missing Cmlx compiler evidence for {stem}")
        raw = dependencies.read_bytes()
        paths = shlex.split(raw.decode().replace("\\\n", " "))
        for path in paths:
            for name in manifest["after"]:
                if path.endswith("/" + name):
                    require(Path(path).resolve() == (core / name).resolve(),
                            f"compiled {name} from an unexpected checkout: {path}")
                    seen.add(name)
        records[stem] = {"directory": str(objects.relative_to(derived)), "dependencies": digest(raw), "object": digest(obj.read_bytes())}
    require(seen == manifest["after"].keys(), "compiler did not record every patched MLX source")
    return records


def check_committed_inputs(root, commit):
    for name in ("Scripts/prepare-mlx-build.py", "Scripts/mlx_backport.py",
                 "Scripts/patches/mlx-0.31.4/provenance.json", "Scripts/patches/mlx-0.31.4/paired.patch"):
        path = root / name
        expected = subprocess.check_output(["/usr/bin/git", "--no-replace-objects", "show", f"{commit}:{name}"], cwd=root)
        require(path.resolve() == path and path.read_bytes() == expected,
                f"MLX build input differs from the requested commit: {name}")


def backport_inputs(lock_bytes):
    pins = {p["identity"]: p["state"]["revision"] for p in json.loads(lock_bytes)["pins"]}
    manifest = json.loads((PATCH_DIR / "provenance.json").read_text())
    patch = PATCH_DIR / "paired.patch"
    require(digest(patch.read_bytes()) == manifest["patch"], "incorrect MLX backport patch digest")
    require(all(pins.get(name) == rev for name, rev in manifest["pins"].items()), "unexpected MLX pins")
    return pins, manifest, patch


def apply_backport(packages, pins, manifest, patch):
    subprocess.run(["git", "-C", packages / "checkouts/mlx-swift" / CORE,
                    "apply", "--whitespace=error", patch], check=True)
    check_sources(packages, pins, manifest, must_be_patched=True)


def build_receipt(derived, configuration, packages, pins, manifest, lock_bytes, toolchain, action):
    check_sources(packages, pins, manifest, must_be_patched=True)
    core = packages / "checkouts/mlx-swift" / CORE
    evidence = compiler_evidence(derived, configuration, core, manifest, action, toolchain)
    return {"action": action, "configuration": configuration, "toolchain": toolchain, "lockSHA256": digest(lock_bytes),
            "pins": manifest["pins"], "core": manifest["core"], "patch": manifest["patch"],
            "source": str(packages), "patchedSHA256": manifest["after"], "compiler": evidence}
