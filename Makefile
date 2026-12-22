# Every developer and CI action is a make target (design.md D11).

XCODE_VERSION ?= $(shell cat .xcode-version)
PYTHON ?= /usr/bin/python3
XCODEGEN := .tools/xcodegen/bin/xcodegen
CONFIG ?= Debug
SCHEME ?= Halo
# Extra xcodebuild build settings, for example an optimized Debug build for latency measurement; CI never sets it.
BUILD_SETTINGS ?=
DERIVED := build/DerivedData
APP := $(DERIVED)/Build/Products/$(CONFIG)/Halo.app
# SwiftPM defines no NDEBUG for C targets, so without this the app that ships runs MLX's debug checks, one over every
# pointer of a command buffer at each operation (speed-up-answers D9). Debug keeps them, unless NDEBUG=1 asks for a build
# to measure.
NDEBUG ?=
NDEBUG_SETTING = 'GCC_PREPROCESSOR_DEFINITIONS=$$(inherited) NDEBUG=1'
NDEBUG_FLAG = $(if $(filter-out Debug,$(CONFIG))$(NDEBUG),$(NDEBUG_SETTING))
# GitHub Actions sets CI=true; nothing reads the index store there.
XCODEBUILD_FLAGS = -project Halo.xcodeproj -scheme Halo -configuration $(CONFIG) \
	-destination 'platform=macOS,arch=arm64' -derivedDataPath "$(DERIVED)" \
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

.PHONY: bootstrap generate resolve build run clean test test-tsan test-core test-mlx-preparation lint format design docs-check smoke \
	dev-signing dev-signing-remove snapshots catalog llm-latency site site-build site-preview site-check site-deploy infra-check \
	g0 g0-check personalization-eval-data bench-data bench-golden bench bench-check brain-check corpus-s-nightly retrieval-eval-local retrieval-eval-add memory-check bench-publish bench-latency design-contrast-check agent-check \
	release-fixtures release-fixtures-ci release-lane-archive release-preflight release-offline \
	release-stage-pins release-app-notary release-dmg release-verify release-acceptance release-verify-approval \
	release-promote release-feed-draft release-plan release-lane-evidence release-lane-build \
	notices notices-check release-notices release-dmg-rehearsal \
	release-archive release-export release-local store-build store-check store-archive store-snapshots store-probe test-store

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
# Sparkle's public binary download must not prompt for Keychain access in the headless lane.
resolve:
	$(PYTHON) -I -B Scripts/prepare-mlx-build.py resolve "$(CONFIG)" "$(DERIVED)" -scheme "$(SCHEME)" \
		$(if $(filter Distribution,$(SCHEME)),-packageAuthorizationProvider netrc)

clean:
	$(PYTHON) -I -B Scripts/prepare-mlx-build.py clean "$(CONFIG)" "$(DERIVED)"

build test test-tsan:
	$(if $(and $(CI),$(filter test test-tsan,$@)),TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 TEST_RUNNER_HALO_TIMING_SLACK=1000 )$(PYTHON) -I -B Scripts/prepare-mlx-build.py $@ "$(CONFIG)" "$(DERIVED)" $(XCODEBUILD_FLAGS) $(NDEBUG_FLAG)

# macOS 26 tests what Xcode 27 builds (xcode-27-canary.yml): no Xcode that compiles the pinned MLX packages is on
# GitHub's macOS 26 image. The first target builds every test of the Halo scheme; the second runs them, building
# nothing, on another Mac with the same checkout path, build/DerivedData/Build/Products and $(TESTING_RUNTIME).
# Test bundles for the Mac take Swift Testing from the Xcode that runs them, and an older one lacks symbols that newer
# macros call, so the builder's copy (it supports macOS 14) goes beside the tests, where dyld looks first.
TESTING_RUNTIME := build/testing-runtime
.PHONY: build-for-testing test-without-building
build-for-testing:
	$(PYTHON) -I -B Scripts/prepare-mlx-build.py $@ Debug "$(DERIVED)" -project Halo.xcodeproj -scheme Halo \
		-configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath "$(DERIVED)" \
		-packageAuthorizationProvider netrc CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
		$(if $(CI),COMPILER_INDEX_STORE_ENABLE=NO)
	mkdir -p $(TESTING_RUNTIME)
	platform="$$(xcrun --sdk macosx --show-sdk-platform-path)/Developer" && cp -R \
		"$$platform"/Library/Frameworks/Testing.framework "$$platform"/Library/Frameworks/_Testing_*.framework \
		"$$platform"/usr/lib/lib_TestingInterop.dylib $(TESTING_RUNTIME)/

