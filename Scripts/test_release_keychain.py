"""Disposable signing keychain fixtures with a throwaway self-signed identity; never the login keychain."""

import base64
from pathlib import Path
import subprocess
import tempfile
import unittest

import release_keychain

OPENSSL = "/usr/bin/openssl"


def throwaway_identity(root, password):
    key, cert, bundle = root / "key.pem", root / "cert.pem", root / "id.p12"
    subprocess.run([OPENSSL, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj",
                    "/CN=Halo Release Fixture", "-addext", "extendedKeyUsage=codeSigning",
                    "-addext", "keyUsage=critical,digitalSignature",
                    "-keyout", str(key), "-out", str(cert)], check=True, capture_output=True)
    subprocess.run([OPENSSL, "pkcs12", "-export", "-inkey", str(key), "-in", str(cert), "-out", str(bundle),
                    "-passout", f"pass:{password}"], check=True, capture_output=True)
    return base64.b64encode(bundle.read_bytes()).decode()


def notary_key(root):
    key = root / "notary.pem"
    subprocess.run([OPENSSL, "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(key)],
                   check=True, capture_output=True)
    pkcs8 = subprocess.check_output([OPENSSL, "pkcs8", "-topk8", "-nocrypt", "-in", str(key)])
    return pkcs8.decode()


def visible(directory):
    # securityd keeps a hidden lock file beside a keychain; the secrets must leave no visible file behind.
    return sorted(path.name for path in directory.iterdir() if not path.name.startswith("."))


class DisposableKeychainTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.directory = self.root / "signing"
        self.addCleanup(release_keychain.delete, self.directory)
        self.search_list = release_keychain.search_list()
        self.environ = {
            "HALO_DEVELOPER_ID_P12_BASE64": throwaway_identity(self.root, "fixture-pass"),
            "HALO_DEVELOPER_ID_P12_PASSWORD": "fixture-pass",
        }

    def test_create_imports_one_identity_privately_and_delete_removes_it(self):
        keychain = release_keychain.create(self.directory, self.environ)
        self.assertEqual(self.directory.stat().st_mode & 0o777, 0o700)
        self.assertEqual(visible(self.directory), [release_keychain.KEYCHAIN])
        self.assertEqual(release_keychain.identity_count(keychain), 1)
        self.assertEqual(release_keychain.search_list(), self.search_list)
        release_keychain.delete(self.directory)
        release_keychain.delete(self.directory)
        self.assertFalse(self.directory.exists())
        self.assertEqual(release_keychain.search_list(), self.search_list)

    def test_notary_profile_is_stored_in_the_disposable_keychain_only(self):
        environ = {**self.environ, "HALO_NOTARY_KEY_P8": notary_key(self.root), "HALO_NOTARY_KEY_ID": "FIXTURE123",
                   "HALO_NOTARY_ISSUER_ID": "00000000-0000-4000-8000-000000000000"}
        keychain = release_keychain.create(self.directory, environ, validate=False)
        self.assertEqual(visible(self.directory), [release_keychain.KEYCHAIN])
        dump = subprocess.run([release_keychain.SECURITY, "dump-keychain", str(keychain)],
                              capture_output=True, text=True, check=True).stdout
        self.assertIn(release_keychain.NOTARY_PROFILE, dump)

    def test_refusals_leave_nothing_behind(self):
        cases = (
            ({}, "missing HALO_DEVELOPER_ID_P12_BASE64"),
            ({**self.environ, "HALO_DEVELOPER_ID_P12_BASE64": "not base64!"}, "is not base64"),
            ({**self.environ, "HALO_NOTARY_KEY_ID": "FIXTURE123"}, "or none"),
            ({**self.environ, "HALO_DEVELOPER_ID_P12_PASSWORD": "wrong"}, "did not import"),
        )
        for environ, message in cases:
            with self.subTest(message):
                with self.assertRaisesRegex(ValueError, message):
                    release_keychain.create(self.directory, environ)
                self.assertFalse(self.directory.exists())
                self.assertEqual(release_keychain.search_list(), self.search_list)

    def test_an_existing_directory_is_never_reused_or_removed(self):
        self.directory.mkdir()
        (self.directory / "foreign").write_text("kept")
        with self.assertRaises(FileExistsError):
            release_keychain.create(self.directory, self.environ)
        self.assertEqual((self.directory / "foreign").read_text(), "kept")


if __name__ == "__main__":
    unittest.main()
