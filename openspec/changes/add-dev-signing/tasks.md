# Tasks: add-dev-signing

Conventions for every task:
- Run commands from the repo root: `cd "$(git rev-parse --show-toplevel)"`. The branch is `feature/add-dev-signing`. Never switch branches, push, rebase or stash, and never use `git add -A` or `git add .`. Commits happen only when the lead asks: stage explicit paths, use Conventional Commits, and end the message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never touch `.claude/settings.local.json`.
- Build, smoke and test only through `make`. Never call `xcodebuild` directly, and never use `swift build` or `swift test` for anything that imports MLX. DerivedData stays in `build/`. Run Python as `/usr/bin/python3 -I`.
- **References:** decisions D1 to D11, risks K1 to K10 and open questions in `design.md`; requirements in `specs/dev-signing/spec.md`, `specs/build-system/spec.md`, `specs/xpc-services/spec.md` and `specs/model-store/spec.md`.
- **Keychain safety:**
  - Never modify the login keychain's contents, the default keychain or trust settings.
  - Never run `security add-trusted-cert`, `security default-keychain -s`, `security delete-keychain` on any keychain other than one this change created, or `tccutil`.
  - Never print or log the keychain password.
  - Every command that changes the user keychain search list prints the list before and after.
- **No network** in any task. No TCC prompt is triggered in any task.
- **Shell helpers.** Paste these into each shell that runs a task:
  ```sh
  APP=build/DerivedData/Build/Products/Debug/Halo.app
  SP="$APP/Contents/XPCServices/HaloSpeech.xpc"; LL="$APP/Contents/XPCServices/HaloLLM.xpc"
  KCDIR="$HOME/Library/Developer/HaloDevSigning"; KC="$KCDIR/halo-dev.keychain-db"
  BASE=build/dev-signing   # baselines only, never secrets
  LIST() { security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"$//'; }
  DR() { codesign -d -r- "$1" 2>&1 | sed -n 's/^designated => //p'; }
  CDH() { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
  LOG() { log show --start "$T0" --style compact --predicate 'subsystem == "io.github.camkeith.halo"'; }
  QUIT() { osascript -e 'quit app id "io.github.camkeith.halo.dev"' 2>/dev/null || pkill -x Halo; sleep 2; }
  ```
  Before each app launch, set `T0=$(date '+%Y-%m-%d %H:%M:%S')`. After each check, run `QUIT`.
- A `make test` verify counts only if `xcrun xcresulttool get test-results summary --path build/Test.xcresult` shows `"result" : "Passed"` and `"failedTests" : 0`.
- Each task that records something in `design.md` adds one dated line under "Records", naming the task.
- No em dashes anywhere: code, comments, docs or commit messages.

## 1. Preflight and baselines

- [x] 1.1 Baseline build. Verify:
  - `git branch --show-current` prints `feature/add-dev-signing`.
  - `git status --short` lists nothing outside `openspec/changes/add-dev-signing/`.
  - `make bootstrap && make build && make smoke` exits 0, and the smoke output has no `FAIL` line.
- [x] 1.2 Record the keychain and tool baselines (D2, K2). Run:
  - `mkdir -p $BASE`
  - `LIST > $BASE/list-before.txt`
  - `security default-keychain -d user > $BASE/default-before.txt`
  - `security find-identity -p codesigning "$HOME/Library/Keychains/login.keychain-db" > $BASE/login-identities-before.txt`
  - `security find-certificate -a -Z "$HOME/Library/Keychains/login.keychain-db" | grep -c '^SHA-1' > $BASE/login-certs-before.txt`
  - `/usr/bin/openssl version; xcodebuild -version | head -1; sw_vers -buildVersion`

  Verify:
  - `$BASE/list-before.txt` is not empty and contains `login.keychain-db`.
  - `test ! -e "$KCDIR"` succeeds; if the folder exists, stop and report to the lead.
  - `/usr/bin/openssl version` prints `LibreSSL 3.3.6`; if it prints something else, record the value under design.md "Dependency pins" and continue only if task 2.2 passes.
  - Record the three versions under "Records".

## 2. The dev-signing script

