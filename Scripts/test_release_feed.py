"""Local appcast draft fixtures. No signing, network or publication."""

import hashlib
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from xml.etree import ElementTree as XML

ROOT = Path(__file__).resolve().parents[1]
NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
URL = "https://updates.example.invalid/download/v0.2.0/Halo.dmg"
PREVIOUS = b'''<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel><title>Halo</title><item><title>Halo 0.1.0</title>
    <sparkle:version>9</sparkle:version><sparkle:shortVersionString>0.1.0</sparkle:shortVersionString>
    <sparkle:minimumSystemVersion>26.0.0</sparkle:minimumSystemVersion>
    <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
    <enclosure url="https://updates.example.invalid/download/v0.1.0/Halo.dmg" length="100"
      type="application/octet-stream" sparkle:edSignature="synthetic-older-signature"/>
  </item></channel>
</rss>
<!-- sparkle-signatures:
edSignature: synthetic-feed-signature
length: 0
-->
'''


class FeedTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.dmg = self.root / "Halo.dmg"
        self.dmg.write_bytes(b"final synthetic DMG bytes")
        self.source = self.root / "source-receipt.json"
        self.source.write_text(json.dumps({"inputs": {"tag": "v0.2.0", "build": "10", "commit": "a" * 40},
                                          "lock_sha256": "b" * 64, "xcode": "fixture", "metal": "fixture"}))
        self.receipt = self.root / "dmg-notary.json"
        self.receipt.write_text(json.dumps({"dmg_bytes": self.dmg.stat().st_size,
                                           "dmg_sha256": hashlib.sha256(self.dmg.read_bytes()).hexdigest()}))
        self.previous = self.root / "previous.xml"
        self.previous.write_bytes(PREVIOUS)
        self.draft = self.root / "appcast.unsigned.xml"

    def draft_command(self, **overrides):
        arguments = dict(MODE="fixture", RELEASE_DIR=self.root, RELEASE_DMG_URL=URL,
                         PREVIOUS_APPCAST=self.previous, PREVIOUS_APPCAST_SHA256=hashlib.sha256(PREVIOUS).hexdigest())
        arguments.update(overrides)
        return subprocess.run(["/usr/bin/make", "-s", "release-feed-draft",
                               *(f"{key}={value}" for key, value in arguments.items())], cwd=ROOT,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=False)

    def test_emits_candidate_and_preserves_older_item_without_reusing_feed_signature(self):
        result = self.draft_command()
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("unsigned", result.stdout)
        data = self.draft.read_bytes()
        self.assertNotIn(b"sparkle-signatures:", data)
        new, old = XML.fromstring(data).findall("./channel/item")
        self.assertEqual(new.findtext(NS + "shortVersionString"), "0.2.0")
        self.assertEqual(new.findtext(NS + "version"), "10")
        self.assertEqual(new.findtext(NS + "minimumSystemVersion"), "26.0.0")
        self.assertEqual(new.findtext(NS + "hardwareRequirements"), "arm64")
        enclosure, = new.findall("enclosure")
        self.assertEqual(enclosure.attrib, {"url": URL, "length": str(self.dmg.stat().st_size),
                                          "type": "application/octet-stream"})
        previous_item, = XML.fromstring(PREVIOUS).findall("./channel/item")
        self.assertEqual(XML.tostring(old), XML.tostring(previous_item))
        self.assertEqual(self.previous.read_bytes(), PREVIOUS)
        retry = self.draft_command()
        self.assertNotEqual(retry.returncode, 0, retry.stdout)
        self.assertEqual(self.draft.read_bytes(), data)

    def test_rejects_same_size_dmg_change(self):
        self.dmg.write_bytes(b"X" * self.dmg.stat().st_size)
        result = self.draft_command()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("DMG differs", result.stdout)
        self.assertFalse(self.draft.exists())

    def test_rejects_changed_previous_feed(self):
        self.previous.write_bytes(PREVIOUS.replace(b'length="100"', b'length="101"'))
        result = self.draft_command()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("prior appcast digest", result.stdout)
        self.assertFalse(self.draft.exists())

    def test_rejects_build_not_above_prior_feed(self):
        source = json.loads(self.source.read_text())
        source["inputs"]["build"] = "9"
        self.source.write_text(json.dumps(source))
        result = self.draft_command()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("BUILD must exceed", result.stdout)
        self.assertFalse(self.draft.exists())

    def test_rejects_reusing_an_existing_tag_at_a_new_build(self):
        source = json.loads(self.source.read_text())
        source["inputs"]["tag"] = "v0.1.0"
        self.source.write_text(json.dumps(source))
        result = self.draft_command(RELEASE_DMG_URL=URL.replace("v0.2.0", "v0.1.0"))
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("TAG already exists", result.stdout)
        self.assertFalse(self.draft.exists())

    def test_rejects_nonimmutable_candidate_url(self):
        for url in (URL.replace("https:", "http:"), URL.replace("v0.2.0", "latest"), URL + "?mutable=1",
                    URL.replace("Halo.dmg", "Other.dmg"), URL.replace("v0.2.0/", "v0.2.0/subdir/")):
            with self.subTest(url=url):
                result = self.draft_command(RELEASE_DMG_URL=url)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("per-tag HTTPS", result.stdout)
                self.assertFalse(self.draft.exists())

    def test_first_candidate_requires_explicit_absence_and_fixture_mode(self):
        for overrides, reason in ((dict(MODE="live"), "fixture mode"),
                                  (dict(PREVIOUS_APPCAST_SHA256=""), "prior appcast digest"),
                                  (dict(PREVIOUS_APPCAST="", PREVIOUS_APPCAST_SHA256=""), "explicitly absent")):
            with self.subTest(overrides=overrides):
                result = self.draft_command(**overrides)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn(reason, result.stdout)
                self.assertFalse(self.draft.exists())
        result = self.draft_command(PREVIOUS_APPCAST="", PREVIOUS_APPCAST_SHA256="absent")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(len(XML.parse(self.draft).findall("./channel/item")), 1)