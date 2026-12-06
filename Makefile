LQL_OPERATIONS := help deps deps-debug deps-release deps-cross toolchain-check toolchain-policy-check development-runtime-check dependency-cache-check dependency-cache-privacy-regression tar-portability-check lifecycle-check lifecycle-version-contract ctest-contract target-tool-check build build-debug build-release build-debug-lua test test-debug mutation-literal-parity shared-only-smoke cross-build cross-test lua-test lua-rock lua-rock-toolchain-override-check lua-cli-smoke lua-cli-clql-parity lua-cli-parity lua-env release-lua-artifacts lua-artifact-smoke lua-artifact-privacy-regression valgrind fuzz-smoke fuzz install-smoke clql-smoke clql-selector-parity clql-mutation-parity package package-clql package-source package-source-smoke source-manifest-exactness package-checksums package-verify release-upload-list verify-release-archives verify-release-privacy release-matrix release-pipeline prerelease prerelease-hardening prerelease-live release print-release-version test-all print-test-all-gates test-all-timed test-all-gates selector-ast-contract sdk-parity-contract direct-reset direct-no-lonejson direct-probe direct-bench direct-callback-whitespace direct-live-heap sdk-parity-gate direct-parity-matrix direct-perf-gate direct-profile-hotspots bench-gate perf-gate finalize-slice format clean clean-dist

LQL_BUILD_JOBS ?= 8
LQL_BINARY_PACKAGE_DIR ?= build/package-binary
LQL_SOURCE_REHEARSAL_DIR ?= build/package-source-rehearsal
LQL_LUA_REHEARSAL_DIR ?= build/package-lua-rehearsal
LQL_OPERATIONS += reference-lql reference-benchmarks cli-parity-driver cli-parity-contract format-check test-release thread-stack-check musl-stack-check package-qemu-smoke
.DEFAULT_GOAL := help
.PHONY: $(LQL_OPERATIONS) lifecycle-workspace
export CMAKE_BUILD_PARALLEL_LEVEL := $(LQL_BUILD_JOBS)
export CTEST_PARALLEL_LEVEL := 1
export TMPDIR := $(CURDIR)/build/tmp

# Multiple public operations share mutable build/install trees.
.NOTPARALLEL:

$(filter-out help clean clean-dist print-test-all-gates print-release-version release-upload-list lua-env release-pipeline prerelease prerelease-hardening,$(LQL_OPERATIONS)): | lifecycle-workspace

lifecycle-workspace:
	@sh scripts/check_owned_path.sh '$(CURDIR)/build' '$(CURDIR)/dist' '$(CURDIR)/.cache'
	@sh scripts/check_owned_path.sh --no-symlinks build/tmp
	@mkdir -p "$(TMPDIR)"

override LQL_STANDARD_GATES := cli-parity-contract lifecycle-check lifecycle-version-contract target-tool-check toolchain-policy-check ctest-contract selector-ast-contract sdk-parity-contract direct-reset direct-no-lonejson test test-release musl-stack-check development-runtime-check mutation-literal-parity shared-only-smoke lua-test lua-rock-toolchain-override-check lua-cli-smoke lua-cli-clql-parity lua-cli-parity lua-artifact-privacy-regression dependency-cache-privacy-regression valgrind fuzz-smoke install-smoke clql-smoke clql-selector-parity clql-mutation-parity package-verify sdk-parity-gate direct-perf-gate direct-callback-whitespace direct-live-heap format-check
TEST_ALL_GATES ?= $(LQL_STANDARD_GATES)

# Resolve the public wrappers that share the same Make prerequisite graph.
lifecycle_goals := $(MAKECMDGOALS) $(if $(filter test-all-gates,$(MAKECMDGOALS)),$(TEST_ALL_GATES))
lifecycle_goals += $(if $(filter release-proof,$(MAKECMDGOALS)),$(LQL_STANDARD_GATES) release-matrix)
lua_artifact_preflight := $(if $(filter lua-artifact-smoke,$(lifecycle_goals)),lua-artifact-inputs)
lua_rock_preflight := $(if $(filter lua-rock lua-cli-smoke lua-cli-clql-parity lua-cli-parity,$(lifecycle_goals)),lua-rock-inputs)
full_matrix_preflight := $(if $(LQL_RELEASE_TARGETS),,$(if $(filter cross-build release-matrix,$(lifecycle_goals)),release-matrix-inputs))