# ONLY="<bundle>[/<suite>] ..." runs a selection.
test-without-building:
	cp -R $(TESTING_RUNTIME)/ "$(DERIVED)/Build/Products/Debug/"
	$(if $(CI),TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 TEST_RUNNER_HALO_TIMING_SLACK=1000 )xcodebuild $@ \
		-xctestrun "$$(ls $(DERIVED)/Build/Products/Halo_*.xctestrun)" -destination 'platform=macOS,arch=arm64' \
		-resultBundlePath build/Test.xcresult $(addprefix -only-testing:,$(ONLY))

# Synthetic data only. Never part of test or CI. Leave the Mac on AC and idle during packing.
.PHONY: vault-acceptance
vault-acceptance:
	TEST_RUNNER_HALO_VAULT_ACCEPTANCE=1 $(PYTHON) -I -B Scripts/prepare-mlx-build.py test "$(CONFIG)" "$(DERIVED)" \
		$(XCODEBUILD_FLAGS) SWIFT_OPTIMIZATION_LEVEL=-O -only-testing:HaloAppTests/VaultScaleAcceptanceTests

test-mlx-preparation:
	$(PYTHON) -I -B Scripts/test-prepare-mlx-build.py

run: build
	open $(APP)

# Run on a plain `make build` product, before `make test` turns the app into a test host (D12).
smoke:
	$(PYTHON) -I -B Scripts/test_smoke_symbols.py
	Scripts/smoke-check.sh $(APP) $(CONFIG)

# Debug only: renders every registered window in light and dark to build/snapshots (fix-main-window-chrome D6).
# ONLY=<prefix>[,<prefix>...] renders only the entries whose name starts with one of the prefixes (issue #170).
# Launched through LaunchServices so the app is activated and its windows are key; `open` hides the exit status,
# so the recipe checks the app's own output instead. One run at a time on this Mac: a run in another worktree waits
# for the lock rather than taking activation from this one (add-notes-editor D25).
snapshots:
	@if [ "$(CONFIG)" != Debug ]; then echo "error: snapshots are Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
	@$(MAKE) --no-print-directory build
	rm -rf build/snapshots build/snapshots.log
	/usr/bin/lockf -k /tmp/halo-snapshots.lock open -W -n $(APP) --stdout "$(CURDIR)/build/snapshots.log" --args -HaloSnapshotWindows "$(CURDIR)/build/snapshots" \
		$(if $(ONLY),-HaloSnapshotOnly '$(ONLY)')
	@cat build/snapshots.log
	@grep -qx 'snapshot done' build/snapshots.log || { echo "error: the snapshot run failed" >&2; exit 1; }
	@if grep -q 'key=false' build/snapshots.log; then \
		echo "error: a window was not key, so its glass and selection are the inactive look; run again without switching apps" >&2; exit 1; fi
	ls -1 build/snapshots

test-core:
	swift test --package-path Packages/HaloCore $(if $(SWIFT_TEST_JOBS),--jobs $(SWIFT_TEST_JOBS))

# Headless release fixture suites, selected by name (add-release-pipeline task 1.0).
release-fixtures:
	$(PYTHON) -I -B Scripts/release_fixtures.py "$$SUITE"

# Source and synthetic policy checks only (keychain uses a throwaway identity in a temporary keychain). Built
# products, mounts and hosted peers are separate lanes.
release-fixtures-ci:
	$(PYTHON) -I -B Scripts/release_fixtures.py harness
	$(PYTHON) -I -B Scripts/release_fixtures.py distribution-graph
	$(PYTHON) -I -B Scripts/release_fixtures.py lane-policy
	$(PYTHON) -I -B Scripts/release_fixtures.py location-confinement
	$(PYTHON) -I -B Scripts/release_fixtures.py keychain

# Explicit network warmup, separate from the offline lane. Stages archives only.
release-stage-pins:
	$(PYTHON) -I -B Scripts/release_stage_pins.py

# Offline preflight and layout fixture; never signs, launches or promotes an app.
release-preflight release-offline:
	$(PYTHON) -I -B Scripts/release_preflight.py $@

