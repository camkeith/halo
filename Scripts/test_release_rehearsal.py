"""Credential-free rehearsal fixtures: the notices draft and the unsigned DMG."""

import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest

import release_rehearsal


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def commit(checkout):
    """Turn a folder of written files into a checkout, the way SwiftPM leaves one, and return its HEAD."""
    git = ["/usr/bin/git", "-C", checkout, "-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid",
           "-c", "commit.gpgsign=false"]
    for args in (["init", "-q"], ["add", "-A"], ["commit", "-q", "--allow-empty", "-m", "fixture"]):
        subprocess.run([*git, *args], check=True)
    return subprocess.check_output([*git, "rev-parse", "HEAD"], text=True).strip()


class NoticesTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.checkouts = self.root / "build/.halo-mlx/current/SourcePackages/checkouts"
        for _, relative in release_rehearsal.VENDORED:
            write(self.root / relative, f"license for {relative}\n")
        for relative in release_rehearsal.PINNED_LICENSES.values():
            write(self.root / relative, "Sparkle license\n")

    def resolved(self, *pins):
        """Lock each pin to its checkout's commit, or to an arbitrary revision when it has no checkout."""
        path = self.root / "Package.resolved"
        entries = []
        for identity, location in pins:
            checkout = release_rehearsal.checkout_for(self.checkouts, location)
            revision = commit(checkout) if checkout else "a" * 40
            entries.append({"identity": identity, "location": location,
                            "state": {"revision": revision, "version": "1.0.0"}})
        path.write_text(json.dumps({"pins": entries}))
        return path

    def test_each_shipping_pin_and_vendored_source_appears_once(self):
        write(self.checkouts / "KeyboardShortcuts/LICENSE", "MIT for shortcuts\n")
        write(self.checkouts / "swift-jinja/LICENSE.md", "jinja license\n")
        resolved = self.resolved(
            ("keyboardshortcuts", "https://github.com/sindresorhus/KeyboardShortcuts"),
            ("swift-jinja", "https://github.com/huggingface/swift-jinja.git"),
            ("sparkle", "https://github.com/sparkle-project/Sparkle"),
            ("swift-syntax", "https://github.com/swiftlang/swift-syntax.git"),
        )
        text = release_rehearsal.notices(resolved, self.checkouts, self.root)
        self.assertIn("MIT for shortcuts", text)
        self.assertIn("jinja license", text)
        self.assertIn("Sparkle license", text)
        self.assertNotIn("swift-syntax", text)
        for name, _ in release_rehearsal.VENDORED:
            self.assertEqual(text.count(f"{name} ("), 1)
        self.assertIn("Counsel approves", text)

    def test_release_lane_notices_leave_out_what_only_distribution_links(self):
        write(self.checkouts / "yyjson/LICENSE", "yyjson license\n")
        resolved = self.resolved(("yyjson", "https://github.com/ibireme/yyjson.git"),
                                 ("sparkle", "https://github.com/sparkle-project/Sparkle"))
        text = release_rehearsal.notices(resolved, self.checkouts, self.root, lane="Release")
        self.assertIn("yyjson license", text)
        self.assertNotIn("parkle", text)
        self.assertNotIn("Draft", text)
        with self.assertRaisesRegex(ValueError, "NOTICES_LANE"):
            release_rehearsal.notices(resolved, self.checkouts, self.root, lane="Debug")

    def test_notice_files_and_nested_licenses_travel_with_their_pin(self):
        write(self.checkouts / "swift-crypto/LICENSE.txt", "Apache\n")
        write(self.checkouts / "swift-crypto/NOTICE.txt", "crypto notice\n")
        write(self.checkouts / "mlx-swift/LICENSE", "MIT for mlx\n")
        for relative in release_rehearsal.NESTED_LICENSES["mlx-swift"]:
            write(self.checkouts / "mlx-swift" / relative, f"nested {relative}\n")
        resolved = self.resolved(("swift-crypto", "https://github.com/apple/swift-crypto.git"),
                                 ("mlx-swift", "https://github.com/ml-explore/mlx-swift"))
        text = release_rehearsal.notices(resolved, self.checkouts, self.root)
        self.assertIn("crypto notice", text)
        self.assertIn("nested Source/Cmlx/metal-cpp/LICENSE.txt", text)
        (self.checkouts / "mlx-swift/Source/Cmlx/fmt/LICENSE").unlink()
        with self.assertRaisesRegex(ValueError, "missing license for: mlx-swift"):
            release_rehearsal.notices(resolved, self.checkouts, self.root)

    def test_a_checkout_at_another_revision_fails_closed(self):
        write(self.checkouts / "yyjson/LICENSE", "old yyjson license\n")
        resolved = self.resolved(("yyjson", "https://github.com/ibireme/yyjson.git"))
        write(self.checkouts / "yyjson/LICENSE", "new yyjson license\n")
        commit(self.checkouts / "yyjson")
        with self.assertRaisesRegex(ValueError, "not at the locked revision: yyjson"):
            release_rehearsal.notices(resolved, self.checkouts, self.root)

    def test_default_checkouts_are_the_ones_for_the_current_lock(self):
        # An earlier lock's folder sorts first, as it can in a long-lived worktree.
        old = self.root / "build/.halo-mlx/0-earlier/SourcePackages/checkouts"
        write(old / "yyjson/LICENSE", "old yyjson license\n")
        commit(old / "yyjson")
        write(self.checkouts / "yyjson/LICENSE", "yyjson license\n")
        resolved = self.resolved(("yyjson", "https://github.com/ibireme/yyjson.git"))
        self.assertEqual(release_rehearsal.default_checkouts(resolved, self.root), self.checkouts)
        write(self.checkouts / "yyjson/LICENSE", "newer yyjson license\n")
        commit(self.checkouts / "yyjson")
        with self.assertRaisesRegex(ValueError, "run make build first"):
            release_rehearsal.default_checkouts(resolved, self.root)

    def test_bundled_notices_lint_names_every_stale_entry(self):
        write(self.checkouts / "yyjson/LICENSE", "yyjson license\n")
        resolved = self.resolved(("yyjson", "https://github.com/ibireme/yyjson.git"),
                                 ("sparkle", "https://github.com/sparkle-project/Sparkle"))
        bundled = self.root / release_rehearsal.NOTICES
        bundled.write_text(release_rehearsal.notices(resolved, self.checkouts, self.root, lane="Release"))
        self.assertEqual(release_rehearsal.notices_lint(resolved, bundled, self.root), [])
        locked = resolved.read_text()
        resolved.write_text(locked.replace('"1.0.0"', '"1.0.1"', 1))
        problems = release_rehearsal.notices_lint(resolved, bundled, self.root)
        self.assertEqual([problem.split()[:3] for problem in problems],
                         [["missing:", "yyjson", "1.0.1"], ["not", "shipped:", "yyjson"]])
        resolved.write_text(locked)
        relative = release_rehearsal.VENDORED[0][1]
        write(self.root / relative, "another license\n")
        self.assertEqual(release_rehearsal.notices_lint(resolved, bundled, self.root), [f"differs: {relative}"])

    def test_missing_license_fails_closed(self):
        (self.checkouts / "yyjson").mkdir(parents=True)
        resolved = self.resolved(("yyjson", "https://github.com/ibireme/yyjson.git"))
        with self.assertRaisesRegex(ValueError, "missing license for: yyjson"):
            release_rehearsal.notices(resolved, self.checkouts, self.root)

    def test_missing_vendored_license_fails_closed(self):
        (self.root / release_rehearsal.VENDORED[0][1]).unlink()
        with self.assertRaisesRegex(ValueError, "missing license for: GRDB"):
            release_rehearsal.notices(self.resolved(), self.checkouts, self.root)


class UnsignedImageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.app = self.root / "Halo.app"
        (self.app / "Contents/MacOS").mkdir(parents=True)
        with (self.app / "Contents/Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundleIdentifier": "io.github.camkeith.halo"}, stream)
        (self.app / "Contents/MacOS/Halo").write_bytes(b"\0" * 64)
        self.notices = self.root / release_rehearsal.NOTICES
        self.notices.write_text("notices\n")

    def test_image_holds_app_notices_and_applications_link_and_is_not_promotable(self):
        out = self.root / "out"
        receipt = release_rehearsal.unsigned_dmg(self.app, self.notices, out)
        self.assertEqual(receipt["promotable"], False)
        self.assertEqual(receipt["signed"], False)
        self.assertEqual(receipt["bundle_identifier"], "io.github.camkeith.halo")
        self.assertEqual(json.loads((out / "rehearsal.json").read_text()), receipt)
        self.assertEqual(receipt["dmg_sha256"], release_rehearsal.sha256(out / release_rehearsal.IMAGE))
        listing = subprocess.run(
            ["/usr/bin/hdiutil", "imageinfo", out / release_rehearsal.IMAGE],
            check=True, capture_output=True, text=True).stdout
        self.assertIn("UDZO", listing)

    def test_refuses_existing_output_and_wrong_inputs(self):
        out = self.root / "out"
        out.mkdir()
        with self.assertRaises(FileExistsError):
            release_rehearsal.unsigned_dmg(self.app, self.notices, out)
        with self.assertRaisesRegex(ValueError, "Halo.app"):
            release_rehearsal.unsigned_dmg(self.root, self.notices, self.root / "other")
        self.notices.write_text("")
        with self.assertRaisesRegex(ValueError, "RELEASE_NOTICES"):
            release_rehearsal.unsigned_dmg(self.app, self.notices, self.root / "other")


if __name__ == "__main__":
    unittest.main()
