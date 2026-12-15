"""Assemble a local appcast draft and optionally sign with public fixture trust."""

import base64
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
from xml.etree import ElementTree as XML

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_approval import read_object, source_receipt
from release_appcast import (SPARKLE_NS, appcast_channel, approved_enclosure, eligibility_fields,
                             require_https, validate_candidate_item)
from release_fixture_signer import FixtureSigner
from release_inputs import build_order, digest
from release_preflight import local_path


DRAFT = "appcast.unsigned.xml"
SIGNED_FIXTURE = "appcast.fixture-signed.xml"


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
    channel = appcast_channel(feed)
    for item in channel.findall("item"):
        build, = item.findall(SPARKLE_NS + "version")
        version, = item.findall(SPARKLE_NS + "shortVersionString")
        if not build.text or not re.fullmatch(r"[1-9][0-9]*", build.text) or not version.text:
            raise ValueError("prior appcast item has invalid version or build")
        if version.text == inputs.version:
            raise ValueError("TAG already exists in the prior appcast")
        if build_order(inputs.build) <= build_order(build.text):
            raise ValueError("BUILD must exceed every prior appcast build")

    item = XML.Element("item")
    XML.SubElement(item, "title").text = f"Halo {inputs.version}"
    for field, text in eligibility_fields(inputs).items():
        XML.SubElement(item, SPARKLE_NS + field).text = text
    XML.SubElement(item, "enclosure", url=url, length=str(size), type="application/octet-stream")
    validate_candidate_item(item, inputs, size)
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


def sign_fixture(root, feed, draft, receipt):
    # Rebuild from the bound inputs rather than signing caller-edited XML.
    for enclosure in appcast_channel(feed).findall("item/enclosure"):
        if not require_https(enclosure.get("url")).hostname.endswith(".invalid"):
            raise ValueError("fixture signing requires a .invalid fixture URL for every enclosure")
    if local_path(root / DRAFT, root).read_bytes() != draft:
        raise ValueError("unsigned draft differs from the reconstructed candidate")

    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    candidate_fd = os.open(root, flags)
    try:
        info = os.fstat(candidate_fd)
        if info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o700:
            raise ValueError("fixture signing requires an owned private candidate directory (mode 0700)")
        with tempfile.TemporaryDirectory(prefix=".fixture-feed-", dir=root) as temporary:
            stage = Path(temporary)
            image = stage / "Halo.dmg"
            # Sign only private bytes that still match the package receipt.
            with (root / "Halo.dmg").open("rb") as source, image.open("xb") as target:
                while chunk := source.read(1024 * 1024):
                    target.write(chunk)
            verified_size(image, receipt)
            signer = FixtureSigner(stage)
            result = signer.run("-p", image)
            if result.returncode != 0:
                raise ValueError("Sparkle could not sign the fixture enclosure")
            signature = result.stdout.decode("ascii").strip()
            if len(base64.b64decode(signature, validate=True)) != 64:
                raise ValueError("Sparkle returned an invalid fixture enclosure signature")
            appcast_channel(feed).find("item/enclosure").set(SPARKLE_NS + "edSignature", signature)
            signed = stage / SIGNED_FIXTURE
            XML.ElementTree(feed).write(signed, encoding="utf-8", xml_declaration=True)
            if (signer.run("--disable-signing-warning", signed).returncode != 0
                    or signer.run("--verify", signed).returncode != 0
                    or signer.run("--verify", image, signature).returncode != 0):
                raise ValueError("Sparkle could not sign or verify the fixture feed and enclosure")
            os.link(signed, SIGNED_FIXTURE, dst_dir_fd=candidate_fd, follow_symlinks=False)
    finally:
        os.close(candidate_fd)


def main():
    mode = os.environ.get("MODE")
    output = SIGNED_FIXTURE if mode == "fixture-signed" else DRAFT
    try:
        if mode not in ("fixture", "fixture-signed"):
            raise ValueError("only fixture mode is available")
        directory = os.environ.get("RELEASE_DIR")
        if not directory:
            raise ValueError("RELEASE_DIR is required")
        root = Path(directory).absolute()
        if mode == "fixture-signed":
            local_path(root, Path(root.anchor))
            for name in ("source-receipt.json", "dmg-notary.json"):
                local_path(root / name, root)
        source = source_receipt(read_object(root / "source-receipt.json", json.loads)[0])
        receipt, _ = read_object(root / "dmg-notary.json", json.loads)
        size = verified_size(root / "Halo.dmg", receipt)
        feed = prior_feed(os.environ.get("PREVIOUS_APPCAST"), os.environ.get("PREVIOUS_APPCAST_SHA256"))
        add_item(feed, source.inputs, os.environ.get("RELEASE_DMG_URL", ""), size)
        XML.register_namespace("sparkle", SPARKLE_NS[1:-1])
        draft = XML.tostring(feed, encoding="utf-8", xml_declaration=True)
        if mode == "fixture-signed":
            approved_enclosure(draft, source.inputs, size)
            sign_fixture(root, feed, draft, receipt)
        else:
            with tempfile.TemporaryDirectory(dir=root) as temporary:
                staged = Path(temporary) / DRAFT
                staged.write_bytes(draft)
                os.link(staged, root / output)
    except FileExistsError:
        print(f"release-feed-draft: {output} already exists", file=sys.stderr)
        return 1
    except (KeyError, TypeError, AttributeError):
        print("release-feed-draft: malformed fixture receipt", file=sys.stderr)
        return 1
    except (OSError, ValueError, XML.ParseError, subprocess.SubprocessError) as error:
        print(f"release-feed-draft: {error}", file=sys.stderr)
        return 1
    print("ok release-feed-draft: signed fixture only; non-promotable; no publication"
          if mode == "fixture-signed"
          else "ok release-feed-draft: unsigned fixture only; no signing or publication")
    return 0


if __name__ == "__main__":
    sys.exit(main())