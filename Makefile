# Building and installing lunette.
#
# docs/development/build-and-development.md states the installed paths. Five sets ship:
#
#   $(PREFIX)/bin/lunette              the binary
#   $(PREFIX)/bin/lunctl               the control client
#   $(PREFIX)/lib/lunette/             LOVR and the shared libraries it needs
#   $(PREFIX)/share/lunette/            Lua modules and LÖVR definitions
#   $(SYSCONFDIR)/xdg/lunette/          the default configuration
#
# PREFIX and SYSCONFDIR are compiled into the binary through `option_env!`, so
# the build and the install share one prefix. DESTDIR prefixes every
# destination and is never compiled in.

PREFIX ?= /usr/local
SYSCONFDIR ?= /etc
DESTDIR ?=

CARGO ?= cargo
PROFILE ?= release
CARGO_TARGET_DIR ?= target

INSTALL ?= install
PATCHELF ?= patchelf
INSTALL_PROGRAM ?= $(INSTALL) -m 755
INSTALL_DATA ?= $(INSTALL) -m 644
FIND ?= find

# Cargo names the `dev` profile's directory `debug`.
profile_dir := $(if $(filter dev,$(PROFILE)),debug,$(PROFILE))
build_dir := $(CARGO_TARGET_DIR)/$(profile_dir)

bindir := $(DESTDIR)$(PREFIX)/bin
libdir := $(DESTDIR)$(PREFIX)/lib/lunette
datadir := $(DESTDIR)$(PREFIX)/share/lunette
luadir := $(datadir)/lua
confdir := $(DESTDIR)$(SYSCONFDIR)/xdg/lunette

export LUNETTE_PREFIX = $(PREFIX)
export LUNETTE_SYSCONFDIR = $(SYSCONFDIR)

.PHONY: all build run bindings install install-binary install-lua install-config bench-desktop check check-all check-native check-install check-format check-stylua check-headset check-headset-runtime check-codegen check-graphics check-benchmarks check-benchmark-layout check-benchmark-graph check-benchmark-desktop check-benchmark-offscreen check-rust check-clippy check-test check-frame-trace check-definitions check-luau check-bindings check-lua clean

# The generator owns the install list. It omits the testing root.
install_manifest := $(CARGO) run -p lunette-generate-definitions -- --manifest

all: build

build:
	$(CARGO) build --profile $(PROFILE) --workspace

# Applications start from the environment that the caller had before direnv
# loaded the development shell, because its libraries are for lunette alone.
# `nix develop` does not record that environment, so there they inherit the
# shell's.
application_environment := $(if $(DIRENV_DIFF),$(if $(XDG_RUNTIME_DIR),$(XDG_RUNTIME_DIR)/lunette-application-environment))
make_variables := MAKEFLAGS MAKELEVEL MFLAGS MAKE_TERMOUT MAKE_TERMERR LUNETTE_PREFIX LUNETTE_SYSCONFDIR

run:
	$(if $(application_environment),@umask 077 && direnv exec / env $(addprefix -u ,$(make_variables)) -0 > "$(application_environment)")
	LUNETTE_APPLICATION_ENVIRONMENT="$(application_environment)" LUNETTE_STDLIB_PATH="$(CURDIR)/lua" LUNETTE_CONFIG_PATH="$(CURDIR)/dev" $(CARGO) run -p lunette --bin lunette -- $(ARGS)

# BENCH_ARGS accepts the custom harness options, such as --rounds 9 --frames 1200.
bench-desktop:
	$(CARGO) bench -p lunette --bench desktop -- $(BENCH_ARGS)

# The standing checks a change in this repository can fail. check-all adds the
# tests of the LÖVR and Luau forks, which CI runs when vendor/ or this Makefile
# changes. .github/workflows/ci.yml runs the same targets.
#
# The checks are independent, so these run them in parallel and print each
# one's output when it finishes. Cargo builds for one check at a time and runs
# the checks' tests together.
CHECKS := check-format check-install check-graphics check-rust check-bindings check-benchmarks

check:
	@$(MAKE) --no-print-directory -j --output-sync=target $(CHECKS)

check-all:
	@$(MAKE) --no-print-directory -j --output-sync=target BENCHMARK_MODES=all $(CHECKS) check-native

check-native: check-headset check-codegen

check-format: check-stylua
	$(CARGO) +nightly fmt --all -- --check

check-stylua:
	stylua --check lua etc/xdg/lunette examples dev crates/lunette/tests/luau_check crates/lunette/tests/graphics/fixtures crates/lunette/benches crates/lunette/src/frame_timing/sampler.luau

check-install:
	python3 crates/lunette/tests/fixtures/install.py

# The caller selects Mesa lavapipe explicitly; the harness rejects an absent or hardware ICD.
# nextest gives each fixture a process, so the fixtures render in parallel.
check-graphics:
	$(CARGO) nextest run -p lunette --test graphics

# Split in two because clippy builds through RUSTC_WORKSPACE_WRAPPER and shares
# no artifacts with the tests, so CI runs the halves in parallel.
check-rust: check-clippy check-test

