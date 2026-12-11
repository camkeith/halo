# Every developer and CI action is a make target (design.md D11).

XCODE_VERSION ?= $(shell cat .xcode-version)
PYTHON ?= /usr/bin/python3
XCODEGEN := .tools/xcodegen/bin/xcodegen
CONFIG ?= Debug
# Extra xcodebuild build settings, for example an optimized Debug build for latency measurement; CI never sets it.
BUILD_SETTINGS ?=
DERIVED := build/DerivedData
APP := $(DERIVED)/Build/Products/$(CONFIG)/Halo.app
# The signer of the last successful build or test of $(CONFIG): a SHA-1 or adhoc (add-dev-signing D4).
SIGNER_STAMP := $(DERIVED)/signer-$(CONFIG)

# GitHub Actions sets CI=true; nothing reads the index store there.
XCODEBUILD_FLAGS = -project Halo.xcodeproj -scheme Halo -configuration $(CONFIG) \
	-destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED) \
	-clonedSourcePackagesDirPath .spm -onlyUsePackageVersionsFromResolvedFile \
	$(if $(CI),COMPILER_INDEX_STORE_ENABLE=NO) $(BUILD_SETTINGS)

PBXPROJ := Halo.xcodeproj/project.pbxproj
# Packages without a Tests folder drop out of the list.
SWIFT_PATHS := $(wildcard App Services AppTests Packages/*/Sources Packages/*/Tests Packages/*/Package.swift)

# The website's origin with a trailing slash; make site-deploy passes the CloudFront domain (add-website D34).
SITE_URL ?= http://127.0.0.1:8787/
TERRAFORM_PINNED := .tools/terraform-1.17.2/terraform
TERRAFORM ?= $(TERRAFORM_PINNED)
# Astro runs from website/ with its telemetry off, never through npx (add-website D29).
ASTRO = ASTRO_TELEMETRY_DISABLED=1 SITE_URL=$(SITE_URL) node_modules/.bin/astro

.PHONY: bootstrap generate resolve build run clean test test-tsan test-core lint format design docs-check smoke \
	dev-signing dev-signing-remove snapshots catalog site site-build site-preview site-check site-deploy infra-check \
	g0 g0-check personalization-eval-data bench-data bench-golden bench bench-check bench-publish bench-latency

bootstrap:
	@actual="$$(xcodebuild -version | head -1)"; \
	if [ "$$actual" != "Xcode $(XCODE_VERSION)" ]; then \
		echo "error: expected Xcode $(XCODE_VERSION), found $$actual" >&2; \
		echo "Select that Xcode (xcode-select or DEVELOPER_DIR) or override: make bootstrap XCODE_VERSION=<version>" >&2; \
		exit 1; \
	fi
	@if ! xcodebuild -showComponent MetalToolchain 2>/dev/null | grep -q '^Status: installed$$'; then \
		echo "Installing the Metal Toolchain component"; \
		xcodebuild -downloadComponent MetalToolchain; \
	fi
	Scripts/install-xcodegen.sh
	@$(MAKE) --no-print-directory generate

generate:
	@test -x $(XCODEGEN) || { echo "error: $(XCODEGEN) not found; run make bootstrap" >&2; exit 1; }
	$(XCODEGEN) generate --spec project.yml
	@# XcodeGen types Halo.icon as wrapper.icon; Xcode 26 and actool know only folder.iconcomposer.icon (D2).
	sed -i '' 's/lastKnownFileType = wrapper.icon;/lastKnownFileType = folder.iconcomposer.icon;/' $(PBXPROJ)
	@if ! grep -q 'folder.iconcomposer.icon' $(PBXPROJ) || grep -q 'wrapper.icon' $(PBXPROJ); then \
		echo "error: $(PBXPROJ) must type Halo.icon as folder.iconcomposer.icon and contain no wrapper.icon" >&2; \
		exit 1; \
	fi

# Creates or updates the pins; every other xcodebuild call resolves only from Package.resolved.
resolve:
	xcodebuild -resolvePackageDependencies -project Halo.xcodeproj -scheme Halo \
		-derivedDataPath $(DERIVED) -clonedSourcePackagesDirPath .spm

# Debug signs with the local identity when `make dev-signing` has run, ad hoc otherwise (add-dev-signing D4).
# Xcode does not re-copy an embedded service whose only change is its signature, so a build whose
# signer differs from the last one removes the embedded services first.
build:
	@identity=$$(Scripts/dev-signing.sh identity $(CONFIG)) || exit 1; \
	echo "signing: $${identity:-ad hoc}"; \
	if [ "$$(cat $(SIGNER_STAMP) 2>/dev/null)" != "$${identity:-adhoc}" ]; then rm -rf $(APP)/Contents/XPCServices; fi; \
	set -x; xcodebuild build $(XCODEBUILD_FLAGS) $${identity:+CODE_SIGN_IDENTITY=$$identity CODE_SIGN_STYLE=Manual} \
		&& echo "$${identity:-adhoc}" > $(SIGNER_STAMP)

run: build
	open $(APP)

# Run on a plain `make build` product, before `make test` turns the app into a test host (D12).
smoke:
	Scripts/smoke-check.sh $(APP) $(CONFIG)

# Keeps .spm and .tools.
clean:
	rm -rf build

# The capture tests are skipped on CI runners (fix-main-window-chrome D8).
test:
	@identity=$$(Scripts/dev-signing.sh identity $(CONFIG)) || exit 1; \
	echo "signing: $${identity:-ad hoc}"; \
	if [ "$$(cat $(SIGNER_STAMP) 2>/dev/null)" != "$${identity:-adhoc}" ]; then rm -rf $(APP)/Contents/XPCServices; fi; \
	set -x; rm -rf build/Test.xcresult; \
	$(if $(CI),TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 TEST_RUNNER_HALO_TIMING_SLACK=1000 )xcodebuild test $(XCODEBUILD_FLAGS) -resultBundlePath build/Test.xcresult $${identity:+CODE_SIGN_IDENTITY=$$identity CODE_SIGN_STYLE=Manual} \
		&& echo "$${identity:-adhoc}" > $(SIGNER_STAMP)

# Same suite as `make test`, with ThreadSanitizer (add-notch-island task 4.3).
test-tsan:
	@identity=$$(Scripts/dev-signing.sh identity $(CONFIG)) || exit 1; \
	echo "signing: $${identity:-ad hoc}"; \
	if [ "$$(cat $(SIGNER_STAMP) 2>/dev/null)" != "$${identity:-adhoc}" ]; then rm -rf $(APP)/Contents/XPCServices; fi; \
	set -x; rm -rf build/TestTSan.xcresult; \
	$(if $(CI),TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 TEST_RUNNER_HALO_TIMING_SLACK=1000 )xcodebuild test $(XCODEBUILD_FLAGS) -enableThreadSanitizer YES \
		-resultBundlePath build/TestTSan.xcresult $${identity:+CODE_SIGN_IDENTITY=$$identity CODE_SIGN_STYLE=Manual} \
		&& echo "$${identity:-adhoc}" > $(SIGNER_STAMP)

# Debug only: renders every registered window in light and dark to build/snapshots (fix-main-window-chrome D6).
# Launched through LaunchServices so the app is activated and its windows are key; `open` hides the exit status,
# so the recipe checks the app's own output instead.
snapshots:
	@if [ "$(CONFIG)" != Debug ]; then echo "error: snapshots are Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
	@$(MAKE) --no-print-directory build
	rm -rf build/snapshots build/snapshots.log
	open -W -n $(APP) --stdout "$(CURDIR)/build/snapshots.log" --args -HaloSnapshotWindows "$(CURDIR)/build/snapshots"
	@cat build/snapshots.log
	@grep -qx 'snapshot done' build/snapshots.log || { echo "error: the snapshot run failed" >&2; exit 1; }
	@if grep -q 'key=false' build/snapshots.log; then \
		echo "error: a window was not key, so its glass and selection are the inactive look; run again without switching apps" >&2; exit 1; fi
	ls -1 build/snapshots

test-core:
	swift test --package-path Packages/HaloCore

# Maintainers only, never in CI or during a latency or G0 measurement (add-llm-service D15): an optimized Debug
# build, then HaloLLM's headless gate runner over every installed tier default in Halo's store (the runner's
# default -HaloGateModels root), which rewrites App/Resources/ModelCatalog.json, then the catalog lint.
CATALOG_BUILD_SETTINGS := SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s
LLM_SERVICE := $(DERIVED)/Build/Products/Debug/Halo.app/Contents/XPCServices/HaloLLM.xpc/Contents/MacOS/HaloLLM
catalog:
	@if [ "$(CONFIG)" != Debug ]; then echo "error: the gate runner is Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
	$(MAKE) --no-print-directory build BUILD_SETTINGS='$(CATALOG_BUILD_SETTINGS)'
	$(LLM_SERVICE) -HaloGateCatalog -HaloGateFixtures $(CURDIR)/Evals/llm-gate \
		-HaloGateOut $(CURDIR)/App/Resources/ModelCatalog.json -HaloGateBuild 'Debug $(CATALOG_BUILD_SETTINGS)'
	$(PYTHON) -I Scripts/catalog-lint.py App/Resources/ModelCatalog.json

# The dictation load gate (add-dictation-cleanup D13, synthesis D21): an optimized Debug build, three spoken fixtures,
# then G0_PAIRS ABBA pairs of idle and G0_LOAD dictations into Halo's own G0 Target window and the gate report. It
# takes the screen for about 30 minutes, so the full run is the lead's idle-Mac run. `open` hides the exit status, so
# the recipe checks the app's own output.
G0_LOAD ?= spin
G0_PAIRS ?= 200
G0_DIR := build/g0
g0:
	@if [ "$(CONFIG)" != Debug ]; then echo "error: g0 is Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
	@$(MAKE) --no-print-directory build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'
	rm -rf $(G0_DIR) && mkdir -p $(G0_DIR)/fixtures
	/usr/bin/say -r 180 -o $(G0_DIR)/fixtures/3s.aiff "Um, please send the final draft to Maya before lunch today."
	/usr/bin/say -r 180 -o $(G0_DIR)/fixtures/6s.aiff \
		"So I think we should, uh, move the design review to Thursday morning and keep the budget notes for the next team call."
	/usr/bin/say -r 180 -o $(G0_DIR)/fixtures/10s.aiff \
		"Okay, um, the plan for next week is to finish the onboarding copy, then test the new build on the older \
		laptop, and, uh, send everyone a short summary on Friday afternoon."
	for name in 3s 6s 10s; do \
		afconvert -f WAVE -d LEI16@16000 -c 1 $(G0_DIR)/fixtures/$$name.aiff $(G0_DIR)/fixtures/$$name.wav || exit 1; \
	done
	printf '{"fixtures": ["%s", "%s", "%s"], "pairs": %d, "load": "%s", "gapMilliseconds": 1500, "output": "%s"}\n' \
		"$(CURDIR)/$(G0_DIR)/fixtures/3s.wav" "$(CURDIR)/$(G0_DIR)/fixtures/6s.wav" \
		"$(CURDIR)/$(G0_DIR)/fixtures/10s.wav" $(G0_PAIRS) $(G0_LOAD) "$(CURDIR)/$(G0_DIR)/g0.jsonl" > $(G0_DIR)/plan.json
	open -W -n $(APP) --stdout "$(CURDIR)/$(G0_DIR)/g0.log" --args -HaloG0 "$(CURDIR)/$(G0_DIR)/plan.json"
	@cat $(G0_DIR)/g0.log
	@grep -qx 'g0 done' $(G0_DIR)/g0.log || { echo "error: the g0 run failed" >&2; exit 1; }
	@status=0; $(PYTHON) -I Evals/dictation-load/g0.py report $(G0_DIR)/g0.jsonl > $(G0_DIR)/report.txt || status=$$?; \
	cat $(G0_DIR)/report.txt; exit $$status

# The g0 report's percentiles and gate clauses on in-memory cases and the committed samples; no app (D13).
g0-check:
	$(PYTHON) -I Evals/dictation-load/g0.py selftest

# Downloads the pinned public test sets from huggingface.co into the shared Hugging Face cache and prepares the clips in
# build/bench/data (add-asr-benchmarks D3). Owner-run, uses the network, never in CI; BENCH_SETS picks sets.
bench-data:
	@command -v uv >/dev/null 2>&1 || { echo "uv not found; install it with brew install uv" >&2; exit 1; }
	@echo "network: downloads the benchmark sets from huggingface.co"
	HF_HUB_DISABLE_TELEMETRY=1 BENCH_SETS="$(BENCH_SETS)" uv run --isolated --no-project --python 3.12 \
		--with pyarrow==26.0.1 --with huggingface_hub==2.5.0 python -I Evals/asr-bench/prep.py

# Regenerates the scorer's parity goldens with the real regex and kaldialign packages (add-asr-benchmarks D6).
# Owner-run, uses the network for those two packages only, never in CI.
bench-golden:
	@command -v uv >/dev/null 2>&1 || { echo "uv not found; install it with brew install uv" >&2; exit 1; }
	@echo "network: fetches regex 2026.11.30 and kaldialign 0.12.0 from pypi.org through uv"
	uv run --isolated --no-project --python 3.12 --with regex==2026.11.30 --with kaldialign==0.12.0 \
		python -I Evals/asr-bench/bench.py golden

# The ASR benchmark (add-asr-benchmarks D4, D13): writes build/bench/plan.json, runs the opt-in AsrBenchTests on an
# optimized Debug build over the sets prepared by make bench-data (Parakeet and s1-mini from the installed store, no
# network), then scores the run. One set per call keeps the load low; calls with one BENCH_RUN share a run directory.
BENCH_SETS ?= ami-cleaned earnings22-chunked monsoon-en-in voxpopuli-cleaned
BENCH_ENGINE ?= ultra
BENCH_VARIANT ?= default
BENCH_LIMIT ?=
# BENCH_CLEANUP=0 skips cleanup (the D10 experiments compare raw WER); bench-publish refuses such a run.
BENCH_CLEANUP ?= 1
BENCH_RUN := $(or $(BENCH_RUN),$(shell date -u +%Y%m%dT%H%M%SZ))
bench:
	@if [ "$(CONFIG)" != Debug ]; then echo "error: bench is Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
	@mkdir -p build/bench
	$(PYTHON) -I -c 'import json, sys; a = sys.argv; json.dump({"sets": a[1].split(), "engine": a[2], "variant": a[3], \
		"limit": int(a[4]) if a[4] else None, "run": a[5], "commit": a[6], "cleanup": a[7] != "0"}, \
		open("build/bench/plan.json", "w"))' "$(BENCH_SETS)" "$(BENCH_ENGINE)" "$(BENCH_VARIANT)" "$(BENCH_LIMIT)" \
		"$(BENCH_RUN)" "$$(git rev-parse HEAD)" "$(BENCH_CLEANUP)"
	@identity=$$(Scripts/dev-signing.sh identity $(CONFIG)) || exit 1; \
	echo "signing: $${identity:-ad hoc}"; \
	if [ "$$(cat $(SIGNER_STAMP) 2>/dev/null)" != "$${identity:-adhoc}" ]; then rm -rf $(APP)/Contents/XPCServices; fi; \
	set -x; rm -rf build/Bench.xcresult; \
	TEST_RUNNER_HALO_BENCH=1 nice -n 10 xcodebuild test $(XCODEBUILD_FLAGS) SWIFT_OPTIMIZATION_LEVEL=-O \
		-only-testing:HaloSpeechEngineTests/AsrBenchTests -resultBundlePath build/Bench.xcresult \
		$${identity:+CODE_SIGN_IDENTITY=$$identity CODE_SIGN_STYLE=Manual} && echo "$${identity:-adhoc}" > $(SIGNER_STAMP)
	$(PYTHON) -I Evals/asr-bench/bench.py score build/bench/runs/$(BENCH_RUN)

# The scorer's offline selftest: normalizer and aligner parity, scoring, comparison and publish refusals on committed
# fixtures; standard library only, no network, models or datasets (D13). CI runs it.
bench-check:
	$(PYTHON) -I Evals/asr-bench/bench.py selftest

# Writes docs/benchmarks/results.json from a complete default run: make bench-publish RUN=<run> [LATENCY=<file>]
# [WER_ONLY=1] (D8).
bench-publish:
	@if [ -z "$(RUN)" ]; then echo "usage: make bench-publish RUN=<run> [LATENCY=<file>] [WER_ONLY=1]" >&2; exit 1; fi
	$(PYTHON) -I Evals/asr-bench/bench.py publish build/bench/runs/$(RUN) $(if $(LATENCY),--latency $(LATENCY)) \
		$(if $(WER_ONLY),--wer-only)

# End of speech to inserted text (add-asr-benchmarks D11): an optimized Debug build, three spoken fixtures, then per
# fixture one launch of this build with the add-dictation file harness inserting into TextEdit. The harness never quits
# the app, so the recipe never uses open -W: it waits for <wav>.txt (at most 30 minutes), kills the instance it started
# and summarizes that instance's `dictation done` lines into build/bench/latency.json. It drives TextEdit, so the full
# run is the lead's idle-Mac run; LATENCY_REPEAT=1 LATENCY_INSERT=NO drives no other app.
LATENCY_REPEAT ?= 30
LATENCY_INSERT ?= YES
LATENCY_DIR := build/bench/latency
LATENCY_OUT = $(if $(filter YES,$(LATENCY_INSERT)),build/bench/latency.json,build/bench/latency-diagnostic.json)
LATENCY_LOG_CHECK = $(if $(filter YES,$(LATENCY_INSERT)),--expect-trials $(LATENCY_REPEAT))
LATENCY_EXE = $(CURDIR)/$(APP)/Contents/MacOS/Halo
bench-latency:
	@if [ "$(CONFIG)" != Debug ]; then echo "error: bench-latency is Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
	@if pgrep -f "$(LATENCY_EXE)" >/dev/null; then echo "error: Halo from this build is running; quit it" >&2; exit 1; fi
	@$(MAKE) --no-print-directory build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'
	mkdir -p $(LATENCY_DIR) && rm -f $(LATENCY_DIR)/*.txt $(LATENCY_OUT)
	/usr/bin/say -r 180 -o $(LATENCY_DIR)/latency-3s.aiff "Um, please send the final draft to Maya before lunch today."
	/usr/bin/say -r 180 -o $(LATENCY_DIR)/latency-6s.aiff \
		"So I think we should, uh, move the design review to Thursday morning and keep the budget notes for the next team call."
	/usr/bin/say -r 180 -o $(LATENCY_DIR)/latency-10s.aiff \
		"Okay, um, the plan for next week is to finish the onboarding copy, then test the new build on the older \
		laptop, and, uh, send everyone a short summary on Friday afternoon."
	for name in latency-3s latency-6s latency-10s; do \
		afconvert -f WAVE -d LEI16@16000 -c 1 $(LATENCY_DIR)/$$name.aiff $(LATENCY_DIR)/$$name.wav || exit 1; \
	done
	$(if $(filter YES,$(LATENCY_INSERT)),touch $(LATENCY_DIR)/scratch.txt && open -a TextEdit $(LATENCY_DIR)/scratch.txt)
	set -o pipefail; for name in latency-3s latency-6s latency-10s; do \
		wav="$(CURDIR)/$(LATENCY_DIR)/$$name.wav"; start="$$(date '+%Y-%m-%d %H:%M:%S')"; load="$$(sysctl -n vm.loadavg)"; \
		open -g -n $(APP) --args -HaloTranscribeFile "$$wav" -HaloTranscribeRepeat $(LATENCY_REPEAT) \
			-HaloTranscribeInsert $(LATENCY_INSERT) -HaloTranscribeInsertBundle com.apple.TextEdit || exit 1; \
		pid=""; tries=0; while [ -z "$$pid" ] && [ $$tries -lt 30 ]; do \
			sleep 1; tries=$$((tries + 1)); pid="$$(pgrep -n -f "$(LATENCY_EXE)")"; done; \
		if [ -z "$$pid" ]; then echo "error: $$name: Halo did not start" >&2; exit 1; fi; \
		waited=0; while [ ! -f "$$wav.txt" ] && [ $$waited -lt 1800 ] && kill -0 $$pid 2>/dev/null; do \
			sleep 1; waited=$$((waited + 1)); done; \
		kill $$pid 2>/dev/null; tries=0; while kill -0 $$pid 2>/dev/null && [ $$tries -lt 30 ]; do \
			sleep 1; tries=$$((tries + 1)); done; \
		if [ ! -f "$$wav.txt" ]; then echo "error: $$name: no transcript (Halo quit or 30 minutes passed)" >&2; exit 1; fi; \
		/usr/bin/log show --start "$$start" --predicate "subsystem == \"io.github.camkeith.halo\" AND processID == $$pid" \
			| $(PYTHON) -I Evals/asr-bench/latency.py summarize --fixture $$name --load-start "$$load" \
			--out $(LATENCY_OUT) $(LATENCY_LOG_CHECK) || exit 1; \
		echo "$$name: $${waited}s"; \
	done

# Every check runs even after an earlier one fails; the target fails if any did.
lint:
	@status=0; \
	xcrun swift-format lint --strict --recursive $(SWIFT_PATHS) || status=1; \
	$(PYTHON) -I Scripts/gen-design.py --check || status=1; \
	$(PYTHON) -I Design/Brand/source/lint_colors.py || status=1; \
	Scripts/lint-guards.sh || status=1; \
	$(PYTHON) -I Scripts/catalog-lint.py App/Resources/ModelCatalog.json || status=1; \
	exit $$status

format:
	xcrun swift-format format --in-place --recursive $(SWIFT_PATHS)

design:
	$(PYTHON) -I Scripts/gen-design.py

# Edits the website with astro dev on 127.0.0.1 only; npm ci only when the lock is newer (add-website D40).
site:
	cd website && if [ ! node_modules/.package-lock.json -nt package-lock.json ]; then npm ci; fi
	cd website && $(ASTRO) dev --host 127.0.0.1 --port 8787

# Builds the static site into website/dist with SITE_URL.
site-build:
	cd website && npm ci && $(ASTRO) build

# Serves the built site on 127.0.0.1 only, with the production Content-Security-Policy header (D35).
site-preview: site-build
	cd website && $(ASTRO) preview --host 127.0.0.1 --port 8787

# Tokens, build, types and Scripts/site-check.py over website/dist; every step runs, the target fails if any did (D40).
site-check:
	@status=0; \
	$(PYTHON) -I Scripts/gen-design.py --check || status=1; \
	$(MAKE) --no-print-directory site-build || status=1; \
	(cd website && $(ASTRO) check --minimumFailingSeverity hint) || status=1; \
	SITE_URL=$(SITE_URL) $(PYTHON) -I Scripts/site-check.py || status=1; \
	exit $$status

# Builds with the CloudFront origin and publishes to S3, lead only; refuses a dirty tree or missing outputs (D38).
site-deploy:
	TERRAFORM=$(TERRAFORM) TERRAFORM_PINNED=$(TERRAFORM_PINNED) Scripts/site-deploy.sh

# Format, provider lock and validation of infra/website with no backend and no AWS call (add-website D37, D40).
# With the default TERRAFORM, the installer re-checks the archive's SHA-256 and re-extracts the binary on every
# run, so no unverified Terraform runs; CI passes TERRAFORM=terraform.
infra-check:
	@if [ "$(TERRAFORM)" = "$(TERRAFORM_PINNED)" ]; then Scripts/install-terraform.sh; fi
	CHECKPOINT_DISABLE=1 $(TERRAFORM) -chdir=infra/website fmt -check -recursive
	CHECKPOINT_DISABLE=1 $(TERRAFORM) -chdir=infra/website init -backend=false -input=false -lockfile=readonly
	CHECKPOINT_DISABLE=1 $(TERRAFORM) -chdir=infra/website validate

docs-check:
	Scripts/docs-check.sh

# Opt-in, network: the term-recall harness data (add-personalization D20), about 46 MB into the shared Hugging Face
# cache, then WAVs and cases.json in build/eval/earnings22-dev. Needs uv (brew install uv); never run by CI or make test.
personalization-eval-data:
	@command -v uv >/dev/null || { echo "error: uv not found; install it with brew install uv" >&2; exit 1; }
	uv run --isolated --no-project --python 3.12 --with pyarrow==26.0.1 --with huggingface_hub==2.5.0 \
		python -I Evals/personalization/prep.py

# A local self-signed identity for Debug builds, kept in its own keychain (add-dev-signing D3).
dev-signing:
	Scripts/dev-signing.sh install

dev-signing-remove:
	Scripts/dev-signing.sh remove