# Credential-free rehearsals (never promotable): a third-party notices draft from Package.resolved and the
# bundled sources for counsel, and an unsigned UDZO image of RELEASE_APP read back mounted into REHEARSAL_DIR.
# notices writes the copy every build bundles (App/Resources/Legal/ThirdPartyNotices.txt, About opens it) and
# notices-check compares it with the locked sources. Both read the package checkouts that a build resolved.
notices notices-check release-notices release-dmg-rehearsal:
	$(PYTHON) -I -B Scripts/release_rehearsal.py $@

# Owner-authorized packaging of a signed export only. No publication.
release-app-notary release-dmg release-verify:
	@$(PYTHON) -I -B Scripts/release_package.py $@

# Signing and export stay closed until 7.1. Verify mode only inspects an existing app.
release-archive release-export:
	@if [ "$@" != release-export ] || [ "$${MODE:-}" != verify ]; then \
		echo "$@: requires the owner-authorized release preflight (task 7.1)" >&2; exit 1; \
	fi; \
	: "$${RELEASE_DIR:?RELEASE_DIR is required}" "$${TEAM_ID:?TEAM_ID is required}" \
		"$${RELEASE_FEED_URL:?RELEASE_FEED_URL is required}" "$${RELEASE_PUBLIC_ED_KEY:?RELEASE_PUBLIC_ED_KEY is required}"; \
	$(PYTHON) -I -B Scripts/release_export.py --app="$$RELEASE_DIR/Halo.app" --team="$$TEAM_ID" \
		--feed-url="$$RELEASE_FEED_URL" --public-ed-key="$$RELEASE_PUBLIC_ED_KEY"

# Explicit acceptance selectors; live drivers require separate authorization and setup.
release-acceptance:
	@$(PYTHON) -I -B Scripts/release_acceptance.py

# Read-only binding verification. Live approval sources are not registered yet.
release-verify-approval:
	@$(PYTHON) -I -B Scripts/release_approval.py

# Synthetic admission or in-memory promotion rehearsal. No remote publication.
release-promote:
	@$(PYTHON) -I -B Scripts/release_promotion.py

# Assemble a local draft or sign it with public fixture trust, never production.
release-feed-draft:
	@$(PYTHON) -I -B Scripts/release_feed.py

# Reserve and print a local non-promotable candidate plan only.
release-plan:
	@$(PYTHON) -I -B Scripts/release_plan.py

# An unsigned layout fixture only. Never launch, export or promote this archive.
# Set ARCHS at invocation scope so archive builds of Swift packages also stay on arm64.
# Set the shipping condition at the same scope so it reaches HaloCore, not just the project targets.
LANE_DERIVED := build/release-lanes/DerivedData
LANE_ARCHIVE := build/release-lanes/Distribution.xcarchive
release-lane-archive:
	$(PYTHON) -I -B Scripts/prepare-mlx-build.py release-lane-archive Distribution "$(LANE_DERIVED)" -project Halo.xcodeproj -scheme Distribution -configuration Distribution \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath "$(LANE_DERIVED)" \
		-archivePath "$(LANE_ARCHIVE)" -packageAuthorizationProvider netrc \
		$(BUILD_SETTINGS) 'OTHER_SWIFT_FLAGS=$$(inherited) -DHALO_DISTRIBUTION' $(NDEBUG_SETTING) \
		ARCHS=arm64 CODE_SIGNING_ALLOWED=NO

# Fresh unsigned layout product for the current clean commit, with no launch or promotion.
release-lane-evidence:
	$(PYTHON) -I -B Scripts/release_lane_evidence.py "$$LANE"

# Unlike build, this never invokes the development signing identity lookup.
release-lane-build:
	$(PYTHON) -I -B Scripts/prepare-mlx-build.py release-lane-build "$(CONFIG)" "$(DERIVED)" $(XCODEBUILD_FLAGS) $(NDEBUG_FLAG) \
		-packageAuthorizationProvider netrc CODE_SIGNING_ALLOWED=NO

