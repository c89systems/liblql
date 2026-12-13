# liblql

`liblql` is a C implementation of LQL. The active v0 rewrite applies compiled
LQL directly over a self-contained C89 JSON scanner/emitter in liblql. Direct
application does not include `lonejson.h`, link `liblonejson`, or use LoneJSON at
runtime.

## Reset State

The previous LoneJSON-backed application architecture has been removed. This
branch is rebuilding direct application around one scanner state that performs
strict NDJSON framing, JSON validation, selector observation, and compact
emission without a parser/writer event boundary in the hot path. The governing
contract and completion gates are in
[`docs/liblql-self-contained-execution-spec.md`](docs/liblql-self-contained-execution-spec.md).

Streaming inputs are strict NDJSON. Root arrays are hard errors and are never
flattened. This intentionally diverges from Go lql's JSON-stream behavior:
accepting an array document would weaken the NDJSON framing contract. Input may
contain ordinary JSON whitespace but must be standard JSON, including valid
UTF-8 in strings; emitted records are compact JSON plus one newline.

The implementation must prove Go behavioral parity on accepted parity rows and
at least 1.0x GCC C/Go performance on every accepted benchmark row. JSON scalar
equality intentionally uses liblql's typed JSON semantics instead of the pinned
Go library's selector-string coercion: unquoted numbers, booleans, and null are
typed, quoted values are strings, and numeric equality compares JSON numbers by
numeric value rather than by source spelling. String predicates (`contains`,
`icontains`, `prefix`, and `iprefix`) are textual LQL operators: their `value`
and `any` needles are strings even when selector text or selector AST JSON uses
scalar-looking values such as `true`, `null`, or `1`. String predicates compare
against JSON string values and the textual form of JSON boolean and number
values; JSON `null` is not treated as text. `lql_stream_apply` live heap, not
RSS, is the primary embedded-memory invariant and must remain at or below 256
KiB, including the 100 MiB current-record gate. Every `lql_new`
receiver also owns an independent 8 MiB allocation budget covering parsed
selectors, projections, mutations, apply plans, parser workspace, replay buffers,
file-value buffers, and compatibility spools. Numeric and temporal workspace is
allocated only when the query needs it. Core library builds reject function
frames larger than 1 KiB; large buffers belong to the receiver allocator.
`make thread-stack-check` runs public API regressions on default and 64 KiB
worker stacks with both glibc and musl in Debug and Release builds, including
deep nesting, concurrent clients, callbacks, projection, and file-value mutation.
Allocation-failure tests also verify quota accounting and cleanup. The
explicitly spooled compatibility executor keeps 64 KiB of the current record in
memory before it spills to disk.

## Apply Contracts

`lql_stream_apply` is the public true-streaming API. It validates arbitrary
whitespace-tolerant NDJSON with bounded internal state. Decision callbacks work
with any valid input supported by its bounded one-pass scanner. Plans wider
than that scanner return `LQL_STATUS_UNSUPPORTED` before input is consumed;
use the separately named compatibility API when arbitrary-width execution is
required. Selected-record output and value callbacks require the
caller to provide compact input and a `range_writer` that can replay the
validated source range. Missing compact-source configuration returns
`LQL_STATUS_UNSUPPORTED` before consuming input; a false compact-input
assertion fails after validating that record and emits none of it. Projection
and mutation output also return `LQL_STATUS_UNSUPPORTED` until they have
incremental emitters.

`lql_stream_apply_spooled` is a separately named compatibility API. It may
materialize one normalized record and spill it to a temporary file for selected
output, callbacks, projection, or mutation. Use it only when that local disk
side effect is acceptable. `clql` and the Lua selected-output facade use this
compatibility API to retain their whitespace-normalizing behavior.

`lql_new()` returns a receiver shell. Prefer `ctx->stream_apply(ctx, ...)`
and `ctx->stream_apply_spooled(ctx, ...)`, alongside the other receiver
methods; the identically signed `lql_stream_apply` free functions remain
compatibility entry points.

