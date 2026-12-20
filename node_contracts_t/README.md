# node_contracts_t

Demonstrates **node-level contracts and verification** in T.

## What it shows

- `contract(...)` and `col(...)` values declared once and attached to nodes with
  `out_contract` and `in_contract`.
- Static contract entailment in `t check --schema src/pipeline.t` before any
  Nix evaluation.
- A static mismatch example in `src/mismatch.t` that fails with a
  `contract_mismatch` diagnostic.
- Build-time pre-step and post-step verification with strict contracts:
  - `raw` (native T) writes `data/people.csv` as CSV under `raw_contract`.
  - `clean` (R) verifies `raw` against `raw_contract`, adds a `band` column,
    and must preserve the `raw` row count.
  - `py_scored` (Python) verifies `clean`, computes a numeric `score` column,
    and must preserve the `clean` row count.
  - `jl_summary` (Julia) verifies `py_scored`, aggregates by `group`, and must
    contain only groups present in `py_scored`.
- A `warn` policy contract on `flagged` that records a failed output
  verification in `evidence.json` without stopping the build.
- A `soft` policy contract on `soft_fail` that writes a `VError` artifact; the
  downstream `soft_recover` node reads the error and recovers from it.
- Runtime checks with `contract_check(df, contract)`.
- Evidence sidecars (`contract.json`, `evidence.json`, unified `meta`) surfaced
  through `explain(p.node).contract_evidence`.
- Contract evidence embedded in a `t provenance --format json` bundle.

## Run

```bash
# Static check (no build)
t check --schema src/pipeline.t

# Static mismatch check (expected to fail)
t check --schema src/mismatch.t

# Build, verify, and inspect evidence
t run src/pipeline.t
```

## Notes

- Verification supports tabular artifacts: Arrow IPC/Feather, Parquet, CSV, and
  JSON. This demo uses `^csv` at the node boundaries so every artifact is
  verifiable.
- The `flagged` node intentionally violates its `warn` contract (`senior` is not
  in `in_set = ["adult"]`). Its build succeeds, and its evidence records
  `status = "fail"` with `policy = "warn"`.

## Provenance

`t provenance` embeds each node's `evidence.json` as `contract_evidence` in the
JSON bundle (and as `contractEvidence` / `tlang:contract_evidence` in RO-Crate
and SBOM bundles):

```bash
t provenance --format json -o provenance.json
grep contract_evidence provenance.json
```