# Maintainers only, never in CI or during a latency or G0 measurement (add-llm-service D15): an optimized Debug
# build, then HaloLLM's headless gate runner over every registry language model installed in Halo's store, or under
# MODELS (a folder laid out like the store), which rewrites App/Resources/ModelCatalog.json, then the catalog lint.
# Only the gate run holds LOCK, never the build.
MODELS ?=
LOCK ?= build/llm-gate.lock
CATALOG_BUILD_SETTINGS := SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s
LLM_SERVICE := $(DERIVED)/Build/Products/Debug/Halo.app/Contents/XPCServices/HaloLLM.xpc/Contents/MacOS/HaloLLM
catalog:
	@if [ "$(CONFIG)" != Debug ]; then echo "error: the gate runner is Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
	$(MAKE) --no-print-directory build NDEBUG=1 BUILD_SETTINGS='$(CATALOG_BUILD_SETTINGS)'
	lockf -k $(LOCK) $(LLM_SERVICE) -HaloGateCatalog -HaloGateFixtures $(CURDIR)/Evals/llm-gate \
		$(if $(MODELS),-HaloGateModels "$(MODELS)") \
		-HaloGateOut $(CURDIR)/App/Resources/ModelCatalog.json -HaloGateBuild 'Debug NDEBUG=1 $(CATALOG_BUILD_SETTINGS)'
	$(PYTHON) -I Scripts/catalog-lint.py App/Resources/ModelCatalog.json

# Maintainers only, never in CI: the same optimized Debug build, then the service's latency bench on one installed
# tier default, REPEATS times, as JSON lines in build/llm-latency/. Only the runs hold LOCK, the gate's, never the build.
# Compare two builds with Evals/llm-gate/latency.py compare.
MODEL ?= mlx-community/Qwen3.5-4B-MLX-4bit
REPEATS ?= 5
llm-latency:
	@if [ "$(CONFIG)" != Debug ]; then echo "error: the latency bench is Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
	$(MAKE) --no-print-directory build NDEBUG=1 BUILD_SETTINGS='$(CATALOG_BUILD_SETTINGS)'
	@mkdir -p build/llm-latency
	$(PYTHON) -I Evals/llm-gate/latency.py run $(LLM_SERVICE) --model $(MODEL) --repeats $(REPEATS) \
		--lock $(LOCK) --out build/llm-latency/$(notdir $(MODEL)).jsonl

# The dictation load gate (add-dictation-cleanup D13, synthesis D21): an optimized Debug build, three spoken fixtures,
# then G0_PAIRS ABBA pairs of idle and G0_LOAD dictations into Halo's own G0 Target window and the gate report. It
# takes the screen for about 30 minutes, so the full run is the lead's idle-Mac run. `open` hides the exit status, so
# the recipe checks the app's own output.
G0_LOAD ?= spin
G0_PAIRS ?= 200
G0_MODE ?=
G0_FIXTURE_MANIFEST ?=
G0_DIR := build/g0
ifneq ($(strip $(G0_MODE)),)
g0:
	@if [ "$(CONFIG)" != Debug ]; then echo "error: g0 is Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
	$(PYTHON) -I Evals/dictation-load/vault_run.py --load "$(G0_LOAD)" --mode "$(G0_MODE)" \
		--pairs "$(G0_PAIRS)" --root "$(G0_DIR)" --app "$(APP)" --manifest "$(G0_FIXTURE_MANIFEST)"
else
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

endif

# The g0 report's percentiles and gate clauses on in-memory cases and the committed samples; no app (D13).
g0-check:
	$(PYTHON) -I Evals/dictation-load/g0.py selftest

# The Touchstone contrast checker's own fixture suite; no app, no network (add-design-contrast-check).
design-contrast-check:
	$(PYTHON) -I Scripts/design-contrast/test_check.py

# The agent eval files: counts, unique ids, and every named item, folder and heading; no model (add-agent-tools 1.23).
agent-check:
	$(PYTHON) -I Evals/agent/check.py selftest
	$(PYTHON) -I Evals/agent/check.py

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
	@echo "Benchmark output: build/bench/runs/$(BENCH_RUN)"
	TEST_RUNNER_HALO_BENCH=1 nice -n 10 $(PYTHON) -I Scripts/prepare-mlx-build.py bench "$(CONFIG)" "$(DERIVED)" \
		"$(BENCH_SETS)" "$(BENCH_ENGINE)" "$(BENCH_VARIANT)" "$(BENCH_LIMIT)" "$(BENCH_RUN)" "$(BENCH_CLEANUP)" \
		$(XCODEBUILD_FLAGS) SWIFT_OPTIMIZATION_LEVEL=-O -only-testing:HaloSpeechEngineTests/AsrBenchTests

