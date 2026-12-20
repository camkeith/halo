"""Verify the pinned MLX sources and the compiler inputs consumed by Halo."""
import hashlib
import json
from pathlib import Path
import re
import shlex
import subprocess


LOCKFILE = Path("Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
MANIFEST = Path(__file__).resolve().parent / "mlx-sources.json"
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


def check_sources(packages, pins, manifest):
    checkouts = checkout_inventory(packages)
    require(checkouts.keys() == pins.keys(), "resolved checkouts differ from Package.resolved")
    wrapper = checkouts["mlx-swift"]
    core = wrapper / CORE
    require(core.resolve() == core, "unexpected linked MLX core")
    require(git(wrapper, "rev-parse", "HEAD:" + str(CORE)).strip() == manifest["core"]
            and git(core, "rev-parse", "HEAD").strip() == manifest["core"], "unexpected MLX core")
    for name, expected in manifest["files"].items():
        require((core / name).resolve() == core / name, f"unexpected linked MLX source: {name}")
        require(digest((core / name).read_bytes()) == expected, f"unexpected MLX source: {name}")
    require(not statuses(core), "unexpected MLX core working-tree or index changes")
    for identity, repo in checkouts.items():
        require(git(repo, "rev-parse", "HEAD").strip() == pins[identity], "unexpected pin: " + identity)
        require(not statuses(repo), "unexpected checkout changes: " + identity)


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
        # Xcode adds a hash to the object name when a target has several sources with the same base name.
        names = sorted(p.stem for p in objects.glob(stem + "*.o") if re.fullmatch(stem + "(-[0-9a-f]{32})?", p.stem))
        for name in names:
            dependencies = objects / (name + ".d")
            obj = objects / (name + ".o")
            require(all(p.is_file() and p.resolve() == p for p in (dependencies, obj)),
                    f"missing Cmlx compiler evidence for {name}")
            raw = dependencies.read_bytes()
            compiled = [(path, file) for path in shlex.split(raw.decode().replace("\\\n", " "))
                        for file in manifest["files"] if path.endswith("/" + file)]
            if not compiled:
                continue
            for path, file in compiled:
                require(Path(path).resolve() == (core / file).resolve(),
                        f"compiled {file} from an unexpected checkout: {path}")
                seen.add(file)
            require(stem not in records, f"ambiguous Cmlx compiler evidence for {stem}")
            records[stem] = {"directory": str(objects.relative_to(derived)), "dependencies": digest(raw),
                             "object": digest(obj.read_bytes())}
        require(stem in records, f"missing Cmlx compiler evidence for {stem}")
    require(seen == manifest["files"].keys(), "compiler did not record every checked MLX source")
    return records


def check_committed_inputs(root, commit):
    for name in ("Scripts/prepare-mlx-build.py", "Scripts/mlx_sources.py", "Scripts/mlx-sources.json"):
        path = root / name
        expected = subprocess.check_output(["/usr/bin/git", "--no-replace-objects", "show", f"{commit}:{name}"], cwd=root)
        require(path.resolve() == path and path.read_bytes() == expected,
                f"MLX build input differs from the requested commit: {name}")


def source_inputs(lock_bytes):
    pins = {p["identity"]: p["state"]["revision"] for p in json.loads(lock_bytes)["pins"]}
    manifest = json.loads(MANIFEST.read_text())
    require(all(pins.get(name) == rev for name, rev in manifest["pins"].items()), "unexpected MLX pins")
    return pins, manifest


def build_receipt(derived, configuration, packages, pins, manifest, lock_bytes, toolchain, action):
    check_sources(packages, pins, manifest)
    core = packages / "checkouts/mlx-swift" / CORE
    evidence = compiler_evidence(derived, configuration, core, manifest, action, toolchain)
    return {"action": action, "configuration": configuration, "toolchain": toolchain, "lockSHA256": digest(lock_bytes),
            "pins": manifest["pins"], "core": manifest["core"],
            "source": str(packages), "sourceSHA256": manifest["files"], "compiler": evidence}