help:
	@printf '%s\n' \
	  'make deps-debug    ensure native debug Bootlin GCC lifecycle tools' \
	  'make deps-release  ensure all release Bootlin GCC lifecycle tools' \
	  'make deps-cross    ensure all cross Bootlin GCC lifecycle tools' \
	  'make deps          ensure cached Bootlin GCC and AFL++ lifecycle tools' \
	  'make toolchain-check  run resolver syntax and unit checks' \
	  'make toolchain-policy-check prove Linux builds reject host compilers unless explicitly overridden' \
	  'make development-runtime-check verify local executables use the selected Bootlin loader and RPATH' \
	  'make dependency-cache-check  verify shared dependency-cache resolution' \
	  'make dependency-cache-privacy-regression  prove release privacy rejects dependency-cache paths' \
	  'make tar-portability-check  verify package tar option detection' \
	  'make lifecycle-check  verify lifecycle preset/command contract' \
	  'make lifecycle-version-contract  verify exact-tag and override version contract' \
	  'make ctest-contract  verify CTest labels and timeouts' \
	  'make target-tool-check  verify target inspection tool discovery' \
	  'make build        prepare native and Lua debug builds and editor databases' \
	  'make build-debug   build the debug self-contained liblql direct-execution implementation' \
	  'make build-release build the optimized self-contained liblql direct-execution implementation' \
	  'make build-debug-lua build the Lua 5.5 facade module' \
	  'make test          build and run the direct-stream test suite' \
	  'make test-debug    alias for make test' \
	  'make test-release  run the optimized native CTest suite' \
	  'make thread-stack-check verify default and 64 KiB workers on glibc/musl, Debug/Release' \
	  'make mutation-literal-parity  verify C and pinned Go mutation literal semantics' \
	  'make shared-only-smoke  configure, build, and test without liblql.a' \
	  'make cross-build   build and verify release cross-target package matrix' \
	  'make cross-test    run cross-target tool and Darwin linker-route checks' \
	  'make lua-test      build and run Lua 5.5 facade smoke tests' \
	  'make lua-rock      install Lua facade into repo-local LuaRocks tree' \
	  'make lua-rock-toolchain-override-check  verify Lua rock honors the explicit compiler override' \
	  'make lua-cli-smoke run installed lql.lua CLI smoke tests' \
	  'make lua-cli-clql-parity compare lql.lua output against clql' \
	  'make lua-cli-parity compare lql.lua output against Go lql' \
	  'make lua-env       print environment for repo-local LuaRocks tree' \
	  'make lua-artifact-smoke verify Lua release artifacts' \
	  'make lua-artifact-privacy-regression verify Lua artifact leak fixtures fail closed' \
	  'make valgrind      run native Valgrind Memcheck gate' \
	  'make fuzz-smoke    build AFL++ target and verify instrumentation' \
	  'make fuzz          run the standard bounded AFL++ smoke gate' \
	  'make install-smoke install SDK and build CMake/pkg-config consumers, including multiarch pkg-config' \
	  'make clql-smoke    build clql and run CLI smoke tests' \
	  'make clql-selector-parity compare clql selector output against Go lql' \
	  'make clql-mutation-parity compare clql mutation output against Go lql' \
	  'make package       build host liblql SDK and checksum manifest' \
	  'make package-clql  build host static clql runtime archive and append checksum' \
  'make package-source rehearse the source archive under build/package-source-rehearsal' \
	  'make package-source-smoke verify source archive from checksum manifest' \
	  'make source-manifest-exactness verify source archive payload matches RELEASE_MANIFEST' \
		  'make package-checksums verify the release checksum manifest' \
		  'make package-verify rehearse host packages under build/package-binary' \
	  'make package-qemu-smoke run small SDK/CLI smokes against all four packaged ARM/libc pairs' \
		  'make release-upload-list print manifest-selected release upload files' \
		  'make verify-release-archives verify checksum-listed release archives' \
	  'make verify-release-privacy verify release artifact privacy/relocatability' \
	  'make release-matrix build and verify all available SDK target packages' \
	  'make prerelease    run the full release proof graph without cleaning first' \
	  'make prerelease-hardening alias for prerelease until extra hardening exists' \
	  'make prerelease-live fail-closed placeholder for opt-in live checks' \
	  'make release       require signed tagged default-branch commit, clean, then prove release' \
	  'make print-release-version print the version used by package/release targets' \
	  'make test-all      run reset, dependency, test, memcheck, parity, and heap gates with elapsed time' \
	  'make selector-ast-contract  verify selector AST oracle inventory and source contract' \
	  'make sdk-parity-contract  verify SDK parity gate coverage contract' \
	  'make direct-reset  verify removed execution architecture stays removed' \
	  'make direct-no-lonejson  verify liblql has no LoneJSON runtime dependency' \
	  'make direct-probe  build the optimized direct-execution probe' \
	  'make direct-bench  build the optimized direct benchmark runner' \
	  'make direct-callback-whitespace  verify whitespace callback capture uses compact spool' \
	  'make direct-live-heap  run Massif live-heap gate for direct execution' \
	  'make sdk-parity-gate  run fast liblql SDK-vs-Go parity gate' \
	  'make direct-parity-matrix run broader liblql SDK-vs-Go parity matrix' \
	  'make direct-perf-gate run selected hard C-vs-Go direct performance/RSS gate' \
	  'make direct-profile-hotspots profile tight GCC direct-execution rows with perf' \
	  'make bench-gate    run the accepted direct-execution performance gate' \
	  'make perf-gate     alias for bench-gate' \
	  'make finalize-slice run formatting, Bootlin policy/runtime, and debug test checks' \
	  'make format        format retained C sources' \
	  'make clean-dist    remove generated release artifacts under dist/' \
	  'make clean         remove generated build and release output'

