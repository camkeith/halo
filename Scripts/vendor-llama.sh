#!/usr/bin/env bash
# Vendors a CPU-only, static llama.cpp source drop into Packages/HaloML/Vendor/LlamaCPU
# (add-dictation-cleanup design.md D6). Network: one shallow git clone of the pinned tag.
# The build never runs CMake; the reference configure here only tells us which sources,
# headers and defines upstream compiles for ggml-base, ggml-cpu, ggml and llama.
set -euo pipefail

TAG=b12887
COMMIT="${COMMIT:-e89795bf78b5642f851d208c18e80de01eabbc3a}"
DEST=Packages/HaloML/Vendor/LlamaCPU
CONFIGURE_FLAGS=(
    -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=OFF -DGGML_BLAS=OFF -DGGML_BACKEND_DL=OFF
    -DGGML_NATIVE=OFF -DGGML_CPU_KLEIDIAI=OFF -DGGML_OPENMP=OFF -DLLAMA_BUILD_TESTS=OFF
    -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_SERVER=OFF
    -DLLAMA_CURL=OFF -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
)

cd "$(git rev-parse --show-toplevel)"

if [ -x /opt/homebrew/bin/cmake ]; then
    CMAKE=/opt/homebrew/bin/cmake
elif command -v cmake >/dev/null 2>&1; then
    CMAKE="$(command -v cmake)"
else
    echo "vendor-llama: cmake not found (only this script needs it)" >&2
    exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
CLONE="$WORK/llama.cpp"
STAGE="$WORK/LlamaCPU"

git clone --quiet --depth 1 --branch "$TAG" https://github.com/ggml-org/llama.cpp "$CLONE" 2>/dev/null
HEAD="$(git -C "$CLONE" rev-parse HEAD)"
if [ "$HEAD" != "$COMMIT" ]; then
    echo "vendor-llama: tag $TAG is at $HEAD, expected $COMMIT; $DEST left unchanged" >&2
    exit 1
fi

"$CMAKE" -S "$CLONE" -B "$CLONE/build-ref" "${CONFIGURE_FLAGS[@]}" >/dev/null

/usr/bin/python3 -I - "$CLONE" "$STAGE" "$TAG" "$COMMIT" "${CONFIGURE_FLAGS[*]}" <<'PY'
import datetime
import json
import os
import re
import shlex
import shutil
import subprocess
import sys

clone, stage, tag, commit, configure = sys.argv[1:6]
clone = os.path.realpath(clone)
build = os.path.join(clone, "build-ref")
targets = {"ggml-base", "ggml-cpu", "ggml", "llama"}
dropped = re.compile(r"(_EXPORTS|^GGML_SHARED$|^GGML_BACKEND_SHARED$|^LLAMA_SHARED$)")


def rel(path):
    path = os.path.realpath(path)
    if not path.startswith(clone + os.sep):
        sys.exit(f"vendor-llama: {path} is outside the clone")
    return os.path.relpath(path, clone)


def header_deps(args, cwd, source):
    """Headers inside the clone that `source` includes, from clang -MM with its own flags."""
    flags, i = [], 0
    while i < len(args):
        if args[i] in ("-o", "-c"):
            i += 2
            continue
        flags.append(args[i])
        i += 1
    out = subprocess.run(flags + ["-MM", "-MF", "-", source], cwd=cwd,
                         capture_output=True, text=True, check=True).stdout
    deps = out.replace("\\\n", " ").split()[1:]
    return {os.path.realpath(os.path.join(cwd, d)) for d in deps} - {os.path.realpath(source)}


commands = json.load(open(os.path.join(build, "compile_commands.json")))
sources, headers, defines = set(), set(), set()
for entry in commands:
    match = re.search(r"CMakeFiles/([^/]+)\.dir/", entry["output"])
    if not match or match.group(1) not in targets:
        continue
    args = shlex.split(entry["command"])
    for arg in args:
        if arg.startswith("-D"):
            name = arg[2:].split("=", 1)[0]
            if not dropped.search(name):
                defines.add(arg[2:])
    path = os.path.realpath(os.path.join(entry["directory"], entry["file"]))
    files = [path]
    if re.search(r"unity_\d+_cxx\.cxx$", path):
        files = [os.path.realpath(p) for p in re.findall(r'#include "([^"]+)"', open(path).read())]
        if not files:
            sys.exit(f"vendor-llama: unity file {os.path.basename(path)} includes nothing")
    for source in files:
        sources.add(source)
        headers |= header_deps(args, entry["directory"], source)

models = sorted(f for f in os.listdir(os.path.join(clone, "src", "models")) if f.endswith(".cpp"))
missing = [m for m in models if os.path.join(clone, "src", "models", m) not in sources]
if missing:
    sys.exit(f"vendor-llama: unity expansion missed src/models: {missing}")
print(f"vendor-llama: upstream src/models/*.cpp count {len(models)}")