# The scorer's offline selftest: normalizer and aligner parity, scoring, comparison and publish refusals on committed
# fixtures, then the dictionary-recall drawing's own checks (add-dictionary-recall-bench D1); standard library only,
# no network, models or datasets (D13). CI runs it.
bench-check:
	@status=0; \
	$(PYTHON) -I Evals/asr-bench/bench.py selftest || status=1; \
	$(PYTHON) -I Evals/personalization/dictionary.py selftest || status=1; \
	exit $$status

# Offline retrieval evaluator and deterministic synthetic corpus checks.
brain-check:
	$(PYTHON) -I -B -m unittest discover -s Evals/brain

# Gates G1 and G2 on the synthetic Corpus S: Ask's own retrieval against the frozen plain hybrid ranking, answered by the
# installed models for 16 and 32 GB, with the installed search model (add-context-retrieval O11). It takes the GPU for
# hours, so only a person or the switched-off nightly workflow starts it. Exit 1 when a gate fails.
corpus-s-nightly:
	rm -rf build/corpus-s
	@status=0; for model in Qwen3.5-4B-MLX-4bit Qwen3.5-9B-4bit; do \
		TEST_RUNNER_HALO_CORPUS_S="$(CURDIR)/build/corpus-s/$$model" \
			TEST_RUNNER_HALO_CORPUS_S_MODEL="mlx-community/$$model" \
			$(PYTHON) -I -B Scripts/prepare-mlx-build.py test "$(CONFIG)" "$(DERIVED)" $(XCODEBUILD_FLAGS) \
			SWIFT_OPTIMIZATION_LEVEL=-O -only-testing:HaloAppTests/CorpusSEvalTests || exit 2; \
		$(PYTHON) -E -s -B Evals/brain/paired.py --baseline "build/corpus-s/$$model/baseline.jsonl" \
			--candidate "build/corpus-s/$$model/candidate.jsonl" || status=1; \
	done; exit $$status

# Gate G3 on the owner's own questions and library (Corpus R), on this Mac only. The questions and each place stay in the
# encrypted library; the file holds counts. Quit Halo first. Both refuse in CI, and so does the app before it opens anything.
retrieval-eval-local:
	@if [ -n "$(CI)$(GITHUB_ACTIONS)" ]; then echo "error: this reads the owner's library, never in CI" >&2; exit 2; fi
	@$(MAKE) --no-print-directory build < /dev/null
	rm -rf build/retrieval-eval && mkdir -p build/retrieval-eval
	open -W -n $(APP) --stdout "$(CURDIR)/build/retrieval-eval/run.log" \
		--args -HaloRetrievalEval "$(CURDIR)/build/retrieval-eval/scores.json"
	@cat build/retrieval-eval/run.log build/retrieval-eval/scores.json

# Keeps questions from standard input, one a line: {"question": "...", "evidence": ["note:Kitchen plan"]}. Evidence is an
# item's whole title, its id, or words that only it holds, after note:, meeting: or dictation:.
retrieval-eval-add:
	@if [ -n "$(CI)$(GITHUB_ACTIONS)" ]; then echo "error: this reads the owner's library, never in CI" >&2; exit 2; fi
	@$(MAKE) --no-print-directory build < /dev/null
	"$(APP)/Contents/MacOS/Halo" -HaloRetrievalEvalAdd YES

# The memory questions' checker, scorer and gate simulation on invented replies; no network, no model (add-agent-memory D9).
memory-check:
	$(PYTHON) -I -B -m unittest discover -s Evals/memory

# Writes docs/benchmarks/results.json from a complete default run: make bench-publish RUN=<run> [LATENCY=<file>]
# [TERMS=<file>] [WER_ONLY=1] (D8; TERMS is the dictionary-recall report, add-dictionary-recall-bench D5).
bench-publish:
	@if [ -z "$(RUN)" ]; then \
		echo "usage: make bench-publish RUN=<run> [LATENCY=<file>] [TERMS=<file>] [WER_ONLY=1]" >&2; exit 1; fi
	$(PYTHON) -I Evals/asr-bench/bench.py publish build/bench/runs/$(RUN) $(if $(LATENCY),--latency $(LATENCY)) \
		$(if $(TERMS),--terms $(TERMS)) $(if $(WER_ONLY),--wer-only)