deps:
	@sh scripts/deps.sh

deps-debug: | $(lua_artifact_preflight) $(lua_rock_preflight) $(full_matrix_preflight)
	@sh scripts/deps.sh x86_64-linux-gnu >/dev/null

deps-release:
	@sh scripts/deps.sh

deps-cross:
	@sh scripts/deps.sh cross

toolchain-check: lifecycle-test-configure
	@mkdir -p "$(TMPDIR)"
	@ctest --test-dir build/lifecycle-check -R '^lifecycle.(toolchains|afl|integration)$$' --stop-on-failure --output-on-failure --no-tests=error

.PHONY: lifecycle-test-configure
lifecycle-test-configure: | lifecycle-workspace
	@cd -P . && cmake -S tests/lifecycle -B build/lifecycle-check

toolchain-policy-check:
	@sh scripts/check_toolchain_policy.sh

development-runtime-check: build-debug build-debug-lua
	@sh scripts/check_development_runtime.sh

dependency-cache-check: lifecycle-test-configure
	@ctest --test-dir build/lifecycle-check -R '^lifecycle.dependency_cache$$' --stop-on-failure --output-on-failure --no-tests=error

dependency-cache-privacy-regression:
	@sh scripts/check_dependency_cache_privacy_regression.sh

tar-portability-check: lifecycle-test-configure
	@ctest --test-dir build/lifecycle-check -R '^lifecycle.tar$$' --stop-on-failure --output-on-failure --no-tests=error

lifecycle-check: lifecycle-test-configure build sdk-parity-contract
	@ctest --test-dir build/lifecycle-check -LE packaging --stop-on-failure --output-on-failure --no-tests=error
	@cmake -P tests/lifecycle/presets.cmake
	@sh scripts/check_release_targets.sh

lifecycle-version-contract:
	@bash scripts/check_lifecycle_version_contract.sh

ctest-contract: build-debug

target-tool-check:
	@mkdir -p "$(TMPDIR)"
	@bash -n scripts/discover_target_tools.sh
	@sh scripts/test_discover_target_tools.sh
	@sh scripts/check_darwin_linker_route.sh

build: build-debug build-debug-lua

selector-ast-contract:
	@sh scripts/check_selector_ast_contract.sh

sdk-parity-contract:
	@sh scripts/check_sdk_parity_contract.sh

build-debug: | $(if $(filter cross-build,$(lifecycle_goals)),$(full_matrix_preflight))
	@sh scripts/build.sh

build-release: deps-debug
	@cd -P . && cmake --preset release -ULQL_VERSION_OVERRIDE && cmake --build --preset release

.PHONY: prepare-native-sdk
prepare-native-sdk: build-release
	@sh scripts/install_lua_sdk.sh build/release build/lua-sdk