public_c = ["llama.h", "ggml.h", "ggml-cpu.h", "ggml-backend.h", "ggml-alloc.h", "ggml-opt.h", "gguf.h"]
public_cpp = ["llama-cpp.h", "ggml-cpp.h"]
upstream_public = {}
for name in public_c + public_cpp:
    for base in ("include", os.path.join("ggml", "include")):
        candidate = os.path.join(clone, base, name)
        if os.path.exists(candidate):
            upstream_public[name] = candidate
missing_public = [n for n in public_c + public_cpp if n not in upstream_public]
if missing_public:
    sys.exit(f"vendor-llama: public headers not found upstream: {missing_public}")

generated = {
    os.path.join(build, "ggml", "src", "ggml-version.h"): os.path.join("ggml", "src", "ggml-version.h"),
    os.path.join(build, "src", "llama-version.h"): os.path.join("src", "llama-version.h"),
}
allowed = ("include/", "ggml/include/", "ggml/src/", "src/")
plan = {}
for path in sorted(sources | headers):
    if path in generated:
        plan[path] = generated[path]
        continue
    if os.path.realpath(path) in {os.path.realpath(p) for p in upstream_public.values()}:
        continue
    r = rel(path)
    if r.startswith("build-ref/") or not r.startswith(allowed):
        sys.exit(f"vendor-llama: unexpected input {r}")
    plan[path] = r
for src, dst in generated.items():
    if src not in plan:
        sys.exit(f"vendor-llama: generated header {os.path.basename(src)} is not used")
    if not os.path.exists(src):
        sys.exit(f"vendor-llama: generated header {os.path.basename(src)} is missing")

os.makedirs(stage)
for src, dst in plan.items():
    os.makedirs(os.path.join(stage, os.path.dirname(dst)), exist_ok=True)
    shutil.copy2(src, os.path.join(stage, dst))
for name in public_c:
    os.makedirs(os.path.join(stage, "include"), exist_ok=True)
    shutil.copy2(upstream_public[name], os.path.join(stage, "include", name))
for name in public_cpp:
    os.makedirs(os.path.join(stage, "include-cpp"), exist_ok=True)
    shutil.copy2(upstream_public[name], os.path.join(stage, "include-cpp", name))
shutil.copy2(os.path.join(clone, "LICENSE"), os.path.join(stage, "LICENSE"))
with open(os.path.join(stage, "include", "module.modulemap"), "w") as f:
    f.write('module CLlama {\n    header "llama.h"\n    header "ggml-cpu.h"\n    export *\n}\n')

version = open(os.path.join(build, "ggml", "src", "ggml-version.h")).read()
ggml_version = re.search(r'#define GGML_VERSION\s+"([^"]+)"', version).group(1)
ggml_commit = re.search(r'#define GGML_COMMIT\s+"([^"]+)"', version).group(1)

source_list = sorted(dst for src, dst in plan.items() if src in sources)
for line in source_list + sorted(defines):
    if re.search(r"/tmp/|/var/folders/|unity_\d+_cxx", line):
        sys.exit(f"vendor-llama: refusing to record {line}")
today = datetime.date.today().isoformat()
with open(os.path.join(stage, "VENDOR.md"), "w") as f:
    f.write(f"""# LlamaCPU: vendored llama.cpp (CPU only, static)

Generated by `Scripts/vendor-llama.sh`; do not edit by hand. See add-dictation-cleanup design.md D6.

- Upstream: https://github.com/ggml-org/llama.cpp
- Tag: `{tag}`
- Commit: `{commit}`
- Vendored: {today}
- License: MIT (`LICENSE`)
- ggml version `{ggml_version}`, commit `{ggml_commit}` (from the generated `ggml-version.h`)

## Reference configure

Run only to read `compile_commands.json`; the build compiles the committed files and never runs CMake.

```
cmake -S llama.cpp -B build-ref {configure}
```

Targets read: `ggml-base`, `ggml-cpu`, `ggml`, `llama`. The `llama` target is a CMake unity build; each
generated unity file was expanded into the sources it includes, and no unity file is vendored.
Upstream `src/models/*.cpp` count: {len(models)}.

Public C headers moved to `include/`: {", ".join(f"`{n}`" for n in public_c)}.
C++ headers moved to `include-cpp/`: {", ".join(f"`{n}`" for n in public_cpp)}.
Generated headers: `ggml/src/ggml-version.h`, `src/llama-version.h`.

## Defines

The union of the per-target defines the reference configure records, for a static build. The
manifest also defines `GGML_VERSION="{ggml_version}"` and `GGML_COMMIT="{ggml_commit}"`, identical to the
generated header.

```
{chr(10).join(sorted(defines))}
```

## Sources ({len(source_list)})

```
{chr(10).join(source_list)}
```
""")
PY

if [ -f "$DEST/Package.swift" ]; then
    cp "$DEST/Package.swift" "$STAGE/Package.swift"
fi
mkdir -p "$(dirname "$DEST")"
rm -rf "$DEST"
mv "$STAGE" "$DEST"
echo "vendor-llama: wrote $DEST at $TAG ($COMMIT)"