# End of speech to inserted text (add-asr-benchmarks D11): an optimized Debug build, three spoken fixtures, then per
# fixture one LaunchServices instance of this build with the add-dictation file harness inserting into TextEdit.
# The launcher sets a 30-minute transcript deadline and returns its PID only after confirming app shutdown.
# The recipe holds the FIFO writer and pins both ends of the PID receipt before starting the launcher.
# LATENCY_REPEAT=1 LATENCY_INSERT=NO drives no other app.
LATENCY_REPEAT ?= 30
LATENCY_INSERT ?= YES
LATENCY_DIR := build/bench/latency
LATENCY_OUT = $(if $(filter YES,$(LATENCY_INSERT)),build/bench/latency.json,build/bench/latency-diagnostic.json)
LATENCY_LOG_CHECK = $(if $(filter YES,$(LATENCY_INSERT)),--expect-trials $(LATENCY_REPEAT))
LATENCY_LAUNCHER := Evals/asr-bench/launch-latency.swift
bench-latency:
	@if [ "$(CONFIG)" != Debug ]; then echo "error: bench-latency is Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
	xcrun swift -swift-version 6 "$(LATENCY_LAUNCHER)" check "$(APP)"
	@$(MAKE) --no-print-directory build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'
	mkdir -p "$(LATENCY_DIR)" "$$(dirname "$(LATENCY_OUT)")"
	rm -f "$(LATENCY_DIR)/latency-3s.wav.txt" "$(LATENCY_DIR)/latency-6s.wav.txt" "$(LATENCY_DIR)/latency-10s.wav.txt"
	/usr/bin/say -r 180 -o $(LATENCY_DIR)/latency-3s.aiff "Um, please send the final draft to Maya before lunch today."
	/usr/bin/say -r 180 -o $(LATENCY_DIR)/latency-6s.aiff \
		"So I think we should, uh, move the design review to Thursday morning and keep the budget notes for the next team call."
	/usr/bin/say -r 180 -o $(LATENCY_DIR)/latency-10s.aiff \
		"Okay, um, the plan for next week is to finish the onboarding copy, then test the new build on the older \
		laptop, and, uh, send everyone a short summary on Friday afternoon."
	for name in latency-3s latency-6s latency-10s; do \
		afconvert -f WAVE -d LEI16@16000 -c 1 $(LATENCY_DIR)/$$name.aiff $(LATENCY_DIR)/$$name.wav || exit 1; \
	done
	set -o pipefail; staged="$$(mktemp "$(LATENCY_OUT).XXXXXXXX")" || exit 1; \
	launcher_dir_id=""; launcher_id=""; lease_id=""; pid_id=""; \
	scratch_dir_identity=""; scratch_identity=""; refusal=""; refusal_identity=""; \
	cleanup() { \
		exec 3>&- 4<&- 5<&- 6>&-; wait; \
		if [ -n "$$launcher_dir_id" ]; then \
			$(PYTHON) -I Evals/asr-bench/latency.py clean-launcher "$$launcher_dir" "$$launcher_dir_id" \
				"$$launcher_id" "$$lease_id" "$$pid_id"; \
		fi; \
		rm -f "$$staged"; \
		if [ -n "$$scratch_dir_identity" ]; then \
			$(PYTHON) -I Evals/asr-bench/latency.py clean-scratch "$$scratch_dir" "$$scratch_dir_identity" "$$scratch_identity" \
				"$${refusal##*/}" "$$refusal_identity"; \
		fi; \
	}; \
	trap cleanup EXIT; \
	trap 'exit 1' HUP INT TERM; \
	launcher_dir="$$(umask 077; mktemp -d "$(LATENCY_DIR)/launcher.XXXXXXXX")" || exit 1; \
	launcher_dir_id="$$(/usr/bin/stat -f '%d:%i' "$$launcher_dir")" || exit 1; \
	xcrun swiftc -swift-version 6 "$(LATENCY_LAUNCHER)" -o "$$launcher_dir/launch" || exit 1; \
	launcher_id="$$(/usr/bin/stat -f '%d:%i' "$$launcher_dir/launch")" || exit 1; \
	mkfifo "$$launcher_dir/lease" || exit 1; \
	lease_id="$$(/usr/bin/stat -f '%d:%i' "$$launcher_dir/lease")" || exit 1; \
	(umask 077; : > "$$launcher_dir/pid") || exit 1; \
	pid_id="$$(/usr/bin/stat -f '%d:%i' "$$launcher_dir/pid")" || exit 1; \
	$(if $(filter YES,$(LATENCY_INSERT)),scratch_dir="$$(umask 077; mktemp -d "$(LATENCY_DIR)/scratch.XXXXXXXX")" || exit 1; \
		scratch_dir_identity="$$(/usr/bin/stat -f '%d:%i' "$$scratch_dir")" || exit 1; \
		scratch_dir="$$(cd "$$scratch_dir" && pwd -P)" || exit 1; \
		scratch="$$scratch_dir/scratch.txt"; \
		(umask 077; : > "$$scratch") || exit 1; \
		scratch_identity="$$(/usr/bin/stat -f '%d:%i' "$$scratch")" || exit 1; \
		refusal="$$(umask 077; mktemp "$$scratch_dir/refusal.XXXXXXXX")" || exit 1; \
		refusal_identity="$$(/usr/bin/stat -f '%d:%i' "$$refusal")" || exit 1; \
		open -a TextEdit "$$scratch" || exit 1;) \
	echo '{"fixtures":[]}' > "$$staged" || exit 1; \
	for name in latency-3s latency-6s latency-10s; do \
		wav="$(CURDIR)/$(LATENCY_DIR)/$$name.wav"; start="$$(date '+%Y-%m-%d %H:%M:%S')"; load="$$(sysctl -n vm.loadavg)"; \
		exec 3<>"$$launcher_dir/lease" 4<"$$launcher_dir/lease" 5<"$$launcher_dir/pid" 6>"$$launcher_dir/pid"; \
		"$$launcher_dir/launch" run "$(APP)" -HaloTranscribeFile "$$wav" -HaloTranscribeRepeat $(LATENCY_REPEAT) \
			-HaloTranscribeInsert $(LATENCY_INSERT) -HaloTranscribeInsertBundle com.apple.TextEdit \
			$(if $(filter YES,$(LATENCY_INSERT)),-HaloTranscribeInsertDocument "$$scratch" \
			-HaloTranscribeInsertDocumentIdentity "$$scratch_identity" \
			-HaloTranscribeInsertDirectoryIdentity "$$scratch_dir_identity" \
			-HaloTranscribeInsertRefusal "$$refusal" -HaloTranscribeInsertRefusalIdentity "$$refusal_identity") \
			<&4 >&6 3>&- 4<&- 5<&- 6>&- & launcher_pid=$$!; \
		exec 4<&- 6>&-; \
		wait "$$launcher_pid"; launch_status=$$?; exec 3>&-; \
		if [ "$$launch_status" -ne 0 ]; then echo "error: $$name: latency launch failed" >&2; exit 1; fi; \
		read -r pid <&5 || exit 1; exec 5<&-; \
		/usr/bin/log show --start "$$start" --predicate "subsystem == \"io.github.camkeith.halo\" AND processID == $$pid" \
			| $(PYTHON) -I Evals/asr-bench/latency.py summarize --fixture $$name --load-start "$$load" \
			--out "$$staged" $(LATENCY_LOG_CHECK) || exit 1; \
	done; mv -f "$$staged" "$(LATENCY_OUT)"

