# Benchmark Harness Reference

`legacy-run-parity-benchmarks.sh` is the preserved benchmark matrix for the
direct-execution rewrite. It defines deterministic fixture generation, selector
rows, benchmark modes, warmup/steady-state submodes, Go/C order alternation,
counter comparison, fixture SHA-256 checks, and root-array rejection.

Its C and Lua invocations are retained as historical reference. Run
`make direct-parity-matrix` and `make direct-perf-gate` from the repository root
for the current C/Go checks.

The historical harness pairs C and Go with `--impl go,c --check --require go,c`.
It checks counters, fixture hashes, and the `1.0x` speed gate on each paired row.
