"""The third-party notices, and a credential-free rehearsal of an unsigned DMG.

`notices` writes the copy that every build bundles and About opens; `notices-lint` and `notices-check` keep it current.
`release-notices` writes either lane's text for an image or for counsel (OD4). The unsigned image is never promotable: it
only proves the drag-install layout and mounted readback. Nothing here signs, notarizes or publishes.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
RESOLVED = ROOT / "Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
DITTO = "/usr/bin/ditto"
GIT = "/usr/bin/git"
HDIUTIL = "/usr/bin/hdiutil"
NOTICES = "ThirdPartyNotices.txt"
# The Release lane's notices as every build bundles them. A Distribution app adds Sparkle's own file beside it.
BUNDLED_NOTICES = ROOT / "App/Resources/Legal" / NOTICES
IMAGE = "Halo-unsigned.dmg"
LICENSE_NAMES = ("LICENSE", "LICENSE.txt", "LICENSE.md", "COPYING", "LICENCE")
# Macro and build tooling that never ships in a bundle (D8: build-only tools are tracked separately).
BUILD_ONLY = {"swift-syntax"}
# Pins only the Distribution app links (project.yml); the Release app never contains them.
DISTRIBUTION_ONLY = {"sparkle"}
INTRODUCTIONS = {
    "Distribution": "Draft derived from Package.resolved and the bundled sources. Counsel approves the final text (OD4).",
    "Release": "Halo includes the software below. Each component keeps its own license.",
}
# Pinned copies that ship instead of a checkout file: Sparkle is a binary artifact (task 5.1).
PINNED_LICENSES = {"sparkle": "docs/third-party/Sparkle-LICENSE.txt"}
# Notices that a license alone does not carry: Apache-2.0 NOTICE files, acknowledgements, and code nested in a pin.
NOTICE_PATTERNS = ("NOTICE*", "ACKNOWLEDGMENTS*", "ThirdPartyLicenses/*")
NESTED_LICENSES = {"mlx-swift": tuple(f"Source/Cmlx/{name}" for name in (
    "metal-cpp/LICENSE.txt", "fmt/LICENSE", "json/LICENSE.MIT", "mlx/LICENSE", "mlx-c/LICENSE"))}
VENDORED = (
    ("GRDB (Halo fork)", "Packages/HaloData/Vendor/GRDB/LICENSE"),
    ("SQLCipher", "Packages/HaloData/Vendor/SQLCipher/LICENSE.txt"),
    ("llama.cpp and ggml", "Packages/HaloML/Vendor/LlamaCPU/LICENSE"),
    ("Archivo", "Packages/HaloUI/Sources/HaloUI/Resources/Fonts/OFL-Archivo.txt"),
    ("Martian Mono", "Packages/HaloUI/Sources/HaloUI/Resources/Fonts/OFL-MartianMono.txt"),
)


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def license_file(checkout):
    for name in LICENSE_NAMES:
        path = checkout / name
        if path.is_file() and not path.is_symlink() and path.stat().st_size > 0:
            return path
    return None


def extra_notices(checkout, identity):
    """The checkout's notice files beside its license; a nested license that moved fails closed."""
    found = [path for pattern in NOTICE_PATTERNS for path in sorted(checkout.glob(pattern)) if path.is_file()]
    nested = [checkout / relative for relative in NESTED_LICENSES.get(identity, ())]
    return found + nested if all(path.is_file() for path in nested) else None


def checkout_for(checkouts, location):
    name = location.rstrip("/").rsplit("/", 1)[-1]
    name = name[:-4] if name.endswith(".git") else name
    path = checkouts / name
    return path if path.is_dir() else None


def read_pins(resolved):
    return sorted(json.loads(resolved.read_bytes())["pins"], key=lambda pin: pin["identity"])


def shipping_pins(resolved, lane):
    if lane not in INTRODUCTIONS:
        raise ValueError("NOTICES_LANE must be Distribution or Release")
    skipped = BUILD_ONLY | (DISTRIBUTION_ONLY if lane == "Release" else set())
    return [pin for pin in read_pins(resolved) if pin["identity"] not in skipped]


def pin_heading(pin):
    state = pin["state"]
    version = f" {state['version']}" if "version" in state else ""  # a revision pin has no version
    return f"{pin['identity']}{version} ({state['revision']}) {pin['location']}"


