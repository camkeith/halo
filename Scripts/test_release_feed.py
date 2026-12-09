"""Local appcast fixtures. Disposable EdDSA trust only, no network or publication."""

import base64
import hashlib
import io
import json
import os
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path
from xml.etree import ElementTree as XML

from release_preflight import SPARKLE_TOOLS, local_path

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


class FixtureSigner:
    def __init__(self, root):
        self.root = root.resolve(strict=True)
        relative, expected = SPARKLE_TOOLS
        data = local_path(ROOT / relative).read_bytes()
        if hashlib.sha256(data).hexdigest() != expected:
            raise ValueError("corrupt staged Sparkle tools archive")
        self.tool = self.root / "sign_update"
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:xz") as archive:
            entry = archive.getmember("./bin/sign_update")
            source = archive.extractfile(entry) if entry.isfile() else None
            if source is None:
                raise ValueError("expected a regular Sparkle sign_update tool")
            with source:
                self.tool.write_bytes(source.read())
        self.tool.chmod(0o700)
        self.seed = base64.b64encode(os.urandom(32)) + b"\n"
        self.darwin_temp = Path(subprocess.check_output(
            ["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], text=True).strip()).resolve(strict=True)

    def run(self, *args):
        profile = ('(version 1)(allow default)(deny network*)(deny file-write*)'
                   '(deny mach-lookup (global-name "com.apple.securityd")'
                   ' (global-name "com.apple.SecurityServer"))')
        # Sparkle uses Foundation's atomic replacement only when signing the XML.
        if args[0] == "--disable-signing-warning":
            profile += '(allow file-write* (subpath (param "FIXTURE")) (subpath (param "DARWIN_TEMP")))'
        return subprocess.run(
            ["/usr/bin/sandbox-exec", "-D", f"FIXTURE={self.root}", "-D", f"DARWIN_TEMP={self.darwin_temp}",
             "-p", profile, self.tool, "--ed-key-file", "-", *args],
            cwd=self.root, input=self.seed, capture_output=True, timeout=30,
            env={"HOME": str(self.root), "CFFIXED_USER_HOME": str(self.root),
                 "TMPDIR": str(self.root) + "/", "PATH": "/usr/bin:/bin"},
        )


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

    def test_pinned_sparkle_verifies_exact_fixture_feed_and_enclosure(self):
        result = self.draft_command()
        self.assertEqual(result.returncode, 0, result.stdout)
        draft = self.draft.read_bytes()
        dmg = self.dmg.read_bytes()
        signer = FixtureSigner(self.root)
        enclosure_result = signer.run("-p", self.dmg)
        self.assertEqual(enclosure_result.returncode, 0, "Sparkle could not sign the fixture enclosure")
        signature = enclosure_result.stdout.decode("ascii").strip()
        self.assertEqual(len(base64.b64decode(signature, validate=True)), 64)

        feed = XML.fromstring(draft)
        enclosure = feed.find("./channel/item/enclosure")
        assert enclosure is not None
        enclosure.set(NS + "edSignature", signature)
        XML.register_namespace("sparkle", NS[1:-1])
        signed = self.root / "signed-fixture.xml"
        XML.ElementTree(feed).write(signed, encoding="utf-8", xml_declaration=True)
        self.assertEqual(signer.run("--disable-signing-warning", signed).returncode, 0,
                         "Sparkle could not sign the fixture feed")
        self.assert_signed_fixture(signer, signed, self.dmg)
        self.assertEqual(self.draft.read_bytes(), draft)
        self.assertEqual(self.dmg.read_bytes(), dmg)

    def assert_signed_fixture(self, signer, signed, image):
        new, old = XML.parse(signed).findall("./channel/item")
        enclosure, = new.findall("enclosure")
        signature = enclosure.get(NS + "edSignature")
        self.assertTrue(signature, "candidate enclosure has no Sparkle signature")
        self.assertEqual(enclosure.get("length"), str(image.stat().st_size))
        previous_item, = XML.fromstring(PREVIOUS).findall("./channel/item")
        self.assertEqual(XML.tostring(old), XML.tostring(previous_item))
        self.assertEqual(signer.run("--verify", signed).returncode, 0)
        self.assertEqual(signer.run("--verify", image, signature).returncode, 0)

        changed_feed = self.root / "changed.xml"
        changed_feed.write_bytes(signed.read_bytes().replace(b"Halo 0.2.0", b"Halo 9.2.0", 1))
        self.assertNotEqual(changed_feed.read_bytes(), signed.read_bytes())
        self.assertNotEqual(signer.run("--verify", changed_feed).returncode, 0)
        self.assertNotEqual(signer.run("--verify", self.draft).returncode, 0)

        other = self.root / "changed.dmg"
        other.write_bytes(b"X" * image.stat().st_size)
        self.assertEqual(signer.run("--verify", signed).returncode, 0)
        self.assertNotEqual(signer.run("--verify", other, signature).returncode, 0)