-- Demo: Node-level contracts and verification (Stages 1-6).
--
-- Exercises the full contract lifecycle across T, R, Python, and Julia:
--   1. `raw` reads a CSV and declares shape bounds (`nrow_between`, `ncol_between`).
--   2. `clean` (R) checks `raw`, adds `band`, and enforces `row_count_preserved`.
--   3. `py_scored` (Python) checks `clean`, adds `score`, and enforces
--      `row_count_preserved` plus `col_compare(score <= income)`.
--   4. `jl_summary` (Julia) checks `py_scored`, aggregates by `group`, and
--      enforces `keys_subset_of(from = py_scored, col = "group")`.
--   5. `sorted_t` (T) runs pure `colcraft` (`arrange($id)`) so `contract_proofs(p)`
--      proves `monotonic(id, asc)` statically and `t verify --proofs` records it.
--   6. `gen_sample` (T) synthesizes test data from `raw_contract` via `contract_gen_df`.
--   7. `soft_fail` / `soft_recover` show `policy = "soft"` VError recovery.
--   8. `flagged` (R) shows `policy = "warn"` with `T_VERIFY_REDACT_SAMPLES = "1"`.
--   9. `r_obj_ev`, `py_obj_ev`, `jl_obj_ev` exercise Stage 5 companion-package
--      `verify_object` hooks for opaque objects across R, Python, and Julia.
--
-- Run static checks first:
--   t check --schema src/pipeline.t
-- Then build and inspect evidence:
--   t run src/pipeline.t

raw_schema = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"])
  ],
  name = "raw_schema",
  policy = "strict"
)

raw_contract = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"])
  ],
  invariants = [
    nrow_between(min = 5, max = 50),
    ncol_between(min = 4, max = 4)
  ],
  name = "raw_people",
  policy = "strict"
)

clean_schema = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    band: col("string", na_allowed = false, in_set = ["low", "mid", "high"])
  ],
  name = "clean_schema",
  policy = "strict"
)

-- Relational invariants belong on out_contract, never in_contract.
clean_contract = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    band: col("string", na_allowed = false, in_set = ["low", "mid", "high"])
  ],
  invariants = [
    row_count_preserved(from = raw)
  ],
  name = "clean_people",
  policy = "strict"
)

py_scored_schema = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    band: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    score: col("double", na_allowed = false, min = 0.0)
  ],
  name = "py_scored_schema",
  policy = "strict"
)

py_scored_contract = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    band: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    score: col("double", na_allowed = false, min = 0.0)
  ],
  invariants = [
    row_count_preserved(from = clean),
    col_compare(left = "score", op = "<=", right = "income")
  ],
  name = "py_scored",
  policy = "strict"
)

summary_contract = contract(
  columns = [
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    n: col("int", na_allowed = false, min = 1),
    avg_score: col("double", na_allowed = false, min = 0.0)
  ],
  invariants = [
    keys_subset_of(from = py_scored, col = "group")
  ],
  name = "score_summary",
  policy = "strict"
)

sorted_contract = contract(
  invariants = [
    row_count_preserved(from = raw),
    monotonic(col = "id", direction = "asc")
  ],
  name = "sorted_ids",
  policy = "strict"
)

soft_contract = contract(
  columns = [
    age: col("int", na_allowed = false, min = 100)
  ],
  name = "soft_age_guard",
  policy = "soft"
)

flagged_contract = contract(
  columns = [
    tier: col("string", na_allowed = false, in_set = ["adult"])
  ],
  name = "flagged_warn",
  policy = "warn"
)

p = pipeline {
  raw = node(
    command = read_csv("data/people.csv"),
    serializer = ^csv,
    out_contract = raw_contract
  )

  clean = rn(
    command = <{
      clean <- raw
      clean$band <- ifelse(clean$income > 65000, "high",
                     ifelse(clean$income > 45000, "mid", "low"))
      clean
    }>,
    deps = [raw],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [raw: raw_schema],
    out_contract = clean_contract
  )

  py_scored = pyn(
    command = <{
clean.assign(score=(clean["income"] / 1000.0).round(2))
    }>,
    deps = [clean],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [clean: clean_schema],
    out_contract = py_scored_contract
  )

  jl_summary = jln(
    command = <{
using DataFrames, Statistics
combine(groupby(py_scored, :group), nrow => :n, :score => mean => :avg_score)
    }>,
    deps = [py_scored],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [py_scored: py_scored_schema],
    out_contract = summary_contract
  )

  sorted_t = node(
    command = raw |> arrange($id),
    deps = [raw],
    deserializer = ^csv,
    serializer = ^csv,
    out_contract = sorted_contract
  )

  gen_sample = node(
    command = contract_gen_df(raw_contract, nrows = 12, na_prob = 0.0, seed = 42),
    serializer = ^csv,
    out_contract = raw_contract
  )

  soft_fail = node(
    command = clean |> select($id, $age),
    deps = [clean],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [clean: clean_schema],
    out_contract = soft_contract
  )

  soft_recover = node(
    command = soft_fail ?|> \(x) if (is_error(x)) {
      "recovered: " + error_code(x)
    } else {
      "unexpected"
    },
    deps = [soft_fail],
    deserializer = ^csv,
    serializer = ^json
  )

  flagged = rn(
    command = <{
      flagged <- clean
      flagged$tier <- ifelse(flagged$age >= 40, "senior", "adult")
      flagged
    }>,
    deps = [clean],
    deserializer = ^csv,
    serializer = ^csv,
    env = [T_VERIFY_REDACT_SAMPLES: "1"],
    in_contract = [clean: clean_schema],
    out_contract = flagged_contract
  )

  -- Stage 5: companion-package runtime verification hooks for opaque objects.
  r_obj_ev = rn(
    command = <{
      library(tlang)
      fit <- lm(income ~ age, data = clean)
      tlang::verify_object(
        fit,
        list(
          is_lm = function(m) inherits(m, "lm"),
          two_coefs = function(m) length(coef(m)) == 2L
        ),
        node = "r_obj_ev",
        packages = c("stats")
      )
    }>,
    deps = [clean],
    deserializer = ^csv,
    serializer = ^json
  )

  py_obj_ev = pyn(
    command = <{
from tlang import verify_object
summary_obj = {"n_rows": len(py_scored), "has_score": "score" in py_scored.columns}
verify_object(
    summary_obj,
    {
        "non_empty": lambda o: o["n_rows"] > 0,
        "has_score": lambda o: o["has_score"],
    },
    node="py_obj_ev",
    packages=["pandas"],
)
    }>,
    deps = [py_scored],
    deserializer = ^csv,
    serializer = ^json
  )

  jl_obj_ev = jln(
    command = <{
using tlang
tlang.verify_object(
    Dict("n_groups" => nrow(jl_summary)),
    Dict("three_groups" => o -> o["n_groups"] == 3);
    node = "jl_obj_ev",
    packages = ["DataFrames"],
)
    }>,
    deps = [jl_summary],
    deserializer = ^csv,
    serializer = ^json
  )
}

