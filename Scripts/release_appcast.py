"""Shared structural checks for appcast drafts and fixture readback, not signatures."""

import re
from urllib.parse import urlsplit
from xml.etree import ElementTree

from release_inputs import POSITIVE_BUILD, STABLE_VERSION, build_order


SPARKLE_NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def require_https(url):
    message = "expected HTTPS release URL without credentials or a fragment"
    # urlsplit strips some controls and only validates the port when accessed.
    if not isinstance(url, str) or any(c in url for c in "#\\") or not all(32 < ord(c) < 127 for c in url):
        raise ValueError(message)
    try:
        parts = urlsplit(url)
        port = parts.port
    except ValueError:
        raise ValueError(message) from None
    if (parts.scheme != "https" or not (parts.hostname or "").rstrip(".") or parts.username is not None
            or parts.netloc.endswith(":") or port == 0):
        raise ValueError(message)
    return parts


def appcast_channel(feed):
    channels = feed.findall("channel")
    if feed.tag != "rss" or feed.get("version") != "2.0" or len(channels) != 1:
        raise ValueError("expected one RSS 2.0 appcast channel")
    return channels[0]


def approved_enclosure(data, inputs, dmg_size):
    try:
        feed = ElementTree.fromstring(data)
    except ElementTree.ParseError as error:
        raise ValueError("approved appcast is not valid XML") from error
    channel = appcast_channel(feed)
    # Consider either identifier, so a second item cannot shadow the approved one.
    identifiers = {SPARKLE_NS + "version": inputs.build,
                   SPARKLE_NS + "shortVersionString": inputs.version}
    items = channel.findall("item")
    candidates = [item for item in items
                  if any(node.text == identifiers.get(node.tag) for node in item if node.tag in identifiers)]
    if len(candidates) != 1:
        raise ValueError("expected one appcast item for the approved version and build")
    candidate, = candidates
    url = validate_candidate_item(candidate, inputs, dmg_size)
    builds, versions = {inputs.build}, {inputs.version}
    for item in items:
        if item is candidate:
            continue
        version = canonical_item_field(item, "shortVersionString", STABLE_VERSION)
        build = canonical_item_field(item, "version", POSITIVE_BUILD)
        if build in builds:
            raise ValueError("duplicate appcast build")
        if version in versions:
            raise ValueError("duplicate appcast version")
        if build_order(build) > build_order(inputs.build):
            raise ValueError("appcast item build exceeds the approved build")
        builds.add(build)
        versions.add(version)
    return url


def canonical_item_field(item, field, pattern):
    nodes = item.findall(SPARKLE_NS + field)
    if len(nodes) != 1 or len(nodes[0]) or not re.fullmatch(pattern, nodes[0].text or ""):
        raise ValueError(f"appcast item must have a canonical stable version and build: invalid {field}")
    return nodes[0].text


def eligibility_fields(inputs):
    return {"shortVersionString": inputs.version, "version": inputs.build,
            "minimumSystemVersion": "26.0.0", "hardwareRequirements": "arm64"}


def validate_candidate_item(item, inputs, dmg_size):
    for field, expected in eligibility_fields(inputs).items():
        nodes = item.findall(SPARKLE_NS + field)
        if len(nodes) != 1 or len(nodes[0]) or nodes[0].text != expected:
            raise ValueError(f"appcast item must have exactly one {field} matching {expected}")
    enclosures = item.findall("enclosure")
    if len(enclosures) != 1 or enclosures[0].get("length") != str(dmg_size):
        raise ValueError("appcast enclosure must match the approved DMG length")

    url = enclosures[0].get("url", "")
    try:
        segments = require_https(url).path.split("/")[1:]
        valid_path = (segments[-2:] == [inputs.tag, "Halo.dmg"]
                      and all(re.fullmatch(r"[a-zA-Z0-9_.-]+", part) and part not in (".", "..")
                              for part in segments))
    except ValueError:
        valid_path = False
    if not valid_path or "?" in url:
        raise ValueError("enclosure must use a per-tag HTTPS Halo.dmg URL")
    return url