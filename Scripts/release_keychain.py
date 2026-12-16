"""Disposable signing keychain for the release workflow's signed job (add-release-pipeline D7, task 3.3).

`create <dir>` makes a new private directory holding one keychain with a random password, imports the Developer
ID identity from HALO_DEVELOPER_ID_P12_BASE64 and HALO_DEVELOPER_ID_P12_PASSWORD, and, when HALO_NOTARY_KEY_P8,
HALO_NOTARY_KEY_ID and HALO_NOTARY_ISSUER_ID are set, stores the notary profile `halo-release` in the same
keychain. Secrets come only from the environment and never reach stdout or a file that outlives the import; the
PKCS#12 password is an argument to `security import` on the disposable runner, as that tool has no other channel.
`delete <dir>` removes the keychain from the user search list and deletes it with its directory; it is idempotent
and the workflow runs it with `if: always()`. `--search-list` (CI only) appends the keychain to the user search
list so codesign finds the identity; `--no-validate` (fixtures only) stores the notary profile without contacting
Apple. Nothing here touches the login keychain.
"""

import base64
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys

SECURITY = "/usr/bin/security"
KEYCHAIN = "release.keychain-db"
NOTARY_PROFILE = "halo-release"
IDENTITY_ENV = ("HALO_DEVELOPER_ID_P12_BASE64", "HALO_DEVELOPER_ID_P12_PASSWORD")
NOTARY_ENV = ("HALO_NOTARY_KEY_P8", "HALO_NOTARY_KEY_ID", "HALO_NOTARY_ISSUER_ID")


def run(*command):
    # Output is discarded: security and notarytool can echo item attributes.
    subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def write_private(path, data):
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "wb") as handle:
        handle.write(data)


def search_list():
    output = subprocess.check_output([SECURITY, "list-keychains", "-d", "user"], text=True)
    return [line.strip().strip('"') for line in output.splitlines() if line.strip()]


def identity_count(keychain):
    output = subprocess.check_output([SECURITY, "find-identity", "-p", "codesigning", str(keychain)], text=True)
    # The first block lists every matching identity, valid or not; count its numbered rows.
    block = output.split("Valid identities only", 1)[0]
    return len(re.findall(r"^\s*\d+\) ", block, re.MULTILINE))


def create(directory, environ, add_to_search_list=False, validate=True):
    missing = [name for name in IDENTITY_ENV if not environ.get(name)]
    if missing:
        raise ValueError("missing " + ", ".join(missing))
    notary = [environ.get(name, "") for name in NOTARY_ENV]
    if any(notary) and not all(notary):
        raise ValueError("set all of " + ", ".join(NOTARY_ENV) + " or none")
    try:
        p12 = base64.b64decode(environ[IDENTITY_ENV[0]], validate=True)
    except ValueError:
        raise ValueError(f"{IDENTITY_ENV[0]} is not base64") from None
    directory.mkdir(mode=0o700)
    keychain = directory / KEYCHAIN
    try:
        password = secrets.token_hex(32)
        run(SECURITY, "create-keychain", "-p", password, str(keychain))
        run(SECURITY, "set-keychain-settings", "-lut", "21600", str(keychain))
        run(SECURITY, "unlock-keychain", "-p", password, str(keychain))
        bundle = directory / "identity.p12"
        write_private(bundle, p12)
        try:
            run(SECURITY, "import", str(bundle), "-k", str(keychain), "-f", "pkcs12",
                "-P", environ[IDENTITY_ENV[1]], "-T", "/usr/bin/codesign")
        except subprocess.CalledProcessError:
            raise ValueError("the signing identity did not import") from None
        finally:
            bundle.unlink()
        run(SECURITY, "set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", password, str(keychain))
        if identity_count(keychain) != 1:
            raise ValueError("expected exactly one code signing identity")
        if all(notary):
            key = directory / "notary.p8"
            write_private(key, notary[0].encode())
            try:
                run("/usr/bin/xcrun", "notarytool", "store-credentials", NOTARY_PROFILE, "--key", str(key),
                    "--key-id", notary[1], "--issuer", notary[2], "--keychain", str(keychain),
                    "--validate" if validate else "--no-validate")
            except subprocess.CalledProcessError:
                raise ValueError("the notary profile was not stored") from None
            finally:
                key.unlink()
        if add_to_search_list:
            run(SECURITY, "list-keychains", "-d", "user", "-s", *search_list(), str(keychain))
    except BaseException:
        delete(directory)
        raise
    return keychain


def delete(directory):
    keychain = directory / KEYCHAIN
    try:
        listed = search_list()
    except (OSError, subprocess.CalledProcessError):
        listed = []
    kept = [path for path in listed if Path(path) != keychain and Path(path).resolve() != keychain.resolve()]
    if kept != listed:
        run(SECURITY, "list-keychains", "-d", "user", "-s", *kept)
    if keychain.exists():
        subprocess.run([SECURITY, "delete-keychain", str(keychain)], check=False,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    shutil.rmtree(directory, ignore_errors=True)


def main(arguments):
    flags = {argument for argument in arguments if argument.startswith("--")}
    positional = [argument for argument in arguments if not argument.startswith("--")]
    if len(positional) != 2 or positional[0] not in {"create", "delete"} or \
            not flags <= {"--search-list", "--no-validate"}:
        print("usage: release_keychain.py create|delete <dir> [--search-list] [--no-validate]", file=sys.stderr)
        return 2
    directory = Path(positional[1])
    if positional[0] == "delete":
        delete(directory)
        return 0
    try:
        create(directory, os.environ, "--search-list" in flags, "--no-validate" not in flags)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"release-keychain: {error}", file=sys.stderr)
        return 1
    print(f"keychain={directory / KEYCHAIN} notary_profile={NOTARY_PROFILE if os.environ.get(NOTARY_ENV[0]) else ''}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
