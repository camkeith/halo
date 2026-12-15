"""Read-only Distribution export identity checks. Not a release authorization."""

import argparse
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys

# Isolated Python does not put the script directory on sys.path.
if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_lanes import HALO_BUNDLES, SPARKLE, SPARKLE_IMAGES, SPARKLE_VERSION, inspect_lane, lane_problems


IDENTIFIER = "io.github.camkeith.halo"
SPARKLE_CODE = {
    SPARKLE: "org.sparkle-project.Sparkle",
    f"{SPARKLE_VERSION}/Autoupdate": None,  # Standalone executable, no bundle ID.
    f"{SPARKLE_VERSION}/Updater.app": "org.sparkle-project.Sparkle.Updater",
    f"{SPARKLE_VERSION}/XPCServices/Installer.xpc": "org.sparkle-project.InstallerLauncher",
    f"{SPARKLE_VERSION}/XPCServices/Downloader.xpc": "org.sparkle-project.DownloaderService",
}
FORBIDDEN = {
    "get-task-allow", "com.apple.security.get-task-allow",
    "com.apple.security.cs.allow-jit", "com.apple.security.cs.allow-unsigned-executable-memory",
    "com.apple.security.cs.disable-library-validation", "com.apple.security.cs.disable-executable-page-protection",
    "com.apple.security.cs.allow-dyld-environment-variables", "com.apple.security.automation.apple-events",
}
AUDIO_INPUT = "com.apple.security.device.audio-input"
PAYLOAD_MANIFEST = Path(__file__).with_name("release_export_payload.txt")
ROOT = Path(__file__).resolve().parents[1]
THIRD_PARTY_NOTICES = "Contents/Resources/ThirdPartyNotices.txt"
BUNDLED_NOTICES = {
    "Contents/Resources/Sparkle-LICENSE.txt": "docs/third-party/Sparkle-LICENSE.txt",
    THIRD_PARTY_NOTICES: "App/Resources/Legal/ThirdPartyNotices.txt",
    **{f"Contents/Resources/HaloUI_HaloUI.bundle/Contents/Resources/Fonts/{name}":
       f"Packages/HaloUI/Sources/HaloUI/Resources/Fonts/{name}"
       for name in ("OFL-Archivo.txt", "OFL-MartianMono.txt")},
    f"{HALO_BUNDLES['HaloSpeech'][0]}/Contents/Resources/LICENSE": "Packages/HaloML/Vendor/LlamaCPU/LICENSE",
}
SPARKLE_ALIASES = {
    f"{SPARKLE}/Versions/Current": "B",
    **{f"{SPARKLE}/{name}": f"Versions/Current/{name}"
       for name in ("Autoupdate", "Resources", "Sparkle", "Updater.app", "XPCServices")},
}


def check_payload(app):
    """Require the reviewed build payload before running any tool on the bundle."""
    if not stat.S_ISDIR(app.lstat().st_mode):
        raise ValueError("expected a real Halo.app directory")
    entries = {line for line in PAYLOAD_MANIFEST.read_text().splitlines() if line and not line.startswith("#")}
    missing = {line for line in entries if not line.startswith("? ")}
    allowed_files = {line.removeprefix("? ") for line in entries}
    allowed_dirs = {parent.as_posix() for path in allowed_files for parent in Path(path).parents}
    aliases = []

    def walk(directory):
        for entry in sorted(directory.iterdir()):
            relative = entry.relative_to(app).as_posix()
            mode = entry.lstat().st_mode
            if stat.S_ISLNK(mode):
                if os.readlink(entry) != SPARKLE_ALIASES.get(relative):
                    raise ValueError(f"Distribution layout: unexpected symlink: {relative}")
                aliases.append(entry)
            elif stat.S_ISDIR(mode) and relative in allowed_dirs:
                walk(entry)
            elif not (stat.S_ISREG(mode) and relative in allowed_files):
                raise ValueError(f"Distribution layout: unexpected payload: {relative}")
            else:
                missing.discard(relative)

    walk(app)
    if missing:
        raise ValueError("Distribution layout: missing payload: " + ", ".join(sorted(missing)))
    # The exact relative targets above can only lead to known paths in the
    # inspected tree. Confirm they exist after checking every on-disk link.
    for entry in aliases:
        if not entry.exists():
            raise ValueError(f"Distribution layout: dangling symlink: {entry.relative_to(app)}")


def tool_output(tool, *args):
    # Entitlements are XML on stdout. Only signature display uses stderr.
    result = subprocess.run([tool, *args], check=True, capture_output=True, text=True)
    return result.stderr if tool == "/usr/bin/codesign" and "--display" in args and "--entitlements" not in args else result.stdout


def developer_id_requirement(team, identifier):
    exact_id = f'identifier "{identifier}" and ' if identifier else ""
    return (f"{exact_id}anchor apple generic and "
            "certificate 1[field.1.2.840.113635.100.6.2.6] exists and "
            "certificate leaf[field.1.2.840.113635.100.6.1.13] exists and "
            f'certificate leaf[subject.OU] = "{team}"')


def requirement_argument(team, identifier):
    """codesign reads `-R` as a file path unless the requirement text starts with `=`."""
    return "=" + developer_id_requirement(team, identifier)


