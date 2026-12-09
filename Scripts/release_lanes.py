"""Inspect build products without launching them or inspecting signing credentials.

This layout check is not Distribution export or signature verification.
"""

import base64
import binascii
import plistlib
import re
import subprocess
from urllib.parse import urlsplit


SERVICE_DIR = "Contents/XPCServices"
SPARKLE = "Contents/Frameworks/Sparkle.framework"
SPARKLE_VERSION = f"{SPARKLE}/Versions/B"
HALO_BUNDLES = {
    "Halo": ("", ""),
    "HaloSpeech": (f"{SERVICE_DIR}/HaloSpeech.xpc", ".speech"),
    "HaloLLM": (f"{SERVICE_DIR}/HaloLLM.xpc", ".llm"),
}
SPARKLE_BUNDLES = {
    SPARKLE,
    f"{SPARKLE_VERSION}/Updater.app",
    f"{SPARKLE_VERSION}/XPCServices/Installer.xpc",
    f"{SPARKLE_VERSION}/XPCServices/Downloader.xpc",
}
SPARKLE_IMAGES = {f"{SPARKLE_VERSION}/{name}" for name in (
    "Sparkle", "Autoupdate", "Updater.app/Contents/MacOS/Updater",
    "XPCServices/Installer.xpc/Contents/MacOS/Installer",
    "XPCServices/Downloader.xpc/Contents/MacOS/Downloader",
)}
TEST_FRAMEWORKS = {"XCTest.framework", "Testing.framework"}
TEST_LIBRARIES = {"libXCTestBundleInject.dylib", "libXCTestSwiftSupport.dylib"}
XCTEST = "XCTestConfigurationFilePath"
DEBUG_ENTRY = re.compile(r"-Halo[A-Z][A-Za-z0-9]*|HaloLegacyCapture")
UPDATE_KEYS = {
    "SUFeedURL", "SUPublicEDKey", "SUPublicDSAKey", "SUPublicDSAKeyFile", "SUEnableAutomaticChecks",
    "SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction", "SUSignedFeedFailureExpirationInterval",
    "SUAllowsAutomaticUpdates",
}
STRICT_UPDATE_KEYS = {
    "SURequireSignedFeed": True,
    "SUVerifyUpdateBeforeExtraction": True,
    "SUSignedFeedFailureExpirationInterval": 0,
    "SUAllowsAutomaticUpdates": False,
}
OFFLINE_UPDATER = {
    **STRICT_UPDATE_KEYS,
    "SUFeedURL": "https://example.invalid/halo-offline/appcast.xml",
    # Public key from RFC 8032 test vector 1, never a production trust root.
    "SUPublicEDKey": "11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=",
    "SUEnableAutomaticChecks": False,
}
MACHO_MAGIC = {
    bytes.fromhex(magic) for magic in (
        "feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca",
    )
}


def shipping_updater(feed_url, public_key):
    """Build checked expectations from independent release inputs, not the app plist."""
    try:
        url = urlsplit(feed_url)
        host = (url.hostname or "").rstrip(".")
        port = url.port  # Reject malformed or out-of-range explicit ports.
        valid_url = (url.scheme == "https" and host and host != "invalid" and not host.endswith(".invalid")
                     and url.username is None and "#" not in feed_url and "\\" not in feed_url
                     and all(32 < ord(character) < 127 for character in feed_url)
                     and (port is None or port > 0))
    except ValueError:
        valid_url = False
    if not valid_url:
        raise ValueError("shipping requires an expected HTTPS feed URL without credentials or a fragment")
    try:
        decoded = base64.b64decode(public_key, validate=True)
    except (ValueError, binascii.Error):
        decoded = b""
    if (len(decoded) != 32 or base64.b64encode(decoded).decode("ascii") != public_key
            or public_key == OFFLINE_UPDATER["SUPublicEDKey"]):
        raise ValueError("shipping requires an expected Ed25519 public key, not the offline fixture key")
    return {**STRICT_UPDATE_KEYS, "SUFeedURL": feed_url, "SUPublicEDKey": public_key}


def tool_output(tool, *args):
    return subprocess.check_output([tool, *args], stderr=subprocess.STDOUT).decode(errors="replace")


def lane_freshness_problems(root, app):
    changed_at = int(tool_output(
        "/usr/bin/git", "-C", root, "log", "-1", "--format=%ct", "HEAD", "--",
        "App", "Services", "Packages", "project.yml", ".xcode-version",
        "Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
    ))
    problems = []
    for name, (location, _) in HALO_BUNDLES.items():
        executable = app / location / "Contents/MacOS" / name
        if not executable.is_file():
            problems.append(f"{name}: missing executable")
        elif executable.stat().st_mtime < changed_at:
            problems.append(f"{name}: executable predates committed build inputs; rebuild the lane")
    return problems


