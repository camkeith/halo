"""Assemble an unsigned local appcast draft. No signing, network or publication."""

import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tempfile
from xml.etree import ElementTree as XML

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_approval import read_object, source_receipt
from release_inputs import build_order, digest
from release_published import SPARKLE_NS, require_https


def prior_feed(path, expected_digest):
    if not path:
        if expected_digest != "absent":
            raise ValueError("prior appcast must be supplied or explicitly absent")
        feed = XML.Element("rss", version="2.0")
        XML.SubElement(XML.SubElement(feed, "channel"), "title").text = "Halo"
        return feed

    data = Path(path).read_bytes()
    if hashlib.sha256(data).hexdigest() != expected_digest:
        raise ValueError("prior appcast digest differs from the expected digest")
    # The old RSS signature is an out-of-root comment and does not sign the draft.
    return XML.fromstring(data)


def add_item(feed, inputs, url, size):
    channels = feed.findall("channel")
    if feed.tag != "rss" or feed.get("version") != "2.0" or len(channels) != 1:
        raise ValueError("expected one RSS 2.0 appcast channel")
    channel, = channels
    for item in channel.findall("item"):
        build, = item.findall(SPARKLE_NS + "version")
        version, = item.findall(SPARKLE_NS + "shortVersionString")
        if not build.text or not re.fullmatch(r"[1-9][0-9]*", build.text) or not version.text:
            raise ValueError("prior appcast item has invalid version or build")
        if version.text == inputs.version:
            raise ValueError("TAG already exists in the prior appcast")
        if build_order(inputs.build) <= build_order(build.text):
            raise ValueError("BUILD must exceed every prior appcast build")

    try:
        parts = require_https(url)
        segments = parts.path.split("/")[1:]
        valid_path = (segments[-2:] == [inputs.tag, "Halo.dmg"]
                      and all(re.fullmatch(r"[a-zA-Z0-9_.-]+", part) and part not in (".", "..")
                              for part in segments))
    except ValueError:
        valid_path = False
    if not valid_path or any(c in url for c in "?#\\") or any(c.isspace() for c in url):
        raise ValueError("enclosure must use a per-tag HTTPS Halo.dmg URL")

    item = XML.Element("item")
    XML.SubElement(item, "title").text = f"Halo {inputs.version}"
    for field, text in (("shortVersionString", inputs.version), ("version", inputs.build),
                        ("minimumSystemVersion", "26.0.0"), ("hardwareRequirements", "arm64")):
        XML.SubElement(item, SPARKLE_NS + field).text = text
    XML.SubElement(item, "enclosure", url=url, length=str(size), type="application/octet-stream")
    first_item = next((index for index, child in enumerate(channel) if child.tag == "item"), len(channel))
    channel.insert(first_item, item)


def verified_size(image, receipt):
    if image.is_symlink() or not image.is_file():
        raise ValueError("expected a regular Halo.dmg")
    with image.open("rb") as stream:
        size = os.fstat(stream.fileno()).st_size
        if (not size or type(receipt.get("dmg_bytes")) is not int or size != receipt["dmg_bytes"]
                or digest(stream) != receipt.get("dmg_sha256")):
            raise ValueError("DMG differs from the final package receipt")
    return size


def main():
    try:
        if os.environ.get("MODE") != "fixture":
            raise ValueError("only fixture mode is available")
        directory = os.environ.get("RELEASE_DIR")
        if not directory:
            raise ValueError("RELEASE_DIR is required")
        root = Path(directory)
        source = source_receipt(read_object(root / "source-receipt.json", json.loads)[0])
        receipt, _ = read_object(root / "dmg-notary.json", json.loads)
        size = verified_size(root / "Halo.dmg", receipt)
        feed = prior_feed(os.environ.get("PREVIOUS_APPCAST"), os.environ.get("PREVIOUS_APPCAST_SHA256"))
        add_item(feed, source.inputs, os.environ.get("RELEASE_DMG_URL", ""), size)
        XML.register_namespace("sparkle", SPARKLE_NS[1:-1])
        with tempfile.TemporaryDirectory(dir=root) as temporary:
            draft = Path(temporary) / "appcast.unsigned.xml"
            XML.ElementTree(feed).write(draft, encoding="utf-8", xml_declaration=True)
            os.link(draft, root / draft.name)
    except FileExistsError:
        print("release-feed-draft: appcast.unsigned.xml already exists", file=sys.stderr)
        return 1
    except (KeyError, TypeError, AttributeError):
        print("release-feed-draft: malformed fixture receipt", file=sys.stderr)
        return 1
    except (OSError, ValueError, XML.ParseError) as error:
        print(f"release-feed-draft: {error}", file=sys.stderr)
        return 1
    print("ok release-feed-draft: unsigned fixture only; no signing or publication")
    return 0


if __name__ == "__main__":
    sys.exit(main())