# Dev-dependencies turn the test features on for every target, so the last run
# lints the libraries and binaries with the features they ship with. The
# graphics tests are not a default test target, so they are named.
check-clippy:
	$(CARGO) clippy --workspace --all-targets -- -D warnings
	$(CARGO) clippy -p lunette --test graphics -- -D warnings
	$(CARGO) clippy --workspace --lib --bins -- -D warnings

# The workspace tests include the generated-file, strict Luau, import boundary,
# and annotation checks that the focused targets below run alone. nextest runs
# the tests of every binary in one pool, where `cargo test` runs the binaries
# one after another; it does not run doctests.
check-test: check-frame-trace
	$(CARGO) nextest run --workspace --no-fail-fast
	$(CARGO) test --workspace --doc

check-frame-trace:
	PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s dev/tools -p 'test_analyze_frame_trace.py'

# Fails when a checked-in generated file is stale. `--workspace` resolves the
# features `check-test` does, so the two share one build.
check-definitions:
	$(CARGO) nextest run --workspace --bin lunette-generate-definitions

# The strict check, import boundaries, annotation check, and checker fixtures.
check-luau:
	$(CARGO) nextest run -p lunette --test luau_check

# The bindings reference is generated from a headless run of the shipped desktop
# with the bindings-reference development plugin, by the lunette that `make run`
# builds. docs/development/build-and-development.md#bindings-reference
# describes the run.
bindings_lunette := $(CARGO_TARGET_DIR)/debug/lunette
bindings_reference := PYTHONDONTWRITEBYTECODE=1 python3 dev/tools/bindings_reference.py

bindings:
	$(CARGO) build -p lunette --bin lunette
	$(bindings_reference) write --lunette "$(bindings_lunette)" docs/users/bindings

check-bindings:
	PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s dev/tools -p 'test_bindings_reference.py'
	$(CARGO) build -p lunette --bin lunette
	$(bindings_reference) check --lunette "$(bindings_lunette)" docs/users/bindings

# The checks a change confined to Lua, its documentation, or the examples can fail.
check-lua: check-stylua check-bindings
	$(CARGO) nextest run -p lunette --test lua --test luau_check

# Offscreen validation uses the same explicit lavapipe selection as check-graphics.
# The recorded renderer samples BENCHMARK_MODES, natively compiled by default, and
# the offscreen renderer and the profiler share one interpreted sample. check-all
# and CI sample every execution mode and compare their results. The benchmarks
# are separate targets, so a parallel make runs them together.
BENCHMARK_MODES ?= o2-native

check-benchmarks: check-benchmark-layout check-benchmark-graph check-benchmark-desktop check-benchmark-offscreen

check-benchmark-layout:
	$(CARGO) test --workspace --bench layout_compute -- --bench --smoke

check-benchmark-graph:
	$(CARGO) test -p lunette --bench graph_snapshot -- --bench --smoke

check-benchmark-desktop:
	$(CARGO) test -p lunette --bench desktop -- --smoke $(if $(filter all,$(BENCHMARK_MODES)),,--modes $(BENCHMARK_MODES))

check-benchmark-offscreen:
	$(CARGO) test -p lunette --bench desktop -- --smoke --renderer offscreen --mode o2-interpreter --profile-output "$(abspath $(CARGO_TARGET_DIR)/desktop-profile-smoke.json)"

cmake_jobs = $${CMAKE_BUILD_PARALLEL_LEVEL:-$$(nproc)}

check-headset:
	cmake -S vendor/lovr -B $(CARGO_TARGET_DIR)/headset-tests -DLOVR_BUILD_HEADSET_TESTS=ON -DLOVR_ENABLE_OPENVR=ON -DLOVR_BUILD_EXE=OFF -DLOVR_BUILD_SHARED=OFF -DLOVR_ENABLE_AUDIO=OFF -DLOVR_ENABLE_DATA=OFF -DLOVR_ENABLE_PHYSICS=OFF -DLOVR_USE_GLFW=OFF -DLOVR_USE_LUAJIT=OFF -DLOVR_USE_GLSLANG=ON -DLOVR_USE_STEAM_AUDIO=OFF
	cmake --build $(CARGO_TARGET_DIR)/headset-tests --target headset_native_tests --parallel $(cmake_jobs)
	ctest --test-dir $(CARGO_TARGET_DIR)/headset-tests --output-on-failure -L headset

