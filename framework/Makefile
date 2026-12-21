# The LeanNative framework's own checks; the root Makefile runs them.
#   make check         build · axiom gate · protocol harness against the fake CLI and both Lean shells · native
#                      support tests (the manifest's too) · the journeys' text patterns and Html's
#                      decorations · the release tool (App Store Connect against a fake) · the CI scripts'
#                      tests (export-evidence)
PY   := /opt/homebrew/bin/python3
FAKE := $(PY) scripts/fake_cli.py
BIN  := lean/.lake/build/bin
# The executables each check runs: a check made alone builds its own, and `check` builds them all at once.
PROTOCOL_EXES := cli-test-app cmdcli-test-app
NATIVE_EXES   := background-run-test clients-test effect-scope-test manifest-test regex-test html-test \
                 native-runtime-test english-journey-test
RELEASE_EXES  := leannative-release release-test
# The checks `check` runs side by side, once their executables are built.
SIDE_BY_SIDE  := run-protocol run-native-support run-release scripts

.PHONY: build axioms protocol run-protocol native-support run-native-support release run-release scripts check

build:
	cd lean && lake build && lake build LeanNative.Journey LeanNative.Journey.English LeanNative.Journey.Regex

axioms:
	scripts/check-axioms.sh lean LeanNative/Proofs.lean

# The harness itself is validated against an independent stdlib implementation of the protocol (fake_cli.py, with
# the list-shaped checks), then drives the Lean shells, assuming nothing about the app: a small app on
# LeanNative.Cli and the same with commands on LeanNative.CmdCli (LeanNativeTest/CliApp.lean), each after its own
# `selftest`. The harness waits 0.1 s after every reply, so the three runs go side by side, printed in turn.
protocol:
	cd lean && lake build $(PROTOCOL_EXES)
	@$(MAKE) --no-print-directory run-protocol
run-protocol:
	$(BIN)/cli-test-app selftest && $(BIN)/cmdcli-test-app selftest
	@out="$$(mktemp -d)"; \
	$(PY) -I scripts/protocol_test.py --shape list "$(FAKE)" > "$$out/fake_cli.py" 2>&1 & fake=$$!; \
	$(PY) -I scripts/protocol_test.py $(BIN)/cli-test-app > "$$out/cli-test-app" 2>&1 & cli=$$!; \
	$(PY) -I scripts/protocol_test.py $(BIN)/cmdcli-test-app > "$$out/cmdcli-test-app" 2>&1 & cmd=$$!; \
	status=0; wait $$fake || status=1; wait $$cli || status=1; wait $$cmd || status=1; \
	for run in fake_cli.py cli-test-app cmdcli-test-app; do echo "protocol_test.py: $$run"; cat "$$out/$$run"; done; \
	rm -rf "$$out"; exit $$status

# The optional native support modules (LeanNative/Native/*), with no simulator: BackgroundRun's lifecycle, the
# typed clients against wire fixtures, EffectScope's invalidation, and the app manifest's checks and spec; the
# journeys' text patterns (Journey.Regex, escapeRegex) and Html's chained decorations on the wire; the native
# runtime itself (Native.runtime) with a `perform` that throws; and the English journey DSL against a stand-in
# for the simulator's driver.
native-support:
	cd lean && lake build $(NATIVE_EXES)
	@$(MAKE) --no-print-directory run-native-support
run-native-support:
	cd lean && .lake/build/bin/background-run-test && .lake/build/bin/clients-test && .lake/build/bin/effect-scope-test \
	  && .lake/build/bin/manifest-test && .lake/build/bin/regex-test && .lake/build/bin/html-test \
	  && .lake/build/bin/native-runtime-test && .lake/build/bin/english-journey-test

# The release tool (LeanNativeRelease) against openssl, plutil, codesign and clang on this Mac: tokens, the
# policy, a small signed app through the bundle checks, and every App Store Connect step but `upload` against
# scripts/fake_asc.py, a local stand-in for the API.
release:
	cd lean && lake build $(RELEASE_EXES)
	@$(MAKE) --no-print-directory run-release
run-release:
	cd lean && .lake/build/bin/release-test $(PY) ../scripts/fake_asc.py

# framework/native/ci's scripts, against fixtures: export-evidence and the others' Python, and check-no-swift
# against small apps clang links here (scripts/tests).
scripts:
	$(PY) -I -m unittest discover -s scripts/tests

# The build and the axiom gate, then every executable the checks run in one lake build (lake builds side by side
# in one package would race over the same outputs), then the four checks side by side, each one's output printed
# whole, in turn, once all are done. protocol is mostly its 0.1 s waits and scripts mostly ffmpeg, so side by side
# they take about as long as the longer of the two, where one after another they took the sum of all four.
check: build axioms
	cd lean && lake build $(PROTOCOL_EXES) $(NATIVE_EXES) $(RELEASE_EXES)
	@out="$$(mktemp -d)"; \
	for t in $(SIDE_BY_SIDE); do \
	  { $(MAKE) --no-print-directory $$t > "$$out/$$t" 2>&1; echo $$? > "$$out/$$t.status"; } & \
	done; \
	wait; status=0; \
	for t in $(SIDE_BY_SIDE); do \
	  code="$$(cat "$$out/$$t.status" 2>/dev/null || echo 1)"; \
	  if [ "$$code" = 0 ]; then echo "make $$t: passed"; else echo "make $$t: FAILED (exit $$code)"; status=1; fi; \
	  cat "$$out/$$t"; rm -f "$$out/$$t" "$$out/$$t.status"; \
	done; \
	rmdir "$$out"; exit $$status