def check_signature(tool, path, name, architectures, team, identifier, *, is_app, is_sparkle):
    codesign = "/usr/bin/codesign"
    try:
        tool(codesign, "--verify", "--strict", "--all-architectures", "-R",
             requirement_argument(team, identifier), path)
    except subprocess.CalledProcessError as error:
        raise ValueError(f"{name}: Developer ID signature or requirement check failed") from error
    for arch in architectures:
        display = tool(codesign, "--display", "--verbose=4", "--arch", arch, path)
        if f"TeamIdentifier={team}" not in display.splitlines() or "Signature=adhoc" in display.splitlines():
            raise ValueError(f"{name} ({arch}): expected Developer ID signature from the configured team")
        if not re.search(r"^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*\bruntime\b", display, re.MULTILINE):
            raise ValueError(f"{name} ({arch}): missing Hardened Runtime")
        if not re.search(r"^Timestamp=\S", display, re.MULTILINE):
            raise ValueError(f"{name} ({arch}): missing secure timestamp")
        xml = tool(codesign, "--display", "--xml", "--arch", arch, "--entitlements", "-", path)
        entitlements = plistlib.loads(xml.encode()) if xml.strip() else {}
        if not isinstance(entitlements, dict):
            raise ValueError(f"{name} ({arch}): invalid entitlements")
        denied = FORBIDDEN & entitlements.keys()
        if not is_app:
            denied |= {"keychain-access-groups"} & entitlements.keys()
        if is_sparkle:
            denied |= {"com.apple.security.application-groups"} & entitlements.keys()
        if denied:
            raise ValueError(f"{name} ({arch}): forbidden entitlement: {', '.join(sorted(denied))}")
        if is_app and entitlements.get(AUDIO_INPUT) is not True:
            raise ValueError(f"{name} ({arch}): missing audio-input entitlement")


def check_team(team):
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise ValueError("TEAM_ID must be exactly ten uppercase ASCII letters or digits")


def check_halo_signatures(app, team, tool):
    for name, (location, suffix) in HALO_BUNDLES.items():
        check_signature(tool, app / location, name, ("arm64",), team, IDENTIFIER + suffix,
                        is_app=not location, is_sparkle=False)


def check_local_release(app, team, notices, *, inspect=inspect_lane, tool=tool_output):
    """Check a Developer ID signed ad hoc Release build (`make release-local`, design D10): no Sparkle, no feed, and
    the same third-party notices inside the app as the image carries beside it."""
    check_team(team)
    bundled = app / THIRD_PARTY_NOTICES
    if bundled.is_symlink() or not bundled.is_file() or bundled.read_bytes() != notices.read_bytes():
        raise ValueError("Release layout: the app's third-party notices are missing or differ from the image's")
    layout = inspect(app)
    problems = lane_problems("Release", *layout)
    if problems:
        raise ValueError("Release layout: " + "; ".join(problems))
    unexpected = layout[2].keys() - HALO_BUNDLES.keys()
    if unexpected:
        raise ValueError("Release layout: unexpected code images: " + ", ".join(sorted(unexpected)))
    check_halo_signatures(app, team, tool)


def check_export(app, team, *, feed_url, public_key, inspect=inspect_lane, tool=tool_output):
    """Check known layout and signing invariants, not the pending OD6 profile matrix."""
    check_team(team)
    check_payload(app)
    for bundled, source in BUNDLED_NOTICES.items():
        expected = (ROOT / source).read_bytes()
        # Compare at most one byte beyond the canonical size.
        with (app / bundled).open("rb") as actual:
            if not expected or actual.read(len(expected) + 1) != expected:
                raise ValueError(f"Distribution layout: bundled notice differs: {bundled}")
    layout = inspect(app)
    problems = lane_problems("Distribution", *layout, updater_profile="shipping",
                             feed_url=feed_url, public_key=public_key)
    if problems:
        raise ValueError("Distribution layout: " + "; ".join(problems))
    unexpected = layout[2].keys() - HALO_BUNDLES.keys() - SPARKLE_IMAGES
    if unexpected:
        raise ValueError("Distribution layout: unexpected code images: " + ", ".join(sorted(unexpected)))

    metadata = layout[0]
    for name in HALO_BUNDLES:
        if metadata[name].get("HaloXPCTeamIdentifier") != team:
            raise ValueError(f"{name}: HaloXPCTeamIdentifier must match TEAM_ID")

    check_halo_signatures(app, team, tool)
    for path in sorted(SPARKLE_IMAGES):
        architectures = tool("/usr/bin/lipo", "-archs", app / path).split()
        if set(architectures) not in ({"arm64"}, {"arm64", "x86_64"}):
            raise ValueError(f"{path}: expected arm64, optionally with x86_64")
        bundle = path.split("/Contents/MacOS/", 1)[0]
        if path == f"{SPARKLE_VERSION}/Sparkle":
            bundle = SPARKLE
        check_signature(tool, app / bundle, bundle, architectures, team, SPARKLE_CODE[bundle],
                        is_app=False, is_sparkle=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--team", required=True)
    parser.add_argument("--feed-url", required=True)
    parser.add_argument("--public-ed-key", required=True)
    args = parser.parse_args()
    try:
        check_export(args.app, args.team, feed_url=args.feed_url, public_key=args.public_ed_key)
    except (ValueError, OSError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        parser.exit(1, f"release-export-check: {error}\n")
    print("ok release-export-check: layout, bundled copies and signing invariants only; profiles and approval unverified")


if __name__ == "__main__":
    main()