build-debug-lua: prepare-native-sdk
	@cd -P . && cmake --preset debug-lua -ULQL_VERSION_OVERRIDE && \
	  cmake --build --preset debug-lua --target lql_lua_core lql_lua_runner lql_lua_fault_test
	@scripts/check_lua_symbols.sh build/debug-lua/lua/lql/core.so build/debug-lua

test: build-debug
	@ctest --preset debug --stop-on-failure --no-tests=error

test-debug: test

test-release: build-release
	@ctest --test-dir build/release --stop-on-failure --output-on-failure --no-tests=error

mutation-literal-parity: test
	@cd reference/go-benchmark && go test .

shared-only-smoke:
	@sh scripts/check_shared_only_build.sh

thread-stack-check: test-release musl-stack-check

musl-stack-check: test
	@sh scripts/check_thread_stack.sh

cross-build: release-matrix-inputs $(if $(LQL_RELEASE_TARGETS),,build-debug-lua thread-stack-check)
	@sh scripts/cross_build.sh

cross-test:
	@sh scripts/cross_test.sh

lua-test: build-debug-lua
	@cd -P . && ctest --preset debug-lua

.PHONY: lua-rock-inputs
lua-rock-inputs:
	@sh scripts/build_lua_rock.sh --check-inputs

lua-rock: lua-rock-inputs build-debug-lua
	@sh scripts/build_lua_rock.sh
	@sh scripts/check_lua_rock.sh

lua-rock-toolchain-override-check: build-debug-lua
	@sh scripts/check_lua_rock_toolchain_override.sh

lua-cli-smoke: lua-rock
	@sh scripts/check_lua_cli_smoke.sh

cli-parity-driver:
	@cd -P . && cmake -S tests/cli-parity -B build/cli-parity -G Ninja && cmake --build build/cli-parity

cli-parity-contract: cli-parity-driver
	@ctest --test-dir build/cli-parity -R '^cli\.(EmptySelection|LuaChildEnvironment)$$' --stop-on-failure --output-on-failure --no-tests=error

reference-lql:
	@cd reference/go-benchmark && go build -o ../../build/reference-lql pkt.systems/lql/cmd/lql

lua-cli-clql-parity: build-release lua-rock cli-parity-driver
	@ctest --test-dir build/cli-parity -R '^cli.LuaC$$' --stop-on-failure --output-on-failure --no-tests=error

lua-cli-parity: lua-rock reference-lql cli-parity-driver
	@ctest --test-dir build/cli-parity -R '^cli.LuaGo$$' --stop-on-failure --output-on-failure --no-tests=error

lua-env:
	@printf "export LUA_PATH='%s/share/lua/5.5/?.lua;%s/share/lua/5.5/?/init.lua;;'\n" "$$(pwd -P)/build/luarocks" "$$(pwd -P)/build/luarocks"
	@printf "export LUA_CPATH='%s/lib/lua/5.5/?.so;%s/lib/lua/5.5/?/core.so;;'\n" "$$(pwd -P)/build/luarocks" "$$(pwd -P)/build/luarocks"
	@printf "export LQL_LUA_RUNNER='%s/build/debug-lua/lql_lua_runner'\n" "$$(pwd -P)"
	@printf "export LQL_LUA_SDK_PREFIX='%s/build/lua-sdk'\n" "$$(pwd -P)"

release-lua-artifacts: | $(lua_artifact_preflight)
	@LQL_PACKAGE_CHECKSUM_MODE=reset LQL_DIST_DIR="$(LQL_LUA_REHEARSAL_DIR)" sh scripts/package_lua.sh

.PHONY: lua-artifact-inputs
lua-artifact-inputs:
	@LQL_PACKAGE_CHECKSUM_MODE=reset LQL_DIST_DIR="$(LQL_LUA_REHEARSAL_DIR)" sh scripts/package_lua.sh --check-inputs

lua-artifact-smoke: lua-artifact-inputs build-debug-lua release-lua-artifacts
	@LQL_DIST_DIR="$(LQL_LUA_REHEARSAL_DIR)" sh scripts/validate_luarocks.sh

lua-artifact-privacy-regression:
	@sh scripts/check_lua_artifact_privacy_regression.sh

valgrind: build-debug build-debug-lua
	@sh scripts/check_valgrind.sh