- [x] 2.1 Add `Scripts/dev-signing.sh` (D2, D3), executable, Bash, `set -euo pipefail`, with a header comment naming design.md D3 and the usage line `Scripts/dev-signing.sh install|remove|identity <Debug|Release>`.
  - **Folder:** `${HALO_DEV_SIGNING_DIR:-$HOME/Library/Developer/HaloDevSigning}`. The keychain is `halo-dev.keychain-db` and the password file is `keychain-password`.
  - **`install`, `remove` and `identity`** exactly as D3 describes, including:
    - the search-list parse into an array;
    - the refusal to write an empty list;
    - the read-back check after the update;
    - the before and after printouts (`keychain search list before:` and `keychain search list after:`).
  - **Certificate generation:** only `/usr/bin/openssl`, with no `-legacy`. Use `req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650` with an inline config that sets CN `Halo Local Development`, `keyUsage=critical,digitalSignature`, `extendedKeyUsage=critical,codeSigning` and `basicConstraints=critical,CA:false`, then `pkcs12 -export` with a random export password. Everything happens inside a `mktemp -d` folder with `umask 077`, removed by a `trap ... EXIT`.
  - **Import and key access:** `security import <p12> -k <kc> -P <pw> -T /usr/bin/codesign`, then `security set-key-partition-list -S apple-tool:,apple: -s -k <kcpw> <kc>`, with its output sent to `/dev/null`.
  - **SHA-1:** read from `security find-identity -p codesigning <kc>` (the 40-hex column of the line naming `Halo Local Development`).
  - **`check-list <before file> <after file> <keychain path>`:** the D3 step 4 comparison as one function, which `install` also uses on the live lists. It touches no keychain.
  - **Output:** diagnostics go to stderr; only `identity` writes to stdout, and it writes only the hash. Unknown subcommands print the usage and exit 2.

  Verify:
  - `bash -n Scripts/dev-signing.sh` exits 0.
  - `test -x Scripts/dev-signing.sh` succeeds.
  - `Scripts/dev-signing.sh; echo "exit=$?"` prints the usage and `exit=2`.
  - `HALO_DEV_SIGNING_DIR=/nonexistent/halo Scripts/dev-signing.sh identity Debug; echo "exit=$?"` prints only `exit=0`.
  - `Scripts/dev-signing.sh identity Release; echo "exit=$?"` prints only `exit=0`.
  - `grep -nE 'add-trusted-cert|default-keychain -s|login-keychain|set -x|--deep' Scripts/dev-signing.sh` prints nothing.
  - `grep -n 'tccutil' Scripts/dev-signing.sh | grep -v echo` prints nothing (the only mention is inside the removal note's text).
  - `grep -c '/usr/bin/openssl' Scripts/dev-signing.sh` is at least 1, and `grep -nE '(^|[^/])openssl ' Scripts/dev-signing.sh | grep -v '/usr/bin/openssl'` prints nothing.
  - **Read-back check (spec "Read-back check fails", K2).** With `C=$(mktemp -d)`, `printf '/a\n/b\n' > "$C/before"` and `K=/k.keychain-db`:
    - `printf '/a\n/b\n/k.keychain-db\n' > "$C/ok"`; `Scripts/dev-signing.sh check-list "$C/before" "$C/ok" "$K"; echo "exit=$?"` prints `exit=0`.
    - Dropped entry: `printf '/a\n/k.keychain-db\n' > "$C/drop"`; the same call with `"$C/drop"` prints `exit=1` and stderr names `/b`.
    - Duplicate: `printf '/a\n/b\n/k.keychain-db\n/k.keychain-db\n' > "$C/dup"`; prints `exit=1` and stderr names the keychain.
    - Reordered: `printf '/b\n/a\n/k.keychain-db\n' > "$C/order"`; prints `exit=1`.
    - Then `rm -rf "$C"`.
- [x] 2.2 Exercise the script on a scratch identity, then remove it (D3, K2, K8). Run `S="$(cd "$(mktemp -d)" && pwd -P)/sign"` and use `HALO_DEV_SIGNING_DIR="$S"` for every call in this task. Verify, in order:
  - (a) **Install.** `HALO_DEV_SIGNING_DIR="$S" Scripts/dev-signing.sh install 2> $BASE/scratch-install.log` exits 0, and the log has both list headers.
    - `grep -cE '^Halo development identity: [0-9A-F]{40} \(Halo Local Development\)$' $BASE/scratch-install.log` prints `1`.
    - `diff <(LIST) <(cat $BASE/list-before.txt; echo "$S/halo-dev.keychain-db")` prints nothing.
    - `stat -f %Lp "$S"` prints `700`, and `stat -f %Lp "$S/keychain-password"` prints `600`.
    - `wc -c < "$S/keychain-password"` prints `64`.
  - (b) **Identity.** `H=$(HALO_DEV_SIGNING_DIR="$S" Scripts/dev-signing.sh identity Debug)` matches `^[0-9A-F]{40}$`.
    - `HALO_DEV_SIGNING_DIR="$S" Scripts/dev-signing.sh identity Release` prints nothing.
    - `security find-identity -p codesigning "$S/halo-dev.keychain-db"` lists `$H "Halo Local Development"`.
  - (c) **Idempotence.** A second `install` exits 0 and prints the same `$H`, and `LIST | grep -cxF "$S/halo-dev.keychain-db"` prints `1`.
  - (d) **Signing works.** `cp /usr/bin/true "$S.t" && codesign -f -s "$H" -i io.github.camkeith.halo.devsigning.probe -o runtime "$S.t"` exits 0. The explicit `-i` matters: without it codesign derives the identifier from the file name (measured: an ad hoc re-sign of a copy named `sign.t` gave `sign-<hash>`), not `true`.
    - `DR "$S.t"` prints `identifier "io.github.camkeith.halo.devsigning.probe" and certificate leaf = H"<$H in lowercase>"`.
    - `codesign -v "$S.t"` exits 0.
  - (e) **Locked keychain.** `security lock-keychain "$S/halo-dev.keychain-db"`, then `identity Debug` prints `$H` and `codesign -f -s "$H" -i io.github.camkeith.halo.devsigning.probe -o runtime "$S.t"` exits 0 with no prompt.
  - (f) **Missing password file.** `mv "$S/keychain-password" "$S.pw"`.
    - `identity Debug; echo "exit=$?"` prints `exit=1`, and stderr contains `make dev-signing`.
    - `install 2> $BASE/scratch-nopw.log; echo "exit=$?"` prints `exit=1`. In the log, `grep -c 'make dev-signing-remove'` prints at least `1`, `grep -E 'make dev-signing-remove.*make dev-signing([^-]|$)'` matches (remove first, then install), and `grep -c 'TCC'` prints at least `1`.
    - `mv "$S.pw" "$S/keychain-password"`.
  - (g) **Keychain dropped from the search list.** Build `B` with `B=(); while IFS= read -r l; do B+=("$l"); done < $BASE/list-before.txt`, print `LIST`, run `security list-keychains -d user -s "${B[@]}"` and print `LIST` again.
    - `identity Debug; echo "exit=$?"` prints `exit=1`, and stderr contains `make dev-signing`.
    - `install` repairs it: `identity Debug` prints `$H` again.
  - (h) **Login and default keychains untouched.** `diff <(security default-keychain -d user) $BASE/default-before.txt` and `diff <(security find-identity -p codesigning "$HOME/Library/Keychains/login.keychain-db") $BASE/login-identities-before.txt` print nothing.
  - (i) **Remove.** `HALO_DEV_SIGNING_DIR="$S" Scripts/dev-signing.sh remove` exits 0.
    - `diff <(LIST) $BASE/list-before.txt` prints nothing.
    - `test ! -e "$S"` succeeds.
    - A second `remove` prints `no Halo development identity installed` and exits 0.
  - (j) **Cleanup and no leftovers.** `rm -f "$S.t"`.
    - `ls "$(dirname "$S")"` lists no `.p12`, `.pem` or key files.
    - `git status --short` lists nothing new outside `openspec/changes/add-dev-signing/` and `Scripts/dev-signing.sh`.

## 3. Build wiring, Debug ids and the smoke check

- [x] 3.1 Makefile (D3, D4, D8):
  - Add the targets `dev-signing` (runs `Scripts/dev-signing.sh install`) and `dev-signing-remove` (runs `Scripts/dev-signing.sh remove`) to `.PHONY`, with a one-line comment naming design.md D3.
  - Change `build` and `test` to the D4 recipe: `identity=$$(Scripts/dev-signing.sh identity $(CONFIG)) || exit 1`, then echo `signing: <hash or ad hoc>`, then `set -x` and the existing `xcodebuild` command plus `$${identity:+CODE_SIGN_IDENTITY=$$identity CODE_SIGN_STYLE=Manual}` (the style setting was added in task 5.1, see design.md D4). `test` keeps `rm -rf build/Test.xcresult` and `-resultBundlePath build/Test.xcresult`.
  - Change `smoke` to `Scripts/smoke-check.sh $(APP) $(CONFIG)`.

  Verify:
  - `make -n dev-signing dev-signing-remove` exits 0.
  - `make -n build | grep -c 'dev-signing.sh identity Debug'` prints `1`.
  - `make -n test | grep -c 'dev-signing.sh identity Debug'` prints `1`.
  - `make -n build CONFIG=Release | grep -c 'dev-signing.sh identity Release'` prints `1`.
  - `make -n smoke | grep -c 'smoke-check.sh .* Debug'` prints `1`.
- [x] 3.2 Debug bundle ids (D5). In `project.yml`, under `settings.configs.Debug` (create it next to the existing `Release` entry), add `HALO_BUNDLE_ID: io.github.camkeith.halo.dev` with a comment citing synthesis section 10 row 2 and design.md D5. Leave the base `HALO_BUNDLE_ID` and every `CODE_SIGN_*` setting unchanged. Run `make generate`. Verify:
  - `make build 2>&1 | tee build/dev-signing-3.2.log | tail -1` shows success, and `grep -c '^signing: ad hoc' build/dev-signing-3.2.log` prints `1` (no identity yet).
  - `for b in "$APP" "$SP" "$LL"; do plutil -extract CFBundleIdentifier raw "$b/Contents/Info.plist"; done` prints `io.github.camkeith.halo.dev`, `io.github.camkeith.halo.dev.speech` and `io.github.camkeith.halo.dev.llm`.
  - `git diff project.yml` shows only the added Debug block.
- [x] 3.3 Smoke check (D8). In `Scripts/smoke-check.sh`:
  - **Usage:** require a second argument `Debug` or `Release` (otherwise print the usage and exit 2), and update the header comment and usage line.
  - **Check 2:** expect `io.github.camkeith.halo.dev` in Debug and `io.github.camkeith.halo` in Release, each with `.speech` and `.llm`.
  - **Check 13, `signing-identity`:** as D8 specifies. The signer is `adhoc` (from `codesign -dv` printing `Signature=adhoc`), else the lowercased 40-hex leaf from `codesign -d -r-`, else `unknown`. Problems are reported by bundle basename: unknown signer, differing signers, a non-adhoc signer in Release, and a non-adhoc DR not equal to `identifier "<CFBundleIdentifier>" and certificate leaf = H"<leaf>"`.

  Verify:
  - `make smoke` (on the 3.2 ad hoc product) prints `ok 2 bundle-ids-and-versions` and `ok 13 signing-identity` and no `FAIL`.
  - `Scripts/smoke-check.sh "$APP"; echo "exit=$?"` prints the usage and `exit=2`.
  - `Scripts/smoke-check.sh "$APP" Release; echo "exit=$?"` prints `FAIL 2 bundle-ids-and-versions` and `exit=1`.
  - `bash -n Scripts/smoke-check.sh` exits 0.
- [x] 3.4 Full suite without the identity (D9: what CI sees). Verify:
  - `make lint` exits 0.
  - `make test 2>&1 | tee build/dev-signing-3.4.log` passes per the conventions, and `grep -c '^signing: ad hoc' build/dev-signing-3.4.log` prints `1`.
  - `make build && make smoke` exits 0 with no `FAIL` (rebuild after the test host).

## 4. Install the identity on this Mac (left installed)

- [x] 4.1 Run `make dev-signing > $BASE/install.log 2>&1; echo "exit=$?"; cat $BASE/install.log` for real (owner-authorized unattended setup; D1, D2). The log holds no secret (D3). Verify:
  - `exit=0`.
  - `grep -cE '^Halo development identity: [0-9A-F]{40} \(Halo Local Development\)$' $BASE/install.log` prints `1`.
  - The log shows `keychain search list before:` with exactly the lines of `$BASE/list-before.txt` and `keychain search list after:` with those lines plus `$KC` last.
  - `diff <(LIST) <(cat $BASE/list-before.txt; echo "$KC")` prints nothing.
  - `stat -f %Lp "$KCDIR"` prints `700`, and `stat -f %Lp "$KCDIR/keychain-password"` prints `600`.
  - `diff <(security default-keychain -d user) $BASE/default-before.txt` prints nothing.
  - `diff <(security find-identity -p codesigning "$HOME/Library/Keychains/login.keychain-db") $BASE/login-identities-before.txt` prints nothing.
  - `security find-certificate -a -Z "$HOME/Library/Keychains/login.keychain-db" | grep -c '^SHA-1'` equals the number in `$BASE/login-certs-before.txt`.
  - Record the identity's SHA-1 (public, not a secret), the folder and the before and after lists under "Records".
- [x] 4.2 Idempotence on the real identity. Verify:
  - A second `make dev-signing` prints the same SHA-1.
  - `LIST | grep -cxF "$KC"` prints `1`.
  - `Scripts/dev-signing.sh identity Debug` prints that SHA-1.
- [x] 4.3 Secrets stay out of the repository (D10). Verify:
  - `git status --short` shows no new path outside `openspec/changes/add-dev-signing/`, `Scripts/dev-signing.sh`, `Makefile`, `project.yml` and `Scripts/smoke-check.sh`.
  - `git grep -F -f "$KCDIR/keychain-password" -- . ; echo "exit=$?"` prints only `exit=1`.
  - `grep -rF -f "$KCDIR/keychain-password" build/ 2>/dev/null | wc -l` prints `0`.

## 5. Signed builds: stability, launch, library validation, tests

- [x] 5.1 Signed Debug build (D4). Run `make build 2>&1 | tee build/dev-signing-5.1.log`. Verify:
  - `grep -c "^signing: $(Scripts/dev-signing.sh identity Debug)" build/dev-signing-5.1.log` prints `1`.
  - For each of `"$APP" "$SP" "$LL"`, `DR` prints `identifier "<its id from 3.2>" and certificate leaf = H"<the SHA-1 in lowercase>"`.
  - `codesign -dv "$APP" 2>&1 | grep -E 'flags=.*runtime'` matches, and `codesign -dv "$APP" 2>&1 | grep -c 'TeamIdentifier=not set'` prints `1`.
  - `DR "$APP/Contents/MacOS/Halo.debug.dylib"` contains the same leaf.
  - `codesign --verify --strict --deep "$APP"` exits 0.
  - `make smoke` prints `ok 13 signing-identity` and no `FAIL`.
- [x] 5.2 Requirement stability across rebuilds (D11; spec "Rebuild after a source change keeps the requirement").
  1. Save build 1: `for b in "$APP" "$SP" "$LL"; do DR "$b"; done > $BASE/dr1.txt; CDH "$APP" > $BASE/cdh1.txt; shasum -a 256 "$APP/Contents/MacOS/Halo.debug.dylib" > $BASE/dylib1.txt`. Guard: `test -s $BASE/dr1.txt && head -1 $BASE/dr1.txt | grep -q 'certificate leaf = H'` succeeds; if not, stop (an empty requirement would make step 3 and 4 meaningless).
  2. Make a temporary code change: append `private func devSigningRebuildProbe() -> Int { 1 }` as the last line of `App/MainMenu.swift`, then run `make build`.
  3. Verify:
     - `for b in "$APP" "$SP" "$LL"; do DR "$b"; done | diff - $BASE/dr1.txt` prints nothing.
     - `[ "$(CDH "$APP")" != "$(cat $BASE/cdh1.txt)" ] && echo changed` prints `changed`.
     - `shasum -a 256 "$APP/Contents/MacOS/Halo.debug.dylib" | diff -q - $BASE/dylib1.txt` reports a difference.
     - `codesign --verify -R="$(head -1 $BASE/dr1.txt)" "$APP"` exits 0. No leading `=` inside the quotes: `-R="=<req>"` is a syntax error that exits 1 (D11).
  4. **Negative control:** run `HALO_DEV_SIGNING_DIR=/nonexistent/halo make build 2>&1 | grep -c '^signing: ad hoc'`; it prints `1`.
     - `codesign --verify -R="$(head -1 $BASE/dr1.txt)" "$APP" 2> $BASE/neg.err; echo "exit=$?"` prints exactly `exit=3`, and `grep -c 'failed to satisfy specified code requirement' $BASE/neg.err` prints `1`. Exit 1 (a requirement syntax error) fails this check.
     - `make smoke` still passes (all ad hoc).
  5. Restore: `git restore App/MainMenu.swift && make build`.
     - `for b in "$APP" "$SP" "$LL"; do DR "$b"; done | diff - $BASE/dr1.txt` prints nothing.
     - `git status --short App` prints nothing.
  6. Record both cdhashes (build 1 and build 2) and the DR line under "Records".
- [x] 5.3 Launch, pings and Ultra from the store (D5, D6, D7). Make sure the 5.2 product is current (`make build`) and Halo is not running (`pgrep -x Halo` prints nothing).
  1. **First launch.** Set `T0`, run `open "$APP"`, and wait up to 120 s for `LOG | grep 'model ultra id=parakeet-ultra-coreml state=ready'`. Verify:
     - `LOG | grep -c 'ping ok service=speech'` and `LOG | grep -c 'ping ok service=llm'` each print at least `1`, and `LOG | grep -c 'ping failed'` prints `0`.
     - `LOG` shows the models line `parakeet-ultra-coreml ready` (the store verified at launch) and the speech line for Ultra going `loading` then `ready`.
     - `test -d "$HOME/Library/Caches/io.github.camkeith.halo.dev.speech/com.apple.e5rt.e5bundlecache"` succeeds.
     - `test ! -e "$HOME/Library/Application Support/io.github.camkeith.halo.dev"` succeeds.
     - `test -d "$HOME/Library/Application Support/io.github.camkeith.halo/Models/FluidInference/parakeet-ultra-coreml@95eaa59a39d4394f047a4dc5cce480388a60d1b6"` succeeds.
     - `log show --start "$T0" --predicate 'eventMessage CONTAINS "different Team IDs"' | grep -c 'Team IDs'` prints `0`.
     - Record the Ultra load milliseconds (expected `compile`, about 10 to 60 s, the first load under the `.dev.speech` id).
     - Then `QUIT`.
  2. **Second launch.** Repeat the launch, record the Ultra load milliseconds (expected under 1,000 ms), and `QUIT`.
  3. **Transcription.** `D=$(mktemp -d); /usr/bin/say -o "$D/u.wav" --file-format=WAVE --data-format=LEF32@16000 "The quick brown fox jumps over the lazy dog."`. Set `T0`, run `open "$APP" --args -HaloTranscribeFile "$D/u.wav"`, and wait up to 120 s for `$D/u.wav.txt`. Verify:
     - `grep -ci 'quick brown fox' "$D/u.wav.txt"` prints `1`.
     - `LOG | grep 'endOfSpeechToText' | grep -c 'engine=ultra'` prints at least `1`.
     - Then `QUIT; rm -rf "$D"`.
  4. **If a service fails** to launch with "different Team IDs" in the log, do not add entitlements: record it under design.md D7 and stop for the lead (D7 last paragraph). Record the load times and the result under "Records".
- [x] 5.4 Library validation measured on Halo (D7; spec "Exception removed").
  1. `make build BUILD_SETTINGS="CODE_SIGN_ENTITLEMENTS=$PWD/App/Halo.entitlements"`. The path must be absolute: a relative command-line value reaches the package resource bundle targets too and resolves against each package's folder (found in this task, see "Records").
  2. Verify that `codesign -d --entitlements - "$APP" 2>&1 | grep -c disable-library-validation` prints `0`.
  3. Run `("$APP/Contents/MacOS/Halo" > build/dev-signing-lv.log 2>&1 & echo $! > build/dev-signing-lv.pid); sleep 5; kill "$(cat build/dev-signing-lv.pid)" 2>/dev/null; true`.
  4. Expected: `grep -c 'different Team IDs' build/dev-signing-lv.log` is at least `1`, naming `Halo.debug.dylib`.
  5. Restore with `make build`. Verify that `codesign -d --entitlements - "$APP" 2>&1 | grep -c disable-library-validation` prints `1` and `make smoke` passes.
  6. Record the dyld line under "Records". If the app unexpectedly launched without the entitlement, record that too, keep the entitlement (the hosted tests need it, add-app-scaffold D10) and note it under open question 2.
- [x] 5.5 Hosted tests with the identity. Run `make test 2>&1 | tee build/dev-signing-5.5.log`. Verify:
  - It passes per the conventions, and `grep -c '^signing: ' build/dev-signing-5.5.log` prints `1` and names the SHA-1.
  - `xcrun xcresulttool get test-results tests --path build/Test.xcresult | grep -c ServicePingTests` is greater than `0`.
  - `codesign -d -r- build/DerivedData/Build/Products/Debug/Halo.app/Contents/PlugIns/HaloAppTests.xctest 2>&1 | grep -c 'certificate leaf'` prints `1`.
  - Then `make build && make smoke` exits 0 with no `FAIL` (plain product again).
- [x] 5.6 Smoke negative on a copy (spec "Mixed signers").
  1. `T=$(mktemp -d); ditto "$APP" "$T/Halo.app"; codesign -f -s - -o runtime --preserve-metadata=identifier,entitlements,flags "$T/Halo.app/Contents/XPCServices/HaloLLM.xpc"`.
  2. Verify that `Scripts/smoke-check.sh "$T/Halo.app" Debug; echo "exit=$?"` prints a `FAIL 13 signing-identity` line naming `HaloLLM.xpc` and `exit=1`.
  3. Then `rm -rf "$T"`. The real product is untouched: `make smoke` passes.
- [x] 5.7 Release stays ad hoc (spec "Release on the dev Mac"). Run `make build CONFIG=Release 2>&1 | tee build/dev-signing-5.7.log` (it compiles every package; wait for it). Verify:
  - `grep -c '^signing: ad hoc' build/dev-signing-5.7.log` prints `1`.
  - `make smoke CONFIG=Release` prints `ok 2 bundle-ids-and-versions` and `ok 13 signing-identity` and no `FAIL`.
  - For each Release bundle (`R=build/DerivedData/Build/Products/Release/Halo.app` plus its two services), `codesign -dv` prints `Signature=adhoc`.
  - `codesign -d --entitlements - "$R" 2>&1 | grep -c disable-library-validation` prints `0`.

- [x] 5.8 Fail-closed and unlock through `make` (spec "A broken identity fails the build" and "Locked keychain after a restart"). Needs only the identity from 4.1.
  1. **Broken identity.** `S2=$(mktemp -d); : > "$S2/halo-dev.keychain-db"`. This touches no real keychain: the script stops at the missing password file.
     - `HALO_DEV_SIGNING_DIR="$S2" make build > build/dev-signing-broken.log 2>&1; echo "exit=$?"` prints a non-zero exit. `grep -c 'make dev-signing' build/dev-signing-broken.log` is at least `1`, and `grep -cE '^signing:|xcodebuild build' build/dev-signing-broken.log` prints `0`.
     - `HALO_DEV_SIGNING_DIR="$S2" make test > build/dev-signing-broken-test.log 2>&1; echo "exit=$?"` prints a non-zero exit. `grep -c 'make dev-signing' build/dev-signing-broken-test.log` is at least `1`, and `grep -cE '^signing:|xcodebuild (build-for-testing|test)' build/dev-signing-broken-test.log` prints `0`.
     - Then `rm -rf "$S2"`.
  2. **Locked real keychain.** `security lock-keychain "$KC"`, then `make build > build/dev-signing-locked.log 2>&1; echo "exit=$?"` prints `exit=0` with no prompt.
     - `grep -c "^signing: $(Scripts/dev-signing.sh identity Debug)" build/dev-signing-locked.log` prints `1`.
     - `DR "$APP"` contains `certificate leaf = H"` with the 4.1 SHA-1 in lowercase.
     - `make smoke` passes.

## 6. Synthesis and documentation

- [ ] 6.1 Synthesis (D1). In `docs/research/00-synthesis.md`:
  - **Row 2 gate:** in section 10, replace row 2's gate cell `Apple Development certificate (free or paid account)` with `none: self-signed local identity (lead decision 2026-12-02, add-dev-signing design.md D1)`.
  - **R1:** in the consequence cell, replace `stable TCC` with `stable TCC for shipped builds`, and append `; Debug builds use a self-signed identity (add-dev-signing)` to its mitigation cell.
  - **Executive summary item 9:** replace `stable TCC grants` with `stable TCC grants for shipped builds`.

  Verify:
  - `grep -c 'Apple Development certificate (free or paid account)' docs/research/00-synthesis.md` prints `0`.
  - `grep -c 'self-signed local identity (lead decision 2026-12-02' docs/research/00-synthesis.md` prints `1`.
  - `grep -c 'stable TCC for shipped builds' docs/research/00-synthesis.md` prints `1`.
  - `git diff --stat docs/research/00-synthesis.md` shows 3 changed lines.
- [ ] 6.2 README.md (documentation rule).
  - **"Build from source":** after `make bootstrap`, add the optional but recommended step `make dev-signing`. Explain that it creates a local self-signed signing identity in its own keychain under `~/Library/Developer/HaloDevSigning/` (no Apple account, no admin rights), adds that keychain to the keychain search list, and signs Debug builds with it so macOS privacy permissions survive rebuilds; that without it builds are signed ad hoc; and that `make dev-signing-remove` undoes it.
  - **Debug app identity:** Debug builds identify as `io.github.camkeith.halo.dev` and Release as `io.github.camkeith.halo`. Build and run through `make`, because Xcode GUI builds sign ad hoc. The first Debug launch after this change recompiles the speech model once. The old cache folder `~/Library/Caches/io.github.camkeith.halo.speech` may be deleted. Certificate expiry (2036) and recreation reset Debug permissions once.
  - **"Other targets" table:** add rows for `make dev-signing` and `make dev-signing-remove`.
  - **Signing sentence:** replace `Builds from source are signed ad hoc for now.` with a sentence saying Debug builds use the local identity when `make dev-signing` has run, everything else is ad hoc until `add-release-pipeline`.

  Verify:
  - `grep -c -E 'make dev-signing(-remove)?' README.md` prints at least `3`.
  - `grep -c 'io.github.camkeith.halo.dev' README.md` prints at least `1`.
  - `make docs-check` prints `ok docs-check`.
- [ ] 6.3 CLAUDE.md.
  - **Section 2:** add an `**Exists:**` line for `openspec/changes/add-dev-signing`: the local self-signed Debug signing identity (`make dev-signing`), Debug bundle ids `io.github.camkeith.halo.dev` (`.speech`, `.llm`), the Debug-only library-validation exception kept, and smoke check 13.
  - **Section 3, "Processes" row:** state that the Release XPC ids are permanent and Debug uses `.dev` ids with their own Core ML cache.
  - **Section 3, "Distribution (planned)" row:** add "Exists: Debug builds signed with a local self-signed identity when `make dev-signing` has run; Release ad hoc until `add-release-pipeline`".
  - **Section 4:** add `dev-signing` to the `Scripts/` line.
  - **Section 5 table:** add rows for `make dev-signing` and `make dev-signing-remove`, and the rule "Build and run Debug through `make`; Xcode GUI builds sign ad hoc and do not match TCC grants (add-dev-signing K1)".
  - **Section 4 dependency rules:** mention smoke check 13.

  Verify:
  - `grep -c 'add-dev-signing' CLAUDE.md` prints at least `2`.
  - `grep -c -E 'make dev-signing' CLAUDE.md` prints at least `2`.
  - `make docs-check` prints `ok docs-check`.
- [ ] 6.4 Package guides.
  - **`Packages/HaloCore/CLAUDE.md`:** the `ServiceKind` row says a Debug app derives `io.github.camkeith.halo.dev.speech` and `.dev.llm`. The `ModelStoreLocation` row says the root is spelled from `HaloLog.subsystem`, not the bundle id, so Debug (`.dev`) and Release share one store (add-dev-signing D6).
  - **`Packages/HaloML/CLAUDE.md` "Rules":** the `HaloSpeech` Core ML cache lives under the service's bundle id: `~/Library/Caches/io.github.camkeith.halo.dev.speech/` in Debug and `io.github.camkeith.halo.speech` in Release. The first Debug load after an id or OS change is a compile (add-dev-signing D6).

  Verify:
  - `grep -c 'halo.dev' Packages/HaloCore/CLAUDE.md Packages/HaloML/CLAUDE.md` prints at least `1` for each file.
  - `make docs-check` prints `ok docs-check`.
- [ ] 6.5 Records. Verify:
  - design.md "Records" has dated lines for tasks 1.2, 4.1, 5.2, 5.3 and 5.4.
  - `grep -c -F -f "$KCDIR/keychain-password" openspec/changes/add-dev-signing/design.md` prints `0`.

## 7. Final checks

- [ ] 7.1 Verify that `make lint && make build && make smoke && make test && make docs-check` exits 0, with:
  - the build log line `signing: <SHA-1>`;
  - no `FAIL` in the smoke output;
  - `make test` passing per the conventions.

  Then run `make build && make smoke` again so the plain product is current.
- [ ] 7.2 Verify the repository hygiene:
  - `openspec validate add-dev-signing --strict` exits 0.
  - `grep -rn "$(printf '\342\200\224')" openspec/changes/add-dev-signing Scripts/dev-signing.sh Scripts/smoke-check.sh Makefile project.yml README.md CLAUDE.md Packages/HaloCore/CLAUDE.md Packages/HaloML/CLAUDE.md docs/research/00-synthesis.md | wc -l` prints `0`.
  - `grep -rn 'dev-signing' .github/workflows | wc -l` prints `0`.
  - `git status --short` lists only the paths named in proposal.md "Impact" plus `openspec/changes/add-dev-signing/`.
- [ ] 7.3 The identity is left installed. Verify:
  - `LIST` prints the 1.2 baseline lines plus `$KC` last.
  - `Scripts/dev-signing.sh identity Debug` prints the SHA-1 recorded in 4.1.
  - Halo is not running (`pgrep -x Halo` prints nothing).

## Workflow follow-up

- **Commit and merge:** the lead commits with explicit paths (suggested: `feat: sign debug builds with a stable local identity`), opens a pull request into `develop` after an independent review, and archives the change after merge.
- **Archive order:** archive `add-dev-signing` only after `add-app-scaffold` and `add-model-store` are archived. Its MODIFIED deltas ("Signing posture", "Make is the command interface", "Two embedded services", "Debug install trigger") need those base requirements in `openspec/specs/`.
- **`add-permissions-onboarding`:** builds on the installed identity. Its first task grants one permission to the signed Debug build, rebuilds after a source change and checks that the grant still applies (open question 3, K11); if it does not, it stops for the Apple Development certificate fallback (open question 2). It also decides the Debug display name (open question 1).
- **`upgrade-toolchain-xcode-27`:** re-runs tasks 5.1 and 5.3 on Xcode 27.2 (K3).