def at_revision(checkout, pin):
    """Whether the checkout's HEAD is the locked revision. A folder that is not its own repository never matches."""
    head = subprocess.run([GIT, "--no-replace-objects", "-C", checkout, "rev-parse", "--show-prefix", "HEAD"],
                          capture_output=True, text=True)
    return head.returncode == 0 and head.stdout == f"\n{pin['state']['revision']}\n"


def notices(resolved, checkouts, root=ROOT, lane="Distribution"):
    """Return the notices text. Every shipping pin needs a license at its locked revision; a missing one fails closed."""
    sections, missing, stale = [], [], []
    for pin in shipping_pins(resolved, lane):
        identity = pin["identity"]
        extras = []
        if identity in PINNED_LICENSES:
            source = root / PINNED_LICENSES[identity]
        else:
            checkout = checkout_for(checkouts, pin["location"])
            if checkout and not at_revision(checkout, pin):
                stale.append(identity)
                continue
            source = license_file(checkout) if checkout else None
            extras = extra_notices(checkout, identity) if checkout else None
        if source is None or not source.is_file() or extras is None:
            missing.append(identity)
            continue
        texts = [source.read_text(encoding="utf-8")]
        texts += [f"--- {path.relative_to(checkout)} ---\n\n{path.read_text(encoding='utf-8')}" for path in extras]
        sections.append((pin_heading(pin), "\n\n".join(text.rstrip() for text in texts)))
    for name, relative in VENDORED:
        source = root / relative
        if not source.is_file():
            missing.append(name)
            continue
        sections.append((f"{name} ({relative})", source.read_text(encoding="utf-8")))
    if stale:
        raise ValueError("checkout is not at the locked revision: " + ", ".join(stale))
    if missing:
        raise ValueError("missing license for: " + ", ".join(missing))
    rule = "=" * 78
    parts = ["Third-party notices for Halo", "", INTRODUCTIONS[lane], ""]
    for heading, text in sections:
        parts += [rule, heading, rule, "", text.rstrip(), ""]
    return "\n".join(parts) + "\n"


def notices_lint(resolved, bundled, root=ROOT):
    """Problems found without package checkouts: a pin or a vendored license that the bundled notices do not carry."""
    text = bundled.read_text(encoding="utf-8")
    rule = "=" * 78
    found = text.split(f"\n{rule}\n")[1::2]
    expected = [pin_heading(pin) for pin in shipping_pins(resolved, "Release")]
    expected += [f"{name} ({relative})" for name, relative in VENDORED]
    problems = [f"missing: {heading}" for heading in expected if heading not in found]
    problems += [f"not shipped: {heading}" for heading in found if heading not in expected]
    problems += [f"differs: {relative}" for _, relative in VENDORED
                 if (root / relative).read_text(encoding="utf-8").rstrip() not in text]
    return problems


def default_checkouts(resolved=RESOLVED, root=ROOT):
    """The package checkouts for the current lock. `build/.halo-mlx` keeps one folder per earlier lock as well."""
    candidates = sorted(root.glob("build/.halo-mlx/*/SourcePackages/checkouts")) + [
        root / "build/DerivedData/SourcePackages/checkouts"]
    pins = read_pins(resolved)
    for candidate in candidates:
        checkouts = [(checkout_for(candidate, pin["location"]), pin) for pin in pins]
        if all(checkout and at_revision(checkout, pin) for checkout, pin in checkouts):
            return candidate
    raise ValueError("no package checkouts at the locked revisions; run make build first")


def write_new(path, data):
    with open(path, "xb") as stream:
        stream.write(data)


def run(*args):
    subprocess.run([str(arg) for arg in args], check=True, stdout=subprocess.DEVNULL)