File-backed mutation values are a liblql feature, not a `clql` preprocessor.
`ctx->mutation_parse(ctx, ...)` accepts pre-split mutation arrays and also
single strings containing comma/newline-separated top-level clauses, with
brace shorthand keeping nested clauses together.
`ctx->mutation_parse(ctx, ...)` rejects `file:`, `textfile:`, and
`base64file:` values by default. Call
`ctx->mutation_parse_with_options(ctx, ..., &options, ...)` with
`options.enable_file_values` set and a base directory for relative file paths
to opt in. The default local backend reopens each path for every evaluation
pass, so it does not retain file descriptors or require rewind support. Set
`options.file_value_open`, `options.file_value_close`, and
`options.file_value_user` to resolve opaque application references into fresh
byte readers instead; this is the supported path for virtual or non-seekable
sources. The callback context remains owned by the caller while the mutation
handle exists.

`options.time_now` injects a C `time_t` clock for `time:...=NOW`; an omitted
clock uses `time(NULL)`. `lql_stream_request.time_now` similarly fixes
selector-relative date terms (`today`, `yesterday`, and `now`) for a stream
apply call. Selector datetime literals follow Go lql and accept date-only,
timezone-bearing RFC3339/RFC3339Nano, and naive datetime forms; naive selector
datetimes are interpreted as UTC. `time:` mutation values are stricter:
besides `NOW`, they require a timezone-bearing RFC3339/RFC3339Nano timestamp
before liblql normalizes the value to UTC, and reject Go `time.Parse`
leniencies such as comma fractional seconds or out-of-range timezone
components. None of this depends on the process locale. A request may also set
`cancelled`/`cancel_user` to stop synchronously
between bounded scanner operations; that returns success with
`LQL_STREAM_STOP_CANCELLED`.

File filtering and safe inline replacement are also liblql APIs, not `clql`
internals. `ctx->filter_file_spooled(ctx, &request, &result, &error)` opens borrowed
or path-backed inputs and outputs, filters through the explicitly spooled
compatibility path, flushes output, and reports counters. `ctx->rewrite_file_inline_spooled`
rewrites one regular file through liblql-owned same-directory temporary file
creation, advisory locking, source identity checks, metadata preservation where
the platform permits it, fsync discipline, and atomic rename of the completed
replacement. The lock and identity checks protect cooperative callers; POSIX
does not provide a portable atomic pathname compare-and-swap against
non-cooperating concurrent replacement. Symlink, non-regular, stdin, and
count-only inline requests fail closed. See
`examples/filter_file_spooled.c` and `examples/rewrite_file_inline_spooled.c` for public-header-only
downstream usage. `ctx->path_is_regular_file(ctx, path)` and
`lql_path_is_regular_file(NULL, path)` expose the same non-opening regular-file
classification used by `clql` and `lql.lua` to avoid blocking on special files
while deciding whether a positional argument is an input path.

## Lifecycle Surface

This repository follows the pkt.systems CMake lifecycle. Linux builds use only
the pinned Bootlin GCC `stable-2026.08-1` collections selected by
`cmake/cpkt-toolchain.cmake`. Host Clang serves `clang-format` and `clangd`.
The same native Bootlin compiler builds the C library and the LuaRocks module.

