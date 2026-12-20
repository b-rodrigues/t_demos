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
  - `raw` (native T) writes `data/people.csv` under `raw_contract` (`nrow_between`, `ncol_between`).
  - `clean` (R) verifies `raw` against `raw_schema`, adds a `band` column,
    and must preserve the `raw` row count.
  - `py_scored` (Python) verifies `clean`, computes a numeric `score` column,
    and enforces `row_count_preserved` plus `col_compare(score <= income)`.
  - `jl_summary` (Julia) verifies `py_scored`, aggregates by `group`, and must
    contain only groups present in `py_scored`.
  - `sorted_t` (native T) runs pure `colcraft` (`arrange($id)`), so `contract_proofs(p)`
    proves `row_count_preserved` and `monotonic(id, asc)` statically and
    `t verify --proofs` records `authority = "proven"`.
  - `gen_sample` (native T) synthesizes test data from `raw_contract` via
    `contract_gen_df(raw_contract, nrows = 12, na_prob = 0.0, seed = 42)`.
- A `warn` policy contract on `flagged` with `T_VERIFY_REDACT_SAMPLES = "1"`
  that records a failed output verification without leaking offending values.
- A `soft` policy contract on `soft_fail` that writes a `VError` artifact; the
  downstream `soft_recover` node reads the error and recovers from it.
- Stage 5 companion-package hooks (`r_obj_ev`, `py_obj_ev`, `jl_obj_ev`) calling
  `verify_object` in R, Python, and Julia to produce `runtime_verified` evidence
  for opaque objects with runtime and package versions in `trust`.
- Runtime checks with `contract_check(df, contract)` (including explicit
  `unverified` reporting for skipped relational invariants) and the `contract`
  column in `pipeline_overview(p)`.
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