check-headset-runtime:
	@test -n "$(OPENVR_SCENE_PID)" || { printf '%s\n' 'make: OPENVR_SCENE_PID must name an already-running scene application' >&2; exit 1; }
	cmake -S vendor/lovr -B $(CARGO_TARGET_DIR)/openvr-coexistence -DLOVR_BUILD_SHARED=ON -DLOVR_BUILD_EXE=OFF -DLOVR_BUILD_WITH_SYMBOLS=ON -DLOVR_ENABLE_OPENVR=ON -DLOVR_BUILD_OPENVR_COEXISTENCE=ON -DLOVR_ENABLE_AUDIO=OFF -DLOVR_ENABLE_PHYSICS=OFF -DLOVR_USE_GLFW=OFF -DLOVR_USE_LUAJIT=OFF -DLOVR_USE_GLSLANG=ON -DLOVR_USE_STEAM_AUDIO=OFF
	cmake --build $(CARGO_TARGET_DIR)/openvr-coexistence --target lovr_openvr_coexistence --parallel $(cmake_jobs)
	timeout --signal=TERM --kill-after=5s 90s $(CARGO_TARGET_DIR)/openvr-coexistence/runtime-tests/lovr_openvr_coexistence --expected-scene-pid "$(OPENVR_SCENE_PID)"

CODEGEN_BUILD_DIR ?= $(CARGO_TARGET_DIR)/luau-codegen-tests

check-codegen:
	cmake -S vendor/lovr/deps/luau -B $(CODEGEN_BUILD_DIR) -DCMAKE_BUILD_TYPE=Debug -DLUAU_BUILD_TESTS=ON -DLUAU_BUILD_CLI=OFF -DLUAU_VECTOR_FOUR_WIDE=ON -DLUAU_VECTOR_DOUBLE=OFF
	cmake --build $(CODEGEN_BUILD_DIR) --target Luau.Conformance Luau.UnitTest --parallel $(cmake_jobs)
	$(CODEGEN_BUILD_DIR)/Luau.Conformance --codegen
	$(CODEGEN_BUILD_DIR)/Luau.UnitTest --test-suite=x64Assembly,A64Assembly,IrRegAllocX64
	$(CODEGEN_BUILD_DIR)/Luau.UnitTest --test-case='QuaternionConstant*,A64Float4*'

install: install-binary install-lua install-config

install-binary: build
	@set -eu; \
	rpath=$$($(PATCHELF) --print-rpath "$(build_dir)/lunette"); \
	lovr_build=; \
	old_ifs=$$IFS; IFS=:; \
	for directory in $$rpath; do \
		case "$$directory" in /*) \
			if test -f "$$directory/liblovr.so"; then lovr_build=$$directory; break; fi ;; \
		esac; \
	done; IFS=$$old_ifs; \
	test -n "$$lovr_build" || \
		{ echo "make: the linked liblovr.so was not found in $(build_dir)/lunette's rpath" >&2; exit 1; }; \
	$(INSTALL) -d -m 755 "$(bindir)" "$(libdir)"; \
	$(INSTALL_PROGRAM) "$(build_dir)/lunette" "$(bindir)/lunette"; \
	$(INSTALL_PROGRAM) "$(build_dir)/lunctl" "$(bindir)/lunctl"; \
	$(INSTALL_PROGRAM) "$$lovr_build/liblovr.so" "$(libdir)/liblovr.so"; \
	$(INSTALL_PROGRAM) "$$lovr_build"/bin/* "$(libdir)/"; \
	$(PATCHELF) --set-rpath '$$ORIGIN:$$ORIGIN/../lib/lunette' "$(bindir)/lunette" "$(bindir)/lunctl"; \
	if test -d "$$lovr_build/lovr-openvr"; then \
		$(INSTALL) -d -m 755 "$(libdir)/lovr-openvr"; \
		$(INSTALL_DATA) "$$lovr_build"/lovr-openvr/* "$(libdir)/lovr-openvr/"; \
	fi

# Required manifest entries fail when absent; optional roots may be omitted.
install-lua:
	@set -e; \
	manifest="$$( $(install_manifest) )" || exit $$?; \
	printf '%s\n' "$$manifest" | while read -r source destination; do \
		if test -d "$$source"; then \
			files="$$($(FIND) "$$source" -type d -name tests -prune -o -type f -print)" || exit $$?; \
			if test -n "$$files"; then \
				printf '%s\n' "$$files" | while IFS= read -r file; do \
					relative="$${file#$$source/}"; \
					$(INSTALL) -d "$(DESTDIR)$(PREFIX)/share/lunette/$$(dirname "$$destination/$$relative")" || exit $$?; \
					$(INSTALL_DATA) "$$file" "$(DESTDIR)$(PREFIX)/share/lunette/$$destination/$$relative" || exit $$?; \
				done || exit $$?; \
			fi; \
		elif test -f "$$source"; then \
			$(INSTALL) -d "$(DESTDIR)$(PREFIX)/share/lunette/$$(dirname "$$destination")" || exit $$?; \
			$(INSTALL_DATA) "$$source" "$(DESTDIR)$(PREFIX)/share/lunette/$$destination" || exit $$?; \
		else \
			echo "make: install artifact is missing: $$source" >&2; exit 1; \
		fi; \
	done

# The files cli::DEFAULT_CONFIGURATION embeds. The source .luaurc is excluded,
# because dump-config generates one with absolute installed roots.
install-config:
	$(INSTALL) -d "$(confdir)"
	$(INSTALL_DATA) etc/xdg/lunette/main.luau etc/xdg/lunette/conf.luau "$(confdir)/"

clean:
	$(CARGO) clean
