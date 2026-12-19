"""Exercise smoke symbol checks on unsigned synthetic Mach-O objects, not a built app."""

import pathlib
import plistlib
import subprocess
import tempfile
import unittest


SMOKE = pathlib.Path(__file__).resolve().with_name("smoke-check.sh")
DB = "int sqlite3_open_v2(void) { return 0; } int sqlite3_key(void) { return 0; }"
REFERENCE = "extern int sqlite3_open_v2(void); int use(void) { return sqlite3_open_v2(); }"


class SmokeSymbolsTests(unittest.TestCase):
    def setUp(self):
        fixture_root = SMOKE.parent.parent / "build"
        fixture_root.mkdir(exist_ok=True)
        scratch = tempfile.TemporaryDirectory(prefix="smoke-symbols-", dir=fixture_root)
        self.addCleanup(scratch.cleanup)
        self.app = pathlib.Path(scratch.name) / "Test Halo.app"
        self.speech = self.app / "Contents/XPCServices/HaloSpeech.xpc"
        self.llm = self.app / "Contents/XPCServices/HaloLLM.xpc"
        for bundle, name in ((self.app, "Halo"), (self.speech, "HaloSpeech"), (self.llm, "HaloLLM")):
            macos = bundle / "Contents/MacOS"
            macos.mkdir(parents=True)
            with (bundle / "Contents/Info.plist").open("wb") as plist:
                plistlib.dump({"CFBundleExecutable": name}, plist)
            self.image(bundle, name, "void marker(void) {}")

    @staticmethod
    def image(bundle, name, source):
        path = bundle / "Contents/MacOS" / name
        subprocess.run(
            ["/usr/bin/clang", "-arch", "arm64", "-x", "c", "-c", "-o", str(path), "-"],
            input=source, text=True, capture_output=True, check=True,
        )
        return path

    def output(self, config="Debug"):
        # Other smoke checks (for example signing and resources) intentionally fail on these objects.
        result = subprocess.run([SMOKE, self.app, config], capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 1, result.stderr)
        return result.stdout.splitlines()

    def test_allowed_definitions_and_undefined_reference(self):
        self.image(self.app, "Halo.debug.dylib", DB)
        self.image(self.speech, "HaloSpeech", REFERENCE)
        self.assertIn("ok 15 sqlcipher-binding", self.output())

    def test_service_debug_images_cannot_define_database_symbols(self):
        self.image(self.app, "Halo", DB)
        self.image(self.speech, "HaloSpeech.debug.dylib", "int sqlite3_key_v2(void) { return 0; }")
        self.image(self.llm, "HaloLLM.debug.dylib", DB)
        line = next(line for line in self.output() if line.startswith("FAIL 15 sqlcipher-binding:"))
        self.assertIn("HaloSpeech.debug.dylib defines _sqlite3_key_v2", line)
        self.assertIn("HaloLLM.debug.dylib defines", line)

    def test_plain_sqlite_does_not_satisfy_static_sqlcipher_check(self):
        self.image(self.app, "Halo", "int sqlite3_open_v2(void) { return 0; }")
        line = next(line for line in self.output("Release") if line.startswith("FAIL 15 sqlcipher-binding:"))
        self.assertIn("no defined _sqlite3_key in app", line)

    def test_unreadable_service_image_fails_closed(self):
        self.image(self.app, "Halo", DB)
        image = self.image(self.llm, "HaloLLM.debug.dylib", "void marker(void) {}")
        image.write_bytes(b"not Mach-O")
        line = next(line for line in self.output() if line.startswith("FAIL 15 sqlcipher-binding:"))
        self.assertIn("cannot read defined symbols", line)
        self.assertIn("HaloLLM.debug.dylib", line)


if __name__ == "__main__":
    unittest.main()