fuzz-smoke:
	@sh scripts/fuzz.sh

fuzz: fuzz-smoke

install-smoke: prepare-native-sdk lifecycle-test-configure
	@LQL_INSTALL_PREFIX=build/lua-sdk ctest --test-dir build/lifecycle-check -L packaging --stop-on-failure --output-on-failure --no-tests=error

clql-smoke: build-release reference-lql cli-parity-driver
	@LQL_GO_CLI_PATH=build/reference-lql sh scripts/check_clql_smoke.sh
	@ctest --test-dir build/cli-parity -R '^cli.ClqlXattr$$' --stop-on-failure --output-on-failure --no-tests=error

clql-selector-parity: build-release reference-lql cli-parity-driver
	@ctest --test-dir build/cli-parity -R '^cli.Selector$$' --stop-on-failure --output-on-failure --no-tests=error

clql-mutation-parity: build-release reference-lql cli-parity-driver
	@ctest --test-dir build/cli-parity -R '^cli.Mutation$$' --stop-on-failure --output-on-failure --no-tests=error

package:
	@LQL_BINARY_PACKAGE_DIR="$(LQL_BINARY_PACKAGE_DIR)" sh scripts/package.sh x86_64-linux-gnu binary

package-clql: package
	@LQL_BINARY_PACKAGE_DIR="$(LQL_BINARY_PACKAGE_DIR)" sh scripts/package.sh x86_64-linux-gnu binary cli

# Check every requested verification workspace before running the shared producer.
package-source: | $(if $(filter package-source-smoke,$(lifecycle_goals)),source-smoke-inputs) \
                  $(if $(filter source-manifest-exactness,$(lifecycle_goals)),source-manifest-inputs)
	@LQL_PACKAGE_CHECKSUM_MODE=reset LQL_DIST_DIR="$(LQL_SOURCE_REHEARSAL_DIR)" sh scripts/stage_release_sources.sh

.PHONY: source-smoke-inputs
source-smoke-inputs:
	@LQL_PACKAGE_CHECKSUM_MODE=reset LQL_DIST_DIR="$(LQL_SOURCE_REHEARSAL_DIR)" sh scripts/stage_release_sources.sh --check-inputs

package-source-smoke: package-source
	@LQL_DIST_DIR="$(LQL_SOURCE_REHEARSAL_DIR)" sh scripts/package-verify.sh source

.PHONY: source-manifest-inputs
source-manifest-inputs:
	@LQL_DIST_DIR="$(LQL_SOURCE_REHEARSAL_DIR)" sh scripts/check_source_manifest_exactness.sh --check-inputs

source-manifest-exactness: package-source
	@LQL_DIST_DIR="$(LQL_SOURCE_REHEARSAL_DIR)" sh scripts/check_source_manifest_exactness.sh

package-checksums:
	@sh scripts/package-verify.sh checksums

package-verify: package-clql
	@LQL_BINARY_PACKAGE_DIR="$(LQL_BINARY_PACKAGE_DIR)" sh scripts/package-verify.sh binary

package-qemu-smoke:
	@sh scripts/package-verify.sh qemu

release-upload-list:
	@sh scripts/print_release_uploads.sh --complete

verify-release-archives:
	@sh scripts/verify_release_artifacts.sh

verify-release-privacy:
	@sh scripts/verify_release_privacy.sh

.PHONY: release-matrix-inputs
release-matrix-inputs:
	@sh scripts/package_matrix.sh --check-inputs

release-matrix: release-matrix-inputs $(if $(LQL_RELEASE_TARGETS),,build-debug-lua)
	@sh scripts/run_linux_release_matrix.sh

# The matrix supplies binary artifact proof and source reconstruction supplies
# the native Release suite. The version contract runs before this proof graph.
release-pipeline:
	@$(MAKE) --no-keep-going full-release-targets release-matrix-inputs lifecycle-version-contract release-proof

prerelease: release-pipeline

.PHONY: release-proof
release-proof: full-release-targets release-matrix-inputs $(filter-out package-verify lifecycle-version-contract test-release,$(LQL_STANDARD_GATES)) direct-parity-matrix release-matrix

.PHONY: full-release-targets
full-release-targets:
	@test -z "$$LQL_RELEASE_TARGETS" || { echo 'release pipeline: unset LQL_RELEASE_TARGETS to verify the full matrix' >&2; exit 1; }

