#!/usr/bin/env python3
"""Independent reader for VaultScaleAcceptanceTests' fresh, synthetic output only."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def require(condition, message):
    if not condition:
        raise ValueError(message)


def git(repo, *args, data=None):
    return subprocess.run(
        ["/usr/bin/git", "--git-dir=" + str(repo), *args],
        input=data, stdout=subprocess.PIPE, check=True,
    ).stdout


def inventory(repo):
    objects = set(git(repo, "cat-file", "--batch-all-objects", "--batch-check=%(objectname)").splitlines())
    reachable = {line.split()[0] for line in git(repo, "rev-list", "--objects", "HEAD").splitlines()}
    with subprocess.Popen(
        ["/usr/bin/git", "--git-dir=" + str(repo), "cat-file", "--batch-all-objects", "--batch"],
        stdout=subprocess.PIPE,
    ) as process:
        seen = set()
        forbidden = False
        for header in process.stdout:
            oid, kind, size = header.split()
            require(kind in (b"blob", b"tree", b"commit"), "unexpected Git object type")
            content = process.stdout.read(int(size))
            require(len(content) == int(size) and process.stdout.read(1) == b"\n", "truncated Git object")
            forbidden |= b"VaultPurgedSentinel" in content or b"VaultRedactedSentinel" in content
            seen.add(oid)
        require(process.wait() == 0 and seen == objects, "incomplete object scan")
    require(not forbidden, "forbidden content")
    require(objects == reachable, "stale objects")
    return objects


def negative_fixture(work):
    # Build one valid packed repository containing an unrelated, unreachable blob.
    stale = work / "negative.git"
    git(stale, "init", "--bare", "-q", "--initial-branch=main", str(stale))
    tree = git(stale, "mktree", data=b"").strip()
    commit = git(stale, "-c", "user.name=Fixture", "-c", "user.email=test@halo.invalid",
                 "commit-tree", tree, "-m", "fixture").strip()
    git(stale, "update-ref", "refs/heads/main", commit)
    extra = git(stale, "hash-object", "-w", "--stdin", data=b"stale").strip()
    git(stale, "pack-objects", str(stale / "objects/pack/pack"), data=b"\n".join([tree, commit, extra]) + b"\n")
    git(stale, "prune-packed")
    git(stale, "fsck", "--strict", "--full", "--no-dangling")
    try:
        inventory(stale)
    except ValueError as error:
        if str(error) == "stale objects":
            return
        raise
    raise ValueError("valid stale repository passed")


def expected(seed, count):
    """Compute every object ID from fixture identities and timestamps, without Halo's encoder."""
    ids = set()

    def oid(kind, data):
        value = hashlib.sha1(f"{kind} {len(data)}\0".encode() + data).digest()
        ids.add(value.hex().encode())
        return value

    changes = []
    for index, identity, timestamp in seed:
        changes.append((timestamp, index, identity, 0))
        for version in range(1, 5):
            changes.append((1800030000 + (version - 1) * count + index, index, identity, version))
    directories = {}
    files = {}
    parent = None
    for number, (stamp, i, identity, version) in enumerate(sorted(changes), 1):
        target = i // 100 * 100 + (i + 1) % 100
        body = f"---\nhalo-id: {identity}\n---\nvaultsearch {i} revision {version} [[N{target}]]\n".encode()
        path = f"Group{i // 1000}/Folder{i // 100}/N{i}.md"
        current = files[path] = oid("blob", body)
        mode = b"100644 "
        parts = path.split("/")
        while parts:
            name = parts.pop()
            entries = directories.setdefault(tuple(parts), {})
            entries[name] = mode + name.encode() + b"\0" + current
            current = oid("tree", b"".join(entries[key] for key in sorted(entries)))
            mode = b"40000 "
        who = f"Halo <history@halo.invalid> {stamp} +0000"
        text = f"tree {current.hex()}\n"
        if parent:
            text += f"parent {parent.hex()}\n"
        text += f"author {who}\ncommitter {who}\n\nRecorded version {number}\n"
        parent = oid("commit", text.encode())
    return ids, parent.hex().encode(), files


def blocks(repo):
    directory = repo / "objects/pack"
    entries = list(directory.iterdir())
    require(len(entries) == 2 and len({f.stem for f in entries}) == 1
            and {f.suffix for f in entries} == {".pack", ".idx"}, "expected exactly one matching pack/index pair")
    for file in entries:
        with file.open("rb") as stream:
            magic = b"PACK" if file.suffix == ".pack" else b"\xfftOc"
            require(stream.read(8) == magic + b"\0\0\0\2", "wrong Git file format")
    sizes = subprocess.check_output(["/usr/bin/du", "-k", *entries])
    return sum(int(line.split()[0]) for line in sizes.splitlines())


def verify(output, seed_file):
    start = time.monotonic()
    repo = output / "History.git"
    seed = [(int(i), identity, int(stamp)) for i, identity, stamp in
            (line.split() for line in seed_file.read_text().splitlines())]
    require(len(seed) == 10000 and {i for i, _, _ in seed} == set(range(10000)), "invalid seed")
    print("vault-acceptance", git(repo, "--version").decode().strip(), flush=True)
    actual = blocks(repo)
    require(list((repo / "objects").iterdir()) == [repo / "objects/pack"], "unexpected object storage")
    git(repo, "fsck", "--strict", "--full")
    objects = inventory(repo)
    wanted, head, files = expected(seed, len(seed))
    require(objects == wanted and git(repo, "rev-parse", "HEAD").strip() == head, "wrong retained projection")
    visible = {p.relative_to(output).as_posix() for p in output.rglob("*") if p.is_file() and repo not in p.parents}
    require(visible == files.keys(), "wrong current vault paths")
    with tempfile.TemporaryDirectory(dir=seed_file.parent) as directory:
        work = Path(directory)
        negative_fixture(work)
        clone = work / "clone"
        subprocess.run(["/usr/bin/git", "clone", "--quiet", "--no-local", repo, clone], check=True)
        require(repo.stat().st_dev == clone.stat().st_dev, "different comparison volumes")
        for path in files:
            require((clone / path).read_bytes() == (output / path).read_bytes(), "HEAD differs from vault")
        native = clone / ".git"
        git(native, "-c", "pack.writeReverseIndex=false", "repack", "-adF")
        require(inventory(native) == objects, "different comparator inventory")
        reference = blocks(native)
        print(f"vault-acceptance fsck=strict clone=no-local staleRejected=true notes={len(files)} "
              f"versions={len(seed)*5} objects={len(objects)} writerKiB={actual} gitKiB={reference} "
              f"ratio={actual/reference:.3f} verifySeconds={time.monotonic()-start:.2f}", flush=True)
        require(actual <= 2 * reference, "pack exceeds 2x Git")


if __name__ == "__main__":
    os.environ.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0")
    verify(Path(sys.argv[1]), Path(sys.argv[2]))