def unsigned_dmg(app, notices_file, out):
    """Stage Halo.app, the notices and an /Applications link into a UDZO image, then read it back mounted."""
    if app.is_symlink() or not app.is_dir() or app.name != "Halo.app":
        raise ValueError("RELEASE_APP must be a Halo.app directory")
    if not (app / "Contents/Info.plist").is_file():
        raise ValueError("RELEASE_APP has no Info.plist")
    if notices_file.is_symlink() or not notices_file.is_file() or notices_file.stat().st_size == 0:
        raise ValueError(f"RELEASE_NOTICES must be a nonempty {NOTICES}")
    out.mkdir(mode=0o700)
    image = out / IMAGE
    with tempfile.TemporaryDirectory() as temporary:
        work = Path(temporary)
        stage = work / "stage"
        stage.mkdir()
        run(DITTO, app, stage / "Halo.app")
        shutil.copyfile(notices_file, stage / NOTICES)
        (stage / "Applications").symlink_to("/Applications")
        run(HDIUTIL, "create", "-quiet", "-format", "UDZO", "-volname", "Drag Halo to Applications", "-srcfolder", stage, image)
        mount = work / "mount"
        mount.mkdir()
        run(HDIUTIL, "attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount, image)
        try:
            names = {entry.name for entry in mount.iterdir() if not entry.name.startswith(".")}
            if names != {"Halo.app", NOTICES, "Applications"}:
                raise ValueError(f"unexpected image layout: {sorted(names)}")
            link = mount / "Applications"
            if not link.is_symlink() or os.readlink(link) != "/Applications":
                raise ValueError("Applications is not a link to /Applications")
            if (mount / NOTICES).read_bytes() != notices_file.read_bytes():
                raise ValueError("mounted notices differ from the staged notices")
            with (mount / "Halo.app/Contents/Info.plist").open("rb") as stream:
                identifier = plistlib.load(stream).get("CFBundleIdentifier")
            with (app / "Contents/Info.plist").open("rb") as stream:
                if plistlib.load(stream).get("CFBundleIdentifier") != identifier:
                    raise ValueError("mounted app differs from the staged app")
        finally:
            run(HDIUTIL, "detach", "-quiet", mount)
    receipt = {"promotable": False, "signed": False, "notarized": False, "image": IMAGE,
               "dmg_sha256": sha256(image), "dmg_bytes": image.stat().st_size,
               "notices_sha256": sha256(notices_file), "bundle_identifier": identifier}
    write_new(out / "rehearsal.json", (json.dumps(receipt, indent=2, sort_keys=True) + "\n").encode())
    return receipt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=("notices", "notices-lint", "notices-check", "release-notices",
                                          "release-dmg-rehearsal"))
    args = parser.parse_args()
    try:
        if args.stage == "notices-lint":
            problems = notices_lint(RESOLVED, BUNDLED_NOTICES)
            if problems:
                raise ValueError("\n  ".join([f"{BUNDLED_NOTICES.relative_to(ROOT)} is stale; run make build, then make "
                                              "notices", *problems]))
            print("ok notices-lint: the bundled notices name every shipping pin and vendored license")
            return
        if args.stage != "release-dmg-rehearsal":
            checkouts = Path(os.environ["SOURCE_PACKAGES"]) if os.environ.get("SOURCE_PACKAGES") else default_checkouts()
        if args.stage == "notices":
            BUNDLED_NOTICES.write_text(notices(RESOLVED, checkouts, lane="Release"), encoding="utf-8")
            print(f"ok notices: wrote {BUNDLED_NOTICES.relative_to(ROOT)}")
        elif args.stage == "notices-check":
            if BUNDLED_NOTICES.read_text(encoding="utf-8") != notices(RESOLVED, checkouts, lane="Release"):
                raise ValueError(f"{BUNDLED_NOTICES.relative_to(ROOT)} differs from the locked sources; run make notices")
            print("ok notices-check: the bundled notices match the locked sources")
        elif args.stage == "release-notices":
            out = Path(os.environ.get("NOTICES_OUT") or ROOT / "build/release-notices" / NOTICES)
            lane = os.environ.get("NOTICES_LANE") or "Distribution"
            text = notices(RESOLVED, checkouts, lane=lane)
            out.parent.mkdir(parents=True, exist_ok=True)
            out.write_text(text, encoding="utf-8")
            print(f"ok release-notices: {lane} notices written to {out}; counsel approves the final text")
        else:
            app, notices_file, out = (os.environ.get(key) for key in ("RELEASE_APP", "RELEASE_NOTICES", "REHEARSAL_DIR"))
            if not app or not notices_file or not out:
                raise ValueError("RELEASE_APP, RELEASE_NOTICES and REHEARSAL_DIR are required")
            print(json.dumps(unsigned_dmg(Path(app), Path(notices_file), Path(out)), sort_keys=True))
            print("ok release-dmg-rehearsal: unsigned and not promotable; no signing, notarization or publication")
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{args.stage}: {error}\n")


if __name__ == "__main__":
    main()