The lifecycle comes from [c89systems/cpkt](https://github.com/c89systems/cpkt),
but liblql does not depend on the cpkt SDK. The helper collection in `scripts/`
contains exact copies of the installed `pkt-systems-cmake-lifecycle` helpers.
The collection includes `require-host-bash.sh`, `cpkt-archive-cache.sh`,
`cpkt-toolchains.sh`, `cpkt-aflpp.sh`, and `cpkt-afl-runtime.sh`.
Keep that collection together when updating it. Host Bash 4.4 or newer is required.
The copied helpers retain their upstream MIT notice in `scripts/LICENSE.cpkt`.

Toolchains use `${CPKT_TOOLCHAIN_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/cpkt/toolchains}`;
dependency archives use `${CPKT_DEPENDENCY_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/cpkt/deps}`.
Build entrypoints prepare the required tools before configuring. Direct CMake
configuration only discovers prepared tools; use `make deps-debug` first for
native builds, `make deps-cross` for Linux cross builds, or
`bash scripts/cpkt-toolchains.sh ensure arm64-apple-darwin` for prepared osxcross.
Darwin cross builds use the validated macOS SDK and linker reported by that resolver.
The resolver checks that the selected osxcross compiler accepts the SDK before
reporting the toolchain ready. To select an SDK explicitly, set
`OSXCROSS_SDKROOT` to its absolute, versioned path.
`make clean` removes `build/`, `dist/` and local `.cache/`, including read-only
Go module directories within them. Global caches stay outside that cleanup.
Builds default to eight jobs (`LQL_BUILD_JOBS`); tests and public Make operations
run serially. Run `make build` to prepare both compilation databases and their
real generated/dependency headers; `.clangd` selects the matching database for
each surface. `make lifecycle-check` verifies clangd discovery and compares the
Lua release artifacts byte for byte under umasks `022` and `077`.
`make test-all` uses Make's prerequisite graph so each shared build/install
prerequisite runs once. CLI parity runs through CTest with a compiled Go test
binary; its 89 selector and 361 mutation cases are checked-in fixtures under
`tests/cli-parity/`.
Required checks fail on missing inputs, and CTest selections reject empty suites.
`make format-check` verifies formatting without editing sources.

`make test` is the short native build/test loop. `make test-all` also runs
the optimized native suite exposed by `make test-release`. On glibc, Debug tests
run their application processes with a guarded 128 KiB default worker stack
and check that nested workers inherit the default and explicit sizes are honored.
The guard-fault test runs on native glibc.
`make thread-stack-check` also exercises the native musl worker defaults.
`make prerelease` shares one
serial Make graph for the full checks, broad SDK parity, and release packages;
it reuses native/Lua prerequisites and benchmark tools within that invocation.
The source archive reconstruction runs the optimized native suite. The matrix
supplies final-byte verification, including the native SDK and CLI.
`make prerelease` requires the full target matrix. Target selection through
`LQL_RELEASE_TARGETS` is available for standalone matrix preparation with a
dedicated `LQL_DIST_DIR` under `build/`. Its `SELECTED-SHA256` manifest records
ownership for subsequent refreshes. Run `make build-debug-lua` with the same
candidate version before a selected rehearsal to prepare its Lua verifier.
Prepare each selected toolchain with `scripts/cpkt-toolchains.sh ensure <target>`.
Preflight checks toolchain readiness and compiles, links, and inspects a Mach-O
smoke executable when Darwin is selected. This runs before packaging starts.
The release matrix and upload list require both Darwin archives when
the local osxcross toolchain is ready. Linux-only release inventories require
`OSXCROSS_SDKROOT` to be unset and discovery to report osxcross unavailable
without an error. An unusable explicit SDK selection stops release preflight.
`TEST_ALL_GATES` selects local checks for `make test-all`. The prerelease and
final release graphs use the standard gate list.
The version gate reads the current checkout. Source reconstruction verifies the
version and manifest carried by the shipped source archive.
The 24 heap profiles retain both first-use and reused execution, the 100 MiB
record, and the eight-repeat retention sentinel. They use one measured sample
per ordinary case; the performance gate keeps five samples. Heap output includes
per-case elapsed time; CTest and parity gates report their own durations.
Use `time make prerelease` for the complete wall time. Cross packages receive
architecture, exports, runtime metadata, and archive checks. CMake and pkg-config
consumers link against each extracted SDK, in shared and static modes. The
x86_64 glibc and musl consumers run locally with `LD_LIBRARY_PATH` and
`LD_PRELOAD` cleared. Darwin proof uses osxcross links
and Mach-O inspection. The QEMU suite runs the aarch64 and armhf glibc and musl
consumers and checks CLI selection, projection, mutation, version, and invalid
input. The ARM SDK consumers exercise
default worker stacks and 64 KiB stacks where permitted. Full semantic,
performance, and memory-checking suites stay native.

`make package-qemu-smoke` reruns those 20 ARM artifact smoke tests against
the checksum-listed archives in `dist/`. For a rehearsal, run
`make release-matrix` then `LQL_DIST_DIR=build/prerelease make package-qemu-smoke`.
Workstation prerequisites are
`qemu-aarch64` and `qemu-arm` on PATH (the QEMU user-mode package) and the selected
Bootlin collections from `make deps-cross`. Missing runners/sysroots and runtime
failures fail the gate; verification never installs tools or rebuilds packages.
GitHub Actions runs the native Apple Silicon CTest suite on branch pushes.
On macOS, use the `darwin-debug` configure, build, and test presets with Xcode.
Darwin release archives are built and verified locally through osxcross.

Packaging scratch and extraction workspaces stay under this checkout's `build/`.
Cache overrides use `build/`, `.cache/` or the declared global cpkt cache.
Cleanup rejects traversal and symlinks into other locations. Archive verification
checks actual target architecture, exact public exports, shared/static installed
consumers and a negative private-symbol consumer. Lua source rocks are built and
run from their extracted bytes. Released Lua archives contain facade source and
LuaRocks metadata; repository development helpers stay in the full source archive.
`make release` requires the default branch, a clean worktree including
untracked files, an exact lightweight version tag and a verified commit
signature before it cleans outputs.
Candidate `LQL_VERSION_OVERRIDE` settings must be unset for release. Version
discovery uses tags only when this source tree owns the Git checkout; symbolic
tags are ignored and multiple lightweight release tags fail. Extracted sources
use their own `VERSION` and `RELEASE_MANIFEST`, including when rebuilt or
repackaged beneath another checkout.

Local tests, examples, benchmarks, fuzzers, development `clql`, and the Lua
facade runner embed the selected Bootlin ELF interpreter and private transitive
RPATH. They therefore run directly against that collection without changing
host process library paths. Shipped SDK libraries and release CLI artifacts
must remain portable and must not contain a toolchain-cache path.

Useful local gates:

```sh
make lifecycle-check
make lifecycle-version-contract
make toolchain-policy-check
make development-runtime-check
make format-check
make test
make lua-cli-smoke
make lua-cli-clql-parity
make lua-cli-parity
make package-source-smoke
make package-verify
make print-release-version
```

`make lifecycle-version-contract` checks the current checkout and generated
version header. The version comes from an exact lightweight `vX.Y.Z` tag on
`HEAD`, an untagged candidate's `LQL_VERSION_OVERRIDE`, or the development
default `0.0.0`. Extracted source uses its packaged `VERSION`.
`make prerelease` incrementally runs the shared release checks and writes to
`build/prerelease`. `make release` verifies the signed and tagged commit,
cleans generated state, and runs the same checks with final output in `dist/`.
`make release-upload-list` verifies the complete inventory and its checksums in
`dist/`, then prints the manifest path followed by the paths of its verified
artifacts. Use that list for release uploads.

Each target produces two C artifacts. `liblql-<version>-<target>.tar.gz` is a
library-only SDK containing headers, `liblql.a`, shared-library ABI files,
CMake/pkg-config metadata, and documentation. `clql-<version>-<target>.tar.gz`
contains only `bin/clql` and `share/doc/clql/`; Linux CLI binaries are fully
static (including glibc and musl targets), while Darwin keeps its normal system
loader linkage. The CLI archive does not include liblql SDK files.
`make package` builds and stages the native SDK and CLI together under
`build/package-binary` with a `BINARY-SHA256` manifest. Set
`LQL_BINARY_PACKAGE_DIR` to choose a dedicated directory under `build/`.
`make package-verify` verifies both archives and runs installed consumers.
`make package-source` and `make release-lua-artifacts` stage standalone artifacts
under `build/package-source-rehearsal` and `build/package-lua-rehearsal`.
`make release-upload-list` requires the complete release inventory in `dist/`.

The package version and shared-library ABI generation are separate. Tagged
source releases use the exact lightweight `vX.Y.Z` tag as the package version;
the current Linux shared library ABI generation is `0`, so ELF packages expose
`liblql.so.0` through CMake `SOVERSION 0`.

Consumers can discover the SDK by name with `find_package(liblql REQUIRED)`
or `pkg-config --libs liblql`. CMake exports `liblql::lql_shared` and
`liblql::lql_static`. The C SDK compatibility starts at `0.4.1` and spans
release lines within ABI generation 0. Use
`find_package(liblql 0.4.1 CONFIG REQUIRED)` or
`pkg-config --cflags --libs 'liblql >= 0.4.1'` to request that minimum.
For static pkg-config consumers, add `--static`. The core library needs
no third-party link dependencies. `make install-smoke` exercises both
discovery methods.

## Lua Facade

The Lua facade requires Lua 5.5.1 or newer and is a LuaRocks source module
over the public shared `liblql` ABI. The C module builds against installed public headers and links
to `liblql.so`; it does not compile private liblql sources or statically embed
`liblql.a`.

Local facade tests build the official checksum-pinned Lua 5.5.1 source with
the selected Bootlin compiler, then run Lua scripts through the private
`build/debug-lua/lql_lua_runner` executable. The runner carries the Bootlin
interpreter and RPATH plus the local SDK path. The CMake test module inherits
that process runtime; the LuaRocks development module has its own transitive
RPATH to the repo-local SDK. Host Lua and LuaRocks are package-management
tooling only and never execute a Bootlin-built module.
`make lua-env` prints module paths, the local SDK prefix, and the runner path;
it intentionally never exports `LD_LIBRARY_PATH`.

`LQL_LUA_SDK_PREFIX` may select another owned SDK installation under this
checkout's generated directories. CMake discovers the shared SDK there in
Config mode with a minimum SDK version of `0.4.1`. Untagged `0.0.0` builds
can also use the unversioned development SDK. LuaRocks declares the Lua 5.5
minimum using the VM's major/minor version and the module checks the 5.5.1
minimum in the Lua headers at build time. Direct CMake builds can pass a
prepared target SDK in `CMAKE_PREFIX_PATH` with
`LQL_LUA_SDK_PREFIX` unset. Both paths support standard and native multiarch
SDK layouts. Use a separate prefix for each SDK installation so its headers,
libraries, and package metadata share one identity.
SDK exports must provide the public headers through ordinary include
directories and resolve to an in-prefix shared library for every active build
configuration.
Both discovery routes trust the SDK metadata and the files it loads. CMake
Config mode evaluates the package files and their symlink targets during
`find_package`. liblql then checks the resolved paths and version consistency
before using the imported SDK. Checking metadata before evaluation would require
separate inspection or isolated configuration.
Native Lua and install smoke checks share one prepared SDK. Managed SDK
refreshes require prefix-relative installation directories and an ownership
inventory in any nonempty destination. Keep the installation directories
writable for refreshes. Create a managed SDK in a dedicated, empty prefix under
`build/` or `.cache/`.
`make lua-rock` verifies and installs the packaged source rock into
`build/luarocks` using the prepared SDK and runner.

```sh
make lua-rock
make lua-test
make lua-cli-smoke
make lua-cli-clql-parity
make lua-cli-parity
```

The installed Lua CLI is `lql.lua`; it is a reference executable that imports
the native `lql.core` binding directly and mirrors the supported `clql`
selection, projection, mutation, file-backed mutation, count, and inline
workflows, while keeping the same deliberate exclusions for prettyx/theme
behavior. Its file workflow goes through the same public liblql
`filter_file_spooled` and `rewrite_file_inline_spooled` APIs as `clql`, so file
opening, output flushing, safe inline rewrite, and temporary-file behavior stay
in liblql. `make lua-cli-clql-parity` compares `lql.lua` output against
`clql`; `make lua-cli-parity` compares `lql.lua` output against the pinned Go
`lql` CLI for shared workflows. Lua itself does not parse or transform JSON in
those comparisons.

The Lua module exposes `lql.core` as the native public facade; `require("lql")`
is only a zero-policy alias to that same table. Selector values are C-owned
userdata: Lua can parse, build, traverse, serialize, and JSON-round-trip the
full public selector AST, but never owns or reimplements its tree. Builders
cover `all`, `and`/`or`, `not`, string terms, range, date, `in`, and `exists`;
`selector:root()` returns a borrowed C cursor whose children and term views are
also C-backed.

Clients, selectors, projections and mutations support `handle:close()` and Lua
5.5 scope cleanup (`local client <close> = assert(lql.new())`). `close()` returns
`true`, including on repeated calls; scope cleanup preserves an exception already
being unwound. Closing a client invalidates its children's operations, while
their native owners remain alive until child cleanup completes. Borrowed cursors,
values and writers have no independent close method.

Userdata retains its native owner through active methods and callbacks. Closing
an active handle makes it unusable immediately; the operation returns a callback
error and releases native resources after the C call unwinds. Cursors expire
when their selector is closed. Ordinary nested calls on the same client remain
supported. Lua allocation failures during
callback setup and result construction release temporary plans and buffers.
`make lua-test` covers these lifetimes and allocation-failure regressions;
`make valgrind` also checks their native memory cleanup.

`client:stream_apply(reader, selector, options)` is the public true-streaming
facade. `reader(capacity)` returns at most `capacity` bytes or `nil` at EOF;
`nil, error` is a failed read, not EOF; `error` may be the facade's structured
error table or the string returned by Lua file I/O (`nil, message, errno`).
Output, range replay, decision, value, cancellation, and clock callbacks map
directly to the corresponding public C callbacks. A `value` and a range
`writer` are valid only during the callback that received them.
`stream_apply_spooled` is the explicitly materialized compatibility variant and
has the same Lua callback shape. Lua callback methods may return `true` or
`nil, error`; callbacks that replay output should return that result unchanged.
A callback failure is terminal for its current operation: the facade preserves
its status and message and does not invoke another reader or writer. Retained
mutations remain reusable, so a later operation retries their callbacks.
Facade option and AST-builder tables may use `__index`; getter failures are
returned as structured callback errors after cleanup, and callback functions
are captured once when a retained mutation is created.
Configured stream limits must be non-negative Lua integers representable by the
target's `size_t`; oversized limits fail rather than wrapping.
`filter_file_spooled` accepts a `writer` callback as its safe alternative to a
C `FILE *`; inline rewrite deliberately does not because the underlying API
rejects an external sink. For file-backed mutations, `file_value_open(path)`
returns a fresh bounded reader function whose `nil, error` result likewise
fails the operation, and `time_now` returns an integer Unix timestamp or
`nil, error`. The binding roots those functions for the mutation userdata
lifetime, then releases them with the C mutation handle.

A custom `file_value_open` may also supply `file_value_close(reader_function)`.
It is captured when the mutation is parsed and gets one protected cleanup attempt
for each successfully returned reader, including read failure, early stop, and
closing the active mutation. It is optional for existing function-only readers;
supplying it without an opener is an argument error. It may return `true` or no
value on success, or `false` / `nil, error` on failure. Cleanup exceptions and
errors are reported through the enclosing operation; an earlier operation error
wins. The native close callback returns no status, so cleanup failure may be
reported after output was written or an inline rewrite committed. Closing a
mutation outside an application releases its captured callbacks without invoking
`file_value_close`, because no readers remain open between applications.
