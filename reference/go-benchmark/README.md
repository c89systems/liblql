# Go Benchmark Oracle

This directory contains the Go benchmark producer and JSONL validator for
liblql. It pins `pkt.systems/lql v0.17.1`.

From the repository root, `make reference-benchmarks` builds both Go tools.
`make direct-parity-matrix` compares the Go reference and the C runner across
the accepted rows. `make direct-perf-gate` enforces a 1.0x C/Go speedup on its
representative rows.

The historical fixture and row matrix lives in
[`legacy-run-parity-benchmarks.sh`](../benchmark-harness/legacy-run-parity-benchmarks.sh).
