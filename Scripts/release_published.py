"""Read-only published release checks against local stub responses. No network."""

import hashlib
import json
import os
import plistlib
from urllib.parse import urlsplit
from xml.etree import ElementTree

from release_approval import GATES, read_object, verify_fixture
from release_inputs import check_update_build, digest
from release_lanes import STRICT_UPDATE_KEYS


SPARKLE_NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def require_https(url):
    parts = urlsplit(url)
    if parts.scheme != "https" or not parts.hostname or parts.username is not None or parts.fragment:
        raise ValueError("expected HTTPS release URL without credentials or a fragment")
    return parts


def approved_enclosure(data, inputs, dmg_size):
    feed = ElementTree.fromstring(data)
    items = [item for item in feed.findall("./channel/item")
             if item.findtext(SPARKLE_NS + "version") == inputs.build]
    if len(items) != 1:
        raise ValueError("expected one appcast item for the approved build")
    item, = items
    check_update_build(inputs, {field: item.findtext(SPARKLE_NS + field)
                                for field in ("shortVersionString", "version")})
    enclosures = item.findall("enclosure")
    if len(enclosures) != 1 or enclosures[0].get("length") != str(dmg_size):
        raise ValueError("appcast enclosure must match the approved DMG length")
    url = enclosures[0].get("url", "")
    parts = require_https(url)
    if inputs.tag not in parts.path.split("/")[:-1] or parts.query:
        raise ValueError("appcast enclosure must use a per-tag URL")
    return url


def verify_published_fixture(candidate, readback):
    try:
        approved = verify_fixture(candidate, GATES)
    except (KeyError, TypeError, AttributeError):
        raise ValueError("malformed approval input") from None
    inputs = approved.source.inputs
    require_https(approved.feed_url)
    expected = {"CFBundleShortVersionString": inputs.version, "CFBundleVersion": inputs.build,
                "SUFeedURL": approved.feed_url, "SUPublicEDKey": approved.public_key, **STRICT_UPDATE_KEYS}
    dmg_size = (candidate / "Halo.dmg").stat().st_size
    try:
        routes, _ = read_object(readback / "responses.json", json.loads)
    except ValueError as error:
        raise ValueError("published readback unavailable: missing or invalid responses.json") from error
    try:
        if routes.get("feed_url") != approved.feed_url:
            raise ValueError("feed readback unavailable at the approved URL")
        feed = (readback / "appcast.xml").read_bytes()
        if hashlib.sha256(feed).hexdigest() != approved.feed_sha256:
            raise ValueError("served feed digest differs from the approval")
        dmg_url = approved_enclosure(feed, inputs, dmg_size)
        if routes.get("dmg_url") != dmg_url:
            raise ValueError("DMG readback unavailable at the approved enclosure URL")
        with (readback / "Halo.dmg").open("rb") as dmg:
            if os.fstat(dmg.fileno()).st_size != dmg_size:
                raise ValueError("served DMG length differs from the approved enclosure")
            if digest(dmg) != approved.dmg_sha256:
                raise ValueError("served DMG digest differs from the approval")
        with (readback / "Info.plist").open("rb") as client:
            info = plistlib.load(client)
    except OSError as error:
        raise ValueError("published readback unavailable") from error
    except ElementTree.ParseError as error:
        raise ValueError("approved appcast is not valid XML") from error
    if not isinstance(info, dict):
        raise ValueError("invalid client metadata")
    for key, value in expected.items():
        actual = info.get(key)
        if type(actual) is not type(value) or actual != value:
            raise ValueError(f"wrong client metadata: {key}")