def inspect_lane(app):
    metadata, nested, images = {}, set(), {}
    for name, (location, _) in HALO_BUNDLES.items():
        plist = app / location / "Contents/Info.plist"
        with plist.open("rb") as source:
            metadata[name] = plistlib.load(source)
        if metadata[name].get("CFBundleExecutable") != name:
            raise ValueError(f"{name}: wrong CFBundleExecutable in {plist}")
        executable = app / location / "Contents/MacOS" / name
        if not executable.is_file():
            raise ValueError(f"{name}: missing executable in {location or app.name}")
        if tool_output("/usr/bin/lipo", "-archs", executable).split() != ["arm64"]:
            raise ValueError(f"{name}: expected an arm64-only executable")

    for path in sorted(app.rglob("*")):
        relative = path.relative_to(app).as_posix()
        if path.is_dir():
            # Sparkle's public Updater.app path aliases the versioned bundle, not a second helper.
            updater_alias = (
                relative == f"{SPARKLE}/Updater.app"
                and path.is_symlink()
                and path.resolve() == (app.resolve() / SPARKLE_VERSION / "Updater.app")
            )
            if not updater_alias:
                nested.add(relative)
        if path.is_symlink() or not path.is_file():
            continue
        with path.open("rb") as source:
            if source.read(4) not in MACHO_MAGIC:
                continue
        links = tool_output("/usr/bin/otool", "-arch", "arm64", "-L", path)
        dependencies = re.findall(r"^\s+(.+?) \(compatibility version ", links, re.MULTILINE)
        name = relative.removeprefix("Contents/MacOS/")
        for service in ("HaloSpeech", "HaloLLM"):
            if relative == f"{SERVICE_DIR}/{service}.xpc/Contents/MacOS/{service}":
                name = service
        markers = "" if relative.startswith(f"{SPARKLE}/") else tool_output("/usr/bin/strings", "-a", path)
        images[name] = (dependencies, markers)
    return metadata, nested, images


def lane_problems(lane, metadata, nested, images, *, updater_profile="plain", feed_url="", public_key=""):
    if lane not in {"Debug", "Release", "Distribution"}:
        raise ValueError(f"unknown build lane: {lane}")
    shipping = lane == "Distribution"
    debug = lane == "Debug"
    if updater_profile == "plain":
        updater = {}
    elif shipping and updater_profile == "offline":
        updater = OFFLINE_UPDATER
    elif shipping and updater_profile == "shipping":
        updater = shipping_updater(feed_url, public_key)
    else:
        raise ValueError(f"invalid updater profile for {lane}: {updater_profile}")
    problems = []
    identifier = "io.github.camkeith.halo" + (".dev" if debug else "")
    for name, (_, suffix) in HALO_BUNDLES.items():
        info = metadata[name]
        for key, expected in {
            "CFBundleIdentifier": identifier + suffix,
            "LSMinimumSystemVersion": "26.0",
            "CFBundleShortVersionString": metadata["Halo"].get("CFBundleShortVersionString"),
            "CFBundleVersion": metadata["Halo"].get("CFBundleVersion"),
        }.items():
            if not expected or info.get(key) != expected:
                problems.append(f"{name}: wrong {key}")
        expected_update = updater if name == "Halo" else {}
        unexpected_update = (info.keys() & UPDATE_KEYS) - expected_update.keys()
        problems.extend(f"{name}: unexpected {key}" for key in sorted(unexpected_update))
        for key, expected in expected_update.items():
            actual = info.get(key)
            if type(actual) is not type(expected) or actual != expected:
                label = "offline fixture" if updater_profile == "offline" else "shipping"
                problems.append(f"{name}: wrong {label} {key}")
        if name not in images:
            problems.append(f"{name}: missing Mach-O image")
    if not metadata["Halo"].get("NSMicrophoneUsageDescription"):
        problems.append("Halo: missing NSMicrophoneUsageDescription")

    expected_bundles = {location for location, _ in HALO_BUNDLES.values() if location}
    if shipping:
        expected_bundles |= SPARKLE_BUNDLES
        problems.extend(f"{name}: missing image" for name in sorted(SPARKLE_IMAGES - images.keys()))
    problems.extend(f"{name}: missing bundle" for name in sorted(expected_bundles - nested))
    for name in sorted(nested - expected_bundles):
        if name.endswith(".xctest") or name.endswith("/XCTest.framework"):
            problems.append(f"{name}: unexpected test bundle")
        elif name.endswith((".xpc", ".app", ".framework")):
            problems.append(f"{name}: unexpected nested code bundle")

    app_code = "\n".join(images.get(name, ([], ""))[1] for name in ("Halo", "Halo.debug.dylib"))
    if not shipping and XCTEST not in app_code:
        problems.append(f"Halo: missing {XCTEST}")
    if debug:
        if "-HaloSnapshotWindows" not in app_code:
            problems.append("Halo: missing -HaloSnapshotWindows")
        llm_dylib = f"{SERVICE_DIR}/HaloLLM.xpc/Contents/MacOS/HaloLLM.debug.dylib"
        if all("-HaloGateCatalog" not in images.get(name, ([], ""))[1] for name in ("HaloLLM", llm_dylib)):
            problems.append("HaloLLM: missing -HaloGateCatalog")
    for name, (links, strings) in sorted(images.items()):
        if name.rsplit("/", 1)[-1] in TEST_LIBRARIES:
            problems.append(f"{name}: unexpected test runtime image")
        if shipping and name == "Halo":
            if "@rpath/Sparkle.framework/Versions/B/Sparkle" not in links:
                problems.append("Halo: missing Sparkle linkage")
        elif not name.startswith(f"{SPARKLE}/") and any("Sparkle.framework/" in link for link in links):
            problems.append(f"{name}: unexpected Sparkle linkage")
        for link in links:
            parts = link.split("/")
            if TEST_FRAMEWORKS.intersection(parts) or parts[-1] in TEST_LIBRARIES:
                problems.append(f"{name}: unexpected test runtime linkage: {link}")
        if shipping and XCTEST in strings:
            problems.append(f"{name}: compiled {XCTEST}")
        if not debug:
            problems.extend(f"{name}: compiled {arg}" for arg in sorted(set(DEBUG_ENTRY.findall(strings))))
    return problems