# Every check runs even after an earlier one fails; the target fails if any did.
lint:
	@status=0; \
	xcrun swift-format lint --strict --recursive $(SWIFT_PATHS) || status=1; \
	$(PYTHON) -I Scripts/gen-design.py --check || status=1; \
	$(PYTHON) -I Design/Brand/source/lint_colors.py || status=1; \
	$(PYTHON) -I -S Scripts/design-contrast/check.py > /dev/null || status=1; \
	Scripts/lint-guards.sh || status=1; \
	$(PYTHON) -I Scripts/release_storage_lint.py || status=1; \
	$(PYTHON) -I -B Evals/brain/workflow_guard.py || status=1; \
	$(PYTHON) -I Scripts/catalog-lint.py App/Resources/ModelCatalog.json || status=1; \
	$(PYTHON) -I -B Scripts/release_rehearsal.py notices-lint || status=1; \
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

# Tokens, build, types, the Node tests and Scripts/site-check.py over website/dist; every step runs, the target fails if any did (D40).
site-check:
	@status=0; \
	$(PYTHON) -I Scripts/gen-design.py --check || status=1; \
	$(MAKE) --no-print-directory site-build || status=1; \
	(cd website && $(ASTRO) check --minimumFailingSeverity hint) || status=1; \
	(cd website && node --test tests/*.test.mjs) || status=1; \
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
	$(PYTHON) -I Evals/personalization/dictionary.py build

# A local self-signed identity for Debug builds, kept in its own keychain (add-dev-signing D3).
dev-signing:
	Scripts/dev-signing.sh install

dev-signing-remove:
	Scripts/dev-signing.sh remove

# The sandboxed edition for TestFlight and the Mac App Store (add-macos-testflight). HALO_APP_STORE is set here so it
# reaches the packages too. Signing uses the installed Apple Development identity and no profile; nothing here contacts
# Apple, registers an identifier or uploads. STORE_TEAM also prefixes the app group; it defaults to that identity's team.
STORE_TEAM ?= $(shell security find-certificate -c 'Apple Development' -p 2>/dev/null | openssl x509 -noout -subject -nameopt multiline 2>/dev/null | sed -n 's/.*organizationalUnitName *= //p')
STORE_APP := $(DERIVED)/Build/Products/AppStoreDebug/Halo.app
STORE_ARCHIVE := build/store/Halo.xcarchive
STORE_FLAGS = -project Halo.xcodeproj -scheme HaloAppStore -destination 'platform=macOS,arch=arm64' \
	-derivedDataPath "$(DERIVED)" $(BUILD_SETTINGS) 'OTHER_SWIFT_FLAGS=$$(inherited) -DHALO_APP_STORE' \
	ARCHS=arm64 DEVELOPMENT_TEAM=$(STORE_TEAM)
store-build:
	$(PYTHON) -I -B Scripts/prepare-mlx-build.py store-build AppStoreDebug "$(DERIVED)" $(STORE_FLAGS) \
		-configuration AppStoreDebug

# The store edition's package tests, compiled with its condition into their own build folder.
STORE_TEST = swift test -Xswiftc -DHALO_APP_STORE --scratch-path build/store-tests
test-store:
	$(STORE_TEST)/core --package-path Packages/HaloCore --filter ModelStoreLocationTests
	$(STORE_TEST)/data --package-path Packages/HaloData --filter StoreEdition
	$(STORE_TEST)/platform --package-path Packages/HaloPlatform --filter StoreEdition
	$(STORE_TEST)/ui --package-path Packages/HaloUI --filter StoreEdition

# The store edition's windows into build/store-snapshots, with ONLY as in `make snapshots`. Run `make store-build` first.
store-snapshots:
	Scripts/store-snapshots.sh "$(STORE_APP)" '$(ONLY)'

# Import and export on a granted folder, inside the real sandbox. Run `make store-build` first; needs a GUI session.
store-probe:
	Scripts/store-probe.sh "$(STORE_APP)"

# STORE_CHECK_APP names another copy, for example the app inside the archive.
STORE_CHECK_APP ?= $(STORE_APP)
store-check:
	Scripts/store-check.sh "$(STORE_CHECK_APP)"

store-archive:
	$(PYTHON) -I -B Scripts/prepare-mlx-build.py store-archive AppStore "$(DERIVED)" $(STORE_FLAGS) \
		$(NDEBUG_SETTING) -configuration AppStore -archivePath "$(STORE_ARCHIVE)"
	Scripts/store-check.sh "$(STORE_ARCHIVE)/Products/Applications/Halo.app"

# Lead only: a Release build, its smoke checks (ad hoc, before signing), then Developer ID signing, notarization and
# stapling of the app and a DMG under build/release-local/. Publishes nothing; the only upload is Apple's notary
# service. TEAM_ID, SIGN_IDENTITY and NOTARY_PROFILE (a notarytool keychain profile) have no defaults.
release-local:
	@test -n "$(TEAM_ID)" && test -n "$(SIGN_IDENTITY)" && test -n "$(NOTARY_PROFILE)" || \
		{ echo "error: set TEAM_ID, SIGN_IDENTITY and NOTARY_PROFILE" >&2; exit 2; }
	$(MAKE) --no-print-directory build CONFIG=Release
	$(MAKE) --no-print-directory smoke CONFIG=Release
	TEAM_ID='$(TEAM_ID)' SIGN_IDENTITY='$(SIGN_IDENTITY)' NOTARY_PROFILE='$(NOTARY_PROFILE)' \
		Scripts/release-local.sh $(DERIVED)/Build/Products/Release/Halo.app build/release-local
