"""Exercise same-source build receipts without signing or launching Halo."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]


class LaneEvidenceTests(unittest.TestCase):
    def setUp(self):
        (ROOT / "build").mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=ROOT / "build")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.git("init", "--quiet", "--template=")
        (self.root / "Design").mkdir()
        (self.root / "Design/icon").write_text("icon")
        (self.root / "Makefile").write_text("build inputs")
        (self.root / ".gitignore").write_text("/build/\n")
        self.git("add", ".gitignore", "Makefile", "Design/icon")
        self.commit()

    def git(self, *args):
        subprocess.run(["/usr/bin/git", "-c", "commit.gpgsign=false", "-c", "user.name=Fixture",
                        "-c", "user.email=fixture@example.invalid", *args], cwd=self.root, check=True)

    def commit(self):
        self.git("commit", "--quiet", "--no-verify", "--allow-empty", "-m", "test: fixture commit")

    def build(self, root, lane, stage):
        self.assertEqual(root, self.root)
        self.assertEqual(list(stage.iterdir()), [])
        app = stage / "Halo.app"
        app.mkdir()
        (app / "asset").write_text(lane)
        compiler = stage / "compiler.json"
        compiler.write_text(lane)
        return app, compiler

    def evidence(self, lane):
        from release_lane_evidence import build_lane_evidence, verify_lane_evidence

        with patch("release_lane_evidence.build_product", side_effect=self.build):
            build_lane_evidence(self.root, lane)
        return verify_lane_evidence(self.root, lane)

    def test_same_source_configurations_have_distinct_receipts(self):
        from release_lane_evidence import verify_lane_evidence

        debug = self.evidence("Debug")
        release = self.evidence("Release")
        self.assertNotEqual(debug.parent, release.parent)
        receipt = release.parent / "lane-receipt.json"
        receipt.write_bytes((debug.parent / receipt.name).read_bytes())
        with self.assertRaisesRegex(ValueError, "configuration"):
            verify_lane_evidence(self.root, "Release")

    def test_refuses_recent_replacement_and_previous_commit(self):
        from release_lane_evidence import clean_commit, evidence_directory, verify_lane_evidence

        app = self.evidence("Distribution")
        (app / "asset").write_text("Distribution!")
        with self.assertRaisesRegex(ValueError, "does not match its receipt"):
            verify_lane_evidence(self.root, "Distribution")
        (app / "asset").write_text("Distribution")
        self.commit()
        with self.assertRaisesRegex(ValueError, "no Distribution evidence for the current commit"):
            verify_lane_evidence(self.root, "Distribution")
        current = evidence_directory(self.root, "Distribution", clean_commit(self.root))
        shutil.copytree(app.parent, current)
        with self.assertRaisesRegex(ValueError, "does not match the source"):
            verify_lane_evidence(self.root, "Distribution")

    def test_dirty_build_inputs_refuse_before_build(self):
        from release_lane_evidence import build_lane_evidence

        for name in ("Makefile", "Design/icon"):
            with self.subTest(name=name):
                path = self.root / name
                original = path.read_bytes()
                path.write_bytes(b"changed")
                with patch("release_lane_evidence.build_product") as build:
                    with self.assertRaisesRegex(ValueError, "clean source checkout"):
                        build_lane_evidence(self.root, "Debug")
                    build.assert_not_called()
                path.write_bytes(original)

    def test_changed_source_during_build_leaves_no_receipt(self):
        from release_lane_evidence import build_lane_evidence, verify_lane_evidence

        def changed(root, lane, stage):
            product = self.build(root, lane, stage)
            self.commit()
            return product

        with patch("release_lane_evidence.build_product", side_effect=changed):
            with self.assertRaisesRegex(ValueError, "source changed during"):
                build_lane_evidence(self.root, "Release")
        with self.assertRaisesRegex(ValueError, "no Release evidence for the current commit"):
            verify_lane_evidence(self.root, "Release")
        self.assertEqual(list((self.root / "build").rglob("lane-receipt.json")), [])