-- Static proofs run before any Nix build.
proofs = contract_proofs(p)
print("Static proofs:", proofs.sorted_t)

-- Pipeline overview includes a `contract` status column.
ov = pipeline_overview(p)
check(expect_has_colnames(ov, ["contract"]))

print("Building node_contracts_t ...")
res = populate_pipeline(p, build = true, verbose = 1)

-- In check mode (t check), populate_pipeline returns a string and skips the
-- build. Only run build-time assertions when the pipeline actually built.
built = !is_error(res) && type(res) != "String"

if (built) {
  pipeline_copy()

  -- Unary schema checks pass locally; relational contracts report `unverified`
  -- locally because `contract_check` has no upstream artifact.
  check(expect_equal(contract_check(read_node(p.clean), clean_schema).status, "pass"))
  check(expect_equal(contract_check(read_node(p.clean), clean_contract).status, "unverified"))
  check(expect_equal(contract_check(read_node(p.py_scored), py_scored_schema).status, "pass"))
  check(expect_equal(contract_check(read_node(p.gen_sample), raw_contract).status, "pass"))
  check(expect_equal(nrow(read_node(p.clean)), 10))
  check(expect_equal(nrow(read_node(p.py_scored)), 10))
  check(expect_equal(nrow(read_node(p.jl_summary)), 3))
  check(expect_equal(nrow(read_node(p.gen_sample)), 12))

  -- Strict contracts pass across T -> R -> Python -> Julia and evidence is attached.
  ev_clean = explain(p.clean).contract_evidence
  check(expect_equal(ev_clean.status, "pass"))
  check(expect_equal(ev_clean.output.verification.authority, "t_verified"))

  ev_py = explain(p.py_scored).contract_evidence
  check(expect_equal(ev_py.status, "pass"))
  check(expect_equal(ev_py.output.verification.authority, "t_verified"))

  ev_jl = explain(p.jl_summary).contract_evidence
  check(expect_equal(ev_jl.status, "pass"))
  check(expect_equal(ev_jl.output.verification.authority, "t_verified"))

  -- Pure colcraft node records static proofs in evidence.
  ev_sorted = explain(p.sorted_t).contract_evidence
  check(expect_equal(ev_sorted.status, "pass"))
  check(expect_equal(ev_sorted.authority, "proven"))

  -- Soft policy records a failed verification, writes a VError artifact,
  -- and lets the downstream node recover from it.
  ev_soft = explain(p.soft_fail).contract_evidence
  check(expect_equal(ev_soft.policy, "soft"))
  check(expect_equal(ev_soft.output.verification.status, "fail"))
  check(is_error(read_node(p.soft_fail)))
  check(expect_equal(read_node(p.soft_recover), "recovered: AssertionError"))

  -- Warn policy with sample redaction records failure without leaking values.
  ev_flagged = explain(p.flagged).contract_evidence
  check(expect_equal(ev_flagged.policy, "warn"))
  check(expect_equal(ev_flagged.output.verification.status, "fail"))
  check(expect_equal(nrow(read_node(p.flagged)), 10))

  -- Stage 5 companion-package hooks emit runtime_verified evidence with trust blocks.
  ev_r_obj = read_node(p.r_obj_ev)
  check(expect_equal(ev_r_obj.status, "pass"))
  check(expect_equal(ev_r_obj.authority, "runtime_verified"))
  check(expect_equal(ev_r_obj.trust.runtime, "R"))

  ev_py_obj = read_node(p.py_obj_ev)
  check(expect_equal(ev_py_obj.status, "pass"))
  check(expect_equal(ev_py_obj.authority, "runtime_verified"))
  check(expect_equal(ev_py_obj.trust.runtime, "Python"))

  ev_jl_obj = read_node(p.jl_obj_ev)
  check(expect_equal(ev_jl_obj.status, "pass"))
  check(expect_equal(ev_jl_obj.authority, "runtime_verified"))
  check(expect_equal(ev_jl_obj.trust.runtime, "Julia"))

  print("✓ node_contracts_t: all Stages 1-6 and R/Python/Julia contract checks verified")
} else if (is_error(res)) {
  print("[ERROR]", error_message(res))
  exit(1)
}