prerelease-hardening: prerelease

prerelease-live:
	@printf '%s\n' 'SKIP: liblql has no live external-provider prerelease checks'

release:
	@sh scripts/check_release_commit.sh
	@$(MAKE) release-matrix-inputs LQL_DIST_DIR=dist
	@$(MAKE) lifecycle-version-contract
	@$(MAKE) clean
	@$(MAKE) --no-keep-going release-proof LQL_DIST_DIR=dist

print-release-version:
	@sh scripts/release_version.sh

test-all:
	@$(MAKE) --no-print-directory -f Makefile test-all-timed

test-all-timed:
	@time $(MAKE) --no-print-directory test-all-gates

print-test-all-gates:
	@printf '%s\n' '$(TEST_ALL_GATES)'

.PHONY: check-test-all-gates
test-all-gates: check-test-all-gates $(TEST_ALL_GATES)

check-test-all-gates:
	@test -n '$(strip $(TEST_ALL_GATES))' || { echo 'test-all: empty gate selection' >&2; exit 1; }

direct-reset:
	@sh scripts/check_direct_execution_reset.sh

direct-no-lonejson: build-debug build-release
	@sh scripts/check_no_lonejson_dependency.sh

direct-probe: build-release

direct-bench: build-release

direct-callback-whitespace: direct-bench
	@LQL_DIRECT_BENCH_PATH=build/release/lql_direct_bench sh scripts/check_direct_callback_whitespace.sh

direct-live-heap: direct-bench
	@LQL_DIRECT_BENCH_PATH=build/release/lql_direct_bench sh scripts/check_direct_live_heap.sh

reference-benchmarks:
	@mkdir -p build
	@cd reference/go-benchmark && go build -o ../../build/reference-lqlbench ./cmd/lqlbench
	@cd reference/go-benchmark && go build -o ../../build/reference-benchvalidate ./cmd/benchvalidate

sdk-parity-gate: direct-bench reference-benchmarks
	@LQL_DIRECT_BENCH_PATH=build/release/lql_direct_bench LQL_GO_BENCH_PATH=build/reference-lqlbench LQL_BENCHVALIDATE_PATH=build/reference-benchvalidate sh scripts/check_direct_parity_smoke.sh

direct-parity-matrix: direct-bench reference-benchmarks
	@LQL_DIRECT_BENCH_PATH=build/release/lql_direct_bench LQL_GO_BENCH_PATH=build/reference-lqlbench LQL_BENCHVALIDATE_PATH=build/reference-benchvalidate sh scripts/check_direct_parity_matrix.sh

direct-perf-gate: direct-bench reference-benchmarks
	@LQL_DIRECT_BENCH_PATH=build/release/lql_direct_bench LQL_GO_BENCH_PATH=build/reference-lqlbench LQL_BENCHVALIDATE_PATH=build/reference-benchvalidate sh scripts/check_direct_perf_gate.sh

direct-profile-hotspots: direct-bench
	@LQL_DIRECT_BENCH_PATH=build/release/lql_direct_bench sh scripts/profile_direct_hotspots.sh

bench-gate: direct-perf-gate

perf-gate: bench-gate

finalize-slice: format toolchain-policy-check development-runtime-check
	@$(MAKE) --no-print-directory format-check

format:
	@clang-format -i include/lql/*.h src/*.c src/*.h tools/lql_direct_bench.c tools/lql_lua_runner.c tools/clql.c fuzz/json_fuzz.c lua/lql_core.c lua/*.h tests/lua_fault_test.c tests/glibc_test_stack.c tests/thread_stack_test.c tests/workspace_alloc_test.c tests/qemu/consumer.c examples/*.c

format-check:
	@clang-format --dry-run --Werror include/lql/*.h src/*.c src/*.h tools/lql_direct_bench.c tools/lql_lua_runner.c tools/clql.c fuzz/json_fuzz.c lua/lql_core.c lua/*.h tests/lua_fault_test.c tests/glibc_test_stack.c tests/thread_stack_test.c tests/workspace_alloc_test.c tests/qemu/consumer.c examples/*.c
	@unformatted=$$(gofmt -l tests/cli-parity/*.go) && test -z "$$unformatted"

clean-dist:
	@./scripts/clean.sh dist

clean:
	@./scripts/clean.